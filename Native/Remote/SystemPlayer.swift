import AVFoundation
import MediaPlayer
import SwiftUI

// Session-scoped by design. Reopening the app must never unconditionally
// interrupt the Music session that someone might be about to hand off.
@MainActor @Observable
final class SystemPlayer {
    private(set) var enabled = false
    private(set) var status = "Off"
    private(set) var commands = 0
    private var targets: [(MPRemoteCommand, Any, Bool)] = []
    private var interruption: NSObjectProtocol?
    private var reset: NSObjectProtocol?
    private var previousCategory: AVAudioSession.Category?
    private var previousMode: AVAudioSession.Mode = .default
    private var previousOptions: AVAudioSession.CategoryOptions = []
    private var artwork: MPMediaItemArtwork?
    private var image: UIImage?
    private var motionRequests: [ArtworkPlaylist.Request] = []
    private var motionTasks: [Task<Void, Never>] = []
    private var clips: [ArtworkPlaylist.Request: LockArtwork] = [:]
    private var motionErrors: [ArtworkPlaylist.Request: String] = [:]
    private var stillReason = "Still"
    var motionStatus: String {
        guard !motionRequests.isEmpty else { return stillReason }
        return motionRequests.map { request in
            if let clip = clips[request] { return "\(clip.shape.rawValue) sent" }
            let label = request.shapes.count == 1 ? request.shapes.first?.rawValue : nil
            let detail = motionErrors[request] ?? "Preparing"
            return label.map { "\($0) \(detail)" } ?? detail
        }.joined(separator: " · ")
    }
    private var cue: AVAudioPlayer?
    private(set) var keeping = false
    #if PRIVATE_PLAYER
    let phoneVolume = PhoneVolume()
    var testingWaveform = false
    private var silentPlayer: AVAudioPlayer?
    private var peakPlayer: MutedPeakPlayer?
    @ObservationIgnored private weak var owner: Remote?
    private static let waveformKey = "liveLockScreenWaveform"
    private(set) var liveWaveform = UserDefaults.standard.object(forKey: SystemPlayer.waveformKey) as? Bool ?? true

    var receivingPeaks: Bool { keeping && peakPlayer != nil }

    func acceptPeak(_ peak: UInt8) { peakPlayer?.accept(peak) }
    func acceptBands(_ frame: BandFrame) { peakPlayer?.acceptBands(frame.packed) }
    func resetPeaks() { peakPlayer?.reset() }

    func setLiveWaveform(_ value: Bool) {
        guard liveWaveform != value else { return }
        liveWaveform = value
        UserDefaults.standard.set(value, forKey: Self.waveformKey)
        if keeping && !startOutput() { stop("Couldn't switch audio output") }
        owner?.updateBandSubscription()
    }
    private(set) var automatic = LockScreenStartup.automatic(in: .standard)
    private var retryAfter: TimeInterval = 0

    private var yieldedToMusic = false

    func setAutomatic(_ value: Bool, remote: Remote) {
        yieldedToMusic = false
        automatic = value
        UserDefaults.standard.set(value, forKey: LockScreenStartup.key)
        retryAfter = 0
        if value { startIfReady(remote) }
        else {
            stop()
            status = "Off"
        }
    }

    func startIfReady(_ remote: Remote) {
        guard !testingWaveform else { return }
        if remote.state?.state == .playing { yieldedToMusic = false }
        guard !yieldedToMusic, automatic, !enabled, ProcessInfo.processInfo.systemUptime >= retryAfter else { return }
        let audio = AVAudioSession.sharedInstance()
        let decision = LockScreenStartup.decide(
            automatic: automatic, foreground: UIApplication.shared.applicationState == .active,
            paired: remote.pairedLink != nil, busy: remote.writing != nil || remote.changingTrack,
            otherAudio: audio.isOtherAudioPlaying || audio.secondaryAudioShouldBeSilencedHint,
            song: remote.state
        )
        switch decision {
        case .wait: return
        case .otherAudio:
            status = "Waiting for other audio"
        case .start:
            start(remote)
            if enabled { keepActive(remote) }
            if !keeping { retryAfter = ProcessInfo.processInfo.systemUptime + 15 }
        }
    }
    #endif
    private(set) var session = UUID()

    func start(_ remote: Remote) {
        guard !enabled, remote.pairedLink != nil, let item = remote.state,
              item.context != nil, item.state != .stopped else { return }
        let audio = AVAudioSession.sharedInstance()
        previousCategory = audio.category
        previousMode = audio.mode
        previousOptions = audio.categoryOptions
        do {
            try audio.setCategory(.playback, mode: .default, options: [])
            try audio.setActive(true)
        } catch {
            restoreCategory(audio)
            status = "Media session unavailable"
            return
        }
        enabled = true
        commands = 0
        session = UUID()
        let id = session
        let center = MPRemoteCommandCenter.shared()
        @MainActor func register(_ command: MPRemoteCommand, _ control: SystemTransport?) {
            let wasEnabled = command.isEnabled
            let token = command.addTarget(handler: Self.handler(control) { [weak self, weak remote] event in
                guard let self, self.enabled, self.session == id, let remote else { return }
                self.commands += 1
                remote.receiveSystemCommand(event)
            })
            targets.append((command, token, wasEnabled))
        }
        register(center.playCommand, .play)
        register(center.pauseCommand, .pause)
        register(center.togglePlayPauseCommand, .toggle)
        register(center.nextTrackCommand, .next)
        register(center.previousTrackCommand, .previous)
        register(center.changePlaybackPositionCommand, nil)
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: audio, queue: .main
        ) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                if self?.session == id { self?.stop("Interrupted", release: false) }
            }
        }
        reset = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.session == id { self?.stop("Media services restarted", release: false) }
            }
        }
        status = "Sent to Now Playing"
        publish(item, position: remote.position, cover: remote.artwork)
    }

    // MediaPlayer may call the handler off the main thread. Extract only
    // the transport value here. No networking blocks the system callback.
    private nonisolated static func handler(_ kind: SystemTransport?,
        deliver: @escaping @MainActor @Sendable (SystemTransport) -> Void
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            let control: SystemTransport
            if let kind { control = kind }
            else if let scrub = event as? MPChangePlaybackPositionCommandEvent,
                    scrub.positionTime.isFinite, scrub.positionTime >= 0 {
                control = .seek(scrub.positionTime)
            } else { return .commandFailed }
            Task { @MainActor in deliver(control) }
            return .success
        }
    }

    func publish(_ item: Snapshot, position: Double?, cover: UIImage?) {
        guard enabled else { return }
        guard item.state != .stopped else { stop("Playback stopped"); return }
        guard let context = item.context else { return }
        let center = MPRemoteCommandCenter.shared()
        let canPlay = item.tickets["play"] != nil
        let canPause = item.tickets["pause"] != nil
        center.playCommand.isEnabled = canPlay
        center.pauseCommand.isEnabled = canPause
        center.togglePlayPauseCommand.isEnabled = canPlay || canPause
        center.previousTrackCommand.isEnabled = item.tickets["previous"] != nil
        center.nextTrackCommand.isEnabled = item.tickets["next"] != nil
        center.changePlaybackPositionCommand.isEnabled = item.tickets["seek"] != nil && item.duration != nil
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title.isEmpty ? "Cider on PC" : item.title,
            MPNowPlayingInfoPropertyExternalContentIdentifier: context,
            MPMediaItemPropertyArtist: item.artist,
            MPMediaItemPropertyAlbumTitle: item.album,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: item.state == .playing ? (item.rate ?? 1) : 0.0
        ]
        if let duration = item.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let position { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position }
        if image !== cover {
            image = cover
            artwork = cover.map { original in
                MPMediaItemArtwork(boundsSize: original.size) { _ in original }
            }
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        let animated = UserDefaults.standard.object(forKey: "motionCovers") as? Bool ?? true
        let supported = LockArtwork.supportedShapes
        let reduced = UIAccessibility.isReduceMotionEnabled
        let requests = animated && !reduced ? ArtworkPlaylist.lockScreenRequests(
            primary: item.animatedCover, square: item.squareCover, supported: supported
        ) : []
        if requests.isEmpty {
            if !animated { stillReason = "Animated artwork off" }
            else if reduced { stillReason = "Reduce Motion on" }
            else if supported.isEmpty { stillReason = "Unsupported on device" }
            else if item.animatedCover == nil && item.squareCover == nil { stillReason = "No video for this song" }
            else { stillReason = "No matching format" }
        }
        if motionRequests == requests {
            for clip in clips.values { info[clip.key] = clip.value }
        }
        // Remove old metadata before releasing its temporary video files.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if motionRequests != requests { updateAnimation(requests) }
    }

    private func updateAnimation(_ requests: [ArtworkPlaylist.Request]) {
        for task in motionTasks { task.cancel() }
        motionTasks.removeAll()
        motionRequests = requests
        clips.removeAll()
        motionErrors.removeAll()
        let id = session
        // Each supported variant can succeed independently. Merge into the
        // latest metadata so a slow download cannot rewind the playback clock.
        for request in requests {
            motionTasks.append(Task { [weak self] in
                do {
                    let asset = try await LockArtwork.load(request)
                    guard !Task.isCancelled, let self, self.session == id, self.motionRequests == requests else { return }
                    let center = MPNowPlayingInfoCenter.default()
                    guard var info = center.nowPlayingInfo else {
                        self.motionErrors[request] = "Session unavailable"
                        return
                    }
                    self.clips[request] = asset
                    for clip in self.clips.values { info[clip.key] = clip.value }
                    center.nowPlayingInfo = info
                } catch {
                    guard !Task.isCancelled, let self, self.session == id, self.motionRequests == requests else { return }
                    switch error {
                    case LockArtwork.Failure.playlist: self.motionErrors[request] = "No compatible video"
                    case LockArtwork.Failure.unsupported: self.motionErrors[request] = "Unsupported shape"
                    case LockArtwork.Failure.format: self.motionErrors[request] = "Incompatible file"
                    default: self.motionErrors[request] = "Video unavailable"
                    }
                }
            })
        }
    }

    func result(_ text: String) {
        if enabled { status = text }
    }

    func yieldToMusic() {
        #if PRIVATE_PLAYER
        yieldedToMusic = true
        #endif
        stop("Handed off to Apple Music", notifyOthers: false)
    }

    func stop(_ message: String = "Off", release: Bool = true, notifyOthers: Bool = true) {
        guard enabled else { return }
        session = UUID()
        enabled = false
        for (command, token, wasEnabled) in targets {
            command.removeTarget(token)
            command.isEnabled = wasEnabled
        }
        targets.removeAll()
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        if let reset { NotificationCenter.default.removeObserver(reset) }
        interruption = nil
        reset = nil
        keeping = false
        #if PRIVATE_PLAYER
        phoneVolume.detach()
        stopOutput()
        owner?.systemPlaybackEnded()
        owner = nil
        #endif
        cue?.stop()
        cue = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        updateAnimation([])
        image = nil
        artwork = nil
        let audio = AVAudioSession.sharedInstance()
        if release { try? audio.setActive(false, options: notifyOthers ? .notifyOthersOnDeactivation : []) }
        restoreCategory(audio)
        status = message
    }

    private func restoreCategory(_ audio: AVAudioSession) {
        if let previousCategory {
            try? audio.setCategory(previousCategory, mode: previousMode, options: previousOptions)
        }
        previousCategory = nil
    }

    #if PRIVATE_PLAYER
    private func stopOutput() {
        peakPlayer?.stop()
        peakPlayer = nil
        silentPlayer?.stop()
        silentPlayer = nil
    }

    private func startOutput() -> Bool {
        stopOutput()
        if liveWaveform, let player = MutedPeakPlayer() {
            peakPlayer = player
            return true
        }
        // Keep controls and cover art available even on a route that can't
        // start a muted audio queue. This fallback only contains zero samples.
        guard let player = try? AVAudioPlayer(data: PrivatePlayerAudio.silence()) else { return false }
        player.numberOfLoops = -1
        player.volume = 0
        guard player.prepareToPlay(), player.play() else { return false }
        silentPlayer = player
        return true
    }

    func keepActive(_ remote: Remote) {
        guard enabled, !keeping, remote.pairedLink != nil, let state = remote.state else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            guard startOutput() else { stop("Couldn't start audio"); return }
            owner = remote
            keeping = true
            remote.updateBandSubscription()
            phoneVolume.attach(remote)
            status = "Listening for controls"
            publish(state, position: remote.position, cover: remote.artwork)
        } catch { stop("Audio session unavailable") }
    }

    var loopRunning: Bool { peakPlayer?.running ?? (silentPlayer?.isPlaying == true) }

    func waveformStatus(_ remote: Remote) -> String {
        guard peakPlayer != nil else { return "Unavailable on this output" }
        guard loopRunning else { return "Stopped" }
        if remote.state?.state != .playing { return "Paused" }
        let now = ProcessInfo.processInfo.systemUptime
        if remote.meter.bands(at: now) != nil { return "6 bands · 0% volume" }
        return remote.meter.fresh(at: now) ? "Peak only · 0% volume" : "Waiting for PC levels"
    }
    #endif

    // Explicit one-shot diagnostic.
    func playTestSound() {
        guard enabled else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            let rate = 22050
            let count = rate / 5
            var wav = Data("RIFF".utf8)
            func append<T: FixedWidthInteger>(_ number: T) {
                withUnsafeBytes(of: number.littleEndian) { wav.append(contentsOf: $0) }
            }
            append(UInt32(36 + count * 2))
            wav.append(Data("WAVEfmt ".utf8))
            append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
            append(UInt32(rate)); append(UInt32(rate * 2))
            append(UInt16(2)); append(UInt16(16))
            wav.append(Data("data".utf8))
            append(UInt32(count * 2))
            for i in 0..<count {
                let t = Double(i) / Double(rate)
                let envelope = min(t * 300, 1) * exp(-32 * t)
                append(Int16(3200 * envelope * sin(2 * .pi * (710 - 900 * t) * t)))
            }
            cue = try AVAudioPlayer(data: wav)
            status = cue?.play() == true ? "Test sound sent" : "Sound unavailable"
        } catch { status = "Sound unavailable" }
    }
}

struct LockScreenSettings: View {
    let remote: Remote
    var body: some View {
        let player = remote.systemPlayer
        Section {
            #if PRIVATE_PLAYER
            Toggle(isOn: Binding(get: { player.automatic }, set: { value in
                player.setAutomatic(value, remote: remote)
            })) {
                Label("Lock Screen controls", systemImage: "lock.fill")
            }
            .tint(.pink)
            #else
            Toggle(isOn: Binding(get: { player.enabled }, set: { value in
                if value { player.start(remote) } else { player.stop() }
            })) {
                Label("Lock Screen controls", systemImage: "lock.fill")
            }
            .tint(.pink)
            .disabled(!player.enabled && (remote.pairedLink == nil || remote.state?.context == nil ||
                                         remote.state?.state == .stopped || remote.writing != nil))
            #endif
            #if PRIVATE_PLAYER
            if player.automatic {
                Toggle(isOn: Binding(get: { player.liveWaveform }, set: { player.setLiveWaveform($0) })) {
                    Label("Live waveform", systemImage: "waveform.path")
                }
                .tint(.pink)
            }
            WaveformTestButton(remote: remote)
            #endif
            if player.enabled || player.status != "Off" {
                LabeledContent("Now Playing", value: player.status)
            }
            if player.enabled {
                #if PRIVATE_PLAYER
                if player.keeping {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if player.liveWaveform {
                            LabeledContent("Waveform", value: player.waveformStatus(remote))
                        } else {
                            LabeledContent("Local audio", value: player.loopRunning ? "Running silently" : "Stopped")
                        }
                    }
                }
                #endif
                LabeledContent("Lock Screen artwork", value: player.motionStatus)
                let formats = LockArtwork.supportedShapes.map(\.rawValue).sorted()
                LabeledContent("Supported artwork formats", value: formats.isEmpty ? "None" : formats.joined(separator: ", "))
                LabeledContent("Commands received", value: String(player.commands))
                if !player.keeping {
                    Button("Play a short test sound on this device") { player.playTestSound() }
                        .font(.footnote)
                }
            }
        } footer: {
            #if PRIVATE_PLAYER
            Text("Your PC measures six frequency bands in Cider and sends only their levels. If unavailable, the waveform uses the overall peak. The app plays a muted signal and stays connected while locked, which may use extra data and battery. Tap the cover on the Lock Screen to expand it.")
            #else
            Text("For this session only. iOS may show the song and artwork while locked and pause other audio. Music stays on your PC. Controls may go idle while locked.")
            #endif
        }
    }
}
