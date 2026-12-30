import AVFoundation
import CoreImage
import SwiftUI

// Share the ready player's decoded frames with the wash, without ever
// inserting another video surface or opening a second stream.
@MainActor @Observable
final class FilmMirror {
    var source: (url: URL, player: AVPlayer)?
}

struct FilmWash: View {
    let player: AVPlayer
    let playing: Bool
    @State private var wash: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let wash {
                    Image(uiImage: wash).resizable()
                        .id(ObjectIdentifier(wash))
                        .transition(.opacity)
                }
            }
            .task(id: playing) {
                guard playing, let item = player.currentItem else { return }
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
                output.suppressesPlayerRendering = false
                item.add(output)
                defer { item.remove(output) }
                // The sharp layer runs at the original frame rate. Render only
                // tiny colour samples, with no backlog if the device is busy.
                while !Task.isCancelled, player.currentItem === item {
                    let time = item.currentTime()
                    if time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
                       let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                        let frame = CIImage(cvPixelBuffer: buffer)
                        let small = await Task.detached(priority: .utility) {
                            CoverArt.backdrop(frame)
                        }.value
                        guard !Task.isCancelled, player.currentItem === item else { return }
                        if let small {
                            withAnimation(.linear(duration: 0.12)) { wash = small }
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(115)) } catch { return }
                }
            }
    }
}

// Official editorial artwork only. A still stays underneath while preparing,
// during network failures and for albums that have no motion asset.
struct MotionCover: UIViewRepresentable {
    let url: URL
    let playing: Bool
    let onDisplay: (Bool) -> Void
    var aspectFit = false
    var mirror: FilmMirror? = nil

    func makeUIView(context: Context) -> CoverLayer {
        let view = CoverLayer()
        view.mirror = mirror
        view.setPlaying(playing)
        view.prepare(url, aspectFit: aspectFit, onDisplay: onDisplay)
        return view
    }

    func updateUIView(_ view: CoverLayer, context: Context) {
        view.setPlaying(playing)
    }

    static func dismantleUIView(_ view: CoverLayer, coordinator: ()) {
        view.stop()
    }

    final class CoverLayer: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var surface: AVPlayerLayer { layer as! AVPlayerLayer }
        private var loading: Task<Void, Never>?
        private var end: NSObjectProtocol?
        private var ready: NSKeyValueObservation?
        weak var mirror: FilmMirror?

        private var playing = false

        func setPlaying(_ next: Bool) {
            guard playing != next else { return }
            playing = next
            if next { surface.player?.play() } else { surface.player?.pause() }
        }

        func prepare(_ url: URL, aspectFit: Bool, onDisplay: @escaping (Bool) -> Void) {
            isUserInteractionEnabled = false
            isOpaque = false
            alpha = 0
            surface.videoGravity = aspectFit ? .resizeAspect : .resizeAspectFill
            loading = Task { [weak self] in
                let asset = AVURLAsset(url: url)
                do {
                    guard try await asset.load(.isPlayable),
                          try await asset.loadTracks(withMediaType: .audio).isEmpty,
                          !Task.isCancelled, let self else { return }
                    let item = AVPlayerItem(asset: asset)
                    item.preferredPeakBitRate = 3_000_000
                    item.preferredMaximumResolution = CGSize(width: 1280, height: 1920)
                    let player = AVPlayer(playerItem: item)
                    player.isMuted = true
                    player.allowsExternalPlayback = false
                    player.preventsDisplaySleepDuringVideoPlayback = false
                    player.audiovisualBackgroundPlaybackPolicy = .pauses
                    player.actionAtItemEnd = .none
                    self.ready = self.surface.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                        Task { @MainActor in
                            guard let self, let current = self.surface.player else { return }
                            if self.surface.isReadyForDisplay {
                                self.mirror?.source = (url, current)
                            } else if self.mirror?.source?.player === current {
                                self.mirror?.source = nil
                            }
                            onDisplay(self.surface.isReadyForDisplay)
                            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.32,
                                           delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                                self.alpha = self.surface.isReadyForDisplay ? 1 : 0
                            }
                        }
                    }
                    self.end = NotificationCenter.default.addObserver(
                        forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
                    ) { [weak player, weak self] _ in
                        Task { @MainActor in
                            guard let player, player.currentItem != nil else { return }
                            await player.seek(to: .zero)
                            if self?.playing == true, player.currentItem != nil { player.play() }
                        }
                    }
                    self.surface.player = player
                    if self.playing { player.play() } else { await player.seek(to: .zero) }
                } catch { return }
            }
        }

        func stop() {
            playing = false
            loading?.cancel()
            ready?.invalidate()
            if let mirror, let current = surface.player {
                Task { @MainActor in
                    if mirror.source?.player === current { mirror.source = nil }
                }
            }
            if let end { NotificationCenter.default.removeObserver(end) }
            surface.player?.pause()
            surface.player?.replaceCurrentItem(with: nil)
            surface.player = nil
            alpha = 0
        }
    }
}

// Keep the focal area of Apple's portrait cut above the title. Let the
// reactive mesh show through the darker end behind the controls.
private struct BackdropFade: View {
    let wide: Bool
    let dimming: Bool

    var body: some View {
        let fade = Gradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: wide ? 0.58 : 0.60),
            .init(color: .black.opacity(0.8), location: 0.74),
            .init(color: .clear, location: 1)
        ])
        let contrast = Gradient(stops: [
            .init(color: .black.opacity(0.32), location: 0),
            .init(color: .clear, location: 0.2),
            .init(color: .clear, location: 0.51),
            .init(color: .black.opacity(0.62), location: 0.82),
            .init(color: .black.opacity(0.76), location: 1)
        ])
        LinearGradient(gradient: dimming ? contrast : fade, startPoint: wide ? .leading : .top,
                       endPoint: wide ? .trailing : .bottom)
    }
}

struct MotionBackdrop: View {
    let url: URL
    let playing: Bool
    let onDisplay: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let wide = w > h && w >= 660 && !type.isAccessibilitySize
            let bounds = CoverBounds(width: w, height: h, wide: wide)
            MotionCover(url: url, playing: playing, onDisplay: onDisplay)
                .frame(width: bounds.width, height: bounds.height)
                .clipped()
                .overlay { BackdropFade(wide: wide, dimming: true) }
                .overlay { if contrast == .increased { Color.black.opacity(0.25) } }
                .mask { BackdropFade(wide: wide, dimming: false) }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}
