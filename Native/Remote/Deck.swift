import SwiftUI

func clock(_ seconds: Double?) -> String {
    guard let seconds, (0...86400).contains(seconds) else { return "–:––" }
    return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
}

struct Deck: View {
    let remote: Remote
    let state: Snapshot
    var body: some View {
        VStack(spacing: 12) {
            TitleRow(remote: remote, state: state)
            TrackSlider(remote: remote, state: state)
            Transport(remote: remote, state: state)
            TrackSlider(remote: remote, state: state, volume: true)
        }
        .padding(.bottom, 12)
    }
}

struct TitleRow: View {
    let remote: Remote
    let state: Snapshot
    @State private var confirmAutoplay = false
    @State private var original: Snapshot?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: state.title.isEmpty ? "Nothing playing" : state.title)
                    .font(.title2.bold()).minimumScaleFactor(0.8)
                Text(verbatim: state.artist.isEmpty ? state.album : state.artist)
                    .font(.title3).foregroundStyle(.white.opacity(0.76))
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity).animation(.easeInOut(duration: 0.28), value: state.context)
            Menu {
                if !state.album.isEmpty { Text(verbatim: state.album) }
                Button("Speed  \(state.rate ?? 1, specifier: "%g")×", systemImage: "speedometer") {
                    remote.send("rate", from: state)
                }.disabled(state.tickets["rate"] == nil)
                Button(state.autoplay == true ? "Turn off Autoplay" : "Turn on Autoplay", systemImage: "infinity") {
                    original = state
                    confirmAutoplay = true
                }.disabled(state.tickets["autoplay"] == nil)
            } label: {
                Image(systemName: "ellipsis").frame(width: 32, height: 32)
                    .glassEffect(.regular.interactive(), in: Circle()).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Playback options")
            .disabled(remote.writing != nil)
            .confirmationDialog("Change Autoplay on the PC?", isPresented: $confirmAutoplay, titleVisibility: .visible) {
                Button("Change Autoplay") {
                    if let original { remote.send("autoplay", from: original) }
                }
            }
        }
    }
}

struct Transport: View {
    let remote: Remote
    let state: Snapshot
    var primaryOnly = false
    @State private var ask: Snapshot?
    @State private var confirm = false

    var body: some View {
        HStack(spacing: 0) {
            if !primaryOnly { control("shuffle", "shuffle", "Shuffle", 18, state.shuffle == true) }
            ForEach([-1, 0, 1], id: \.self) { direction in
                PlaybackButton(remote: remote, state: state, direction: direction,
                               size: (direction == 0 ? 35 : 30) + (primaryOnly ? 4 : 0))
            }
            if !primaryOnly {
                control("repeat", state.repeat == "one" ? "repeat.1" : "repeat",
                        "Repeat \(state.repeat ?? "unavailable")", 18, (state.repeat ?? "none") != "none")
            }
        }
        .buttonStyle(TransportPress())
        .disabled(remote.writing != nil)
        .confirmationDialog("Changing shuffle may reorder the PC queue.", isPresented: $confirm,
                            titleVisibility: .visible) {
            Button("Change shuffle") { if let ask { remote.send("shuffle", from: ask) } }
        }
    }

    private func control(_ action: String, _ icon: String, _ name: String,
                         _ size: CGFloat, _ on: Bool = false) -> some View {
        Button {
            if action == "shuffle" { ask = state; confirm = true }
            else { remote.send(action, from: state) }
        } label: {
            Image(systemName: icon).font(.system(size: primaryOnly ? size + 4 : size, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? Color.pink : Color.white)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
        }
        .accessibilityLabel(name).disabled(state.tickets[action] == nil)
    }
}

private struct PlaybackButton: View {
    let remote: Remote
    let state: Snapshot
    let direction: Int
    let size: CGFloat
    var small = false
    @State private var steps: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let playing = remote.pendingPlayback ?? (state.state == .playing)
        let action = direction < 0 ? "previous" : direction > 0 ? "next" : playing ? "pause" : "play"
        let name = direction < 0 ? "Previous" : direction > 0 ? "Next" : playing ? "Pause" : "Play"
        Button {
            if direction != 0 && !reduce {
                withAnimation(.timingCurve(0.26, 0.04, 0.22, 1, duration: 0.265)) { steps += 1 }
            }
            remote.send(action, from: state)
        } label: {
            Group {
                if direction == 0 {
                    ZStack {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: size, weight: .medium))
                            .id(playing)
                            .transition(swap)
                    }
                    .animation(reduce ? nil : .spring(duration: 0.27, bounce: 0.20), value: playing)
                } else {
                    SkipMark(steps: steps, side: size)
                        .scaleEffect(x: direction < 0 ? -1 : 1, y: 1)
                }
            }
            .foregroundStyle(.white)
            .frame(minWidth: 44, maxWidth: small ? 44 : .infinity, minHeight: small ? 44 : 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(TransportPress(small: small))
        .accessibilityLabel(name)
        .disabled(state.tickets[action] == nil || remote.pendingPlayback != nil ||
                  remote.writing != nil || remote.changingTrack || remote.offline)
    }

    private var swap: AnyTransition {
        if reduce { return .identity }
        let shrink = AnyTransition.scale(scale: 0.18).combined(with: .opacity)
        return .asymmetric(
            insertion: shrink.animation(.spring(duration: 0.25, bounce: 0.19).delay(0.065)),
            removal: shrink.animation(.easeIn(duration: 0.095)))
    }
}

// At the end of each step the two visible triangles are exactly where
// they began. Mirror the same motion for Previous.
private struct SkipMark: View, Animatable {
    var steps: CGFloat
    let side: CGFloat
    var animatableData: CGFloat {
        get { steps }
        set { steps = newValue }
    }

    var body: some View {
        let phase = steps - floor(steps)
        let width = side * 0.58
        ZStack {
            triangle(at: phase - 1.5, strength: phase)
            triangle(at: phase - 0.5, strength: 1)
            triangle(at: phase + 0.5, strength: 1 - phase)
        }
        .frame(width: width * 2, height: side)
        .accessibilityHidden(true)
    }

    private func triangle(at position: CGFloat, strength: CGFloat) -> some View {
        let width = side * 0.58
        return Image(systemName: "play.fill").resizable()
            .frame(width: width + 0.4, height: side * 0.67)
            .scaleEffect(strength)
            .opacity(strength)
            .offset(x: width * position)
    }
}

private struct TransportPress: ButtonStyle {
    var small = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let diameter: CGFloat = small ? 40 : 61
        configuration.label
            .scaleEffect(pressed && !reduce ? 0.79 : 1)
            .opacity(pressed ? 0.57 : 1)
            .background {
                Circle().fill(.white.opacity(pressed ? 0.13 : 0))
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(pressed || reduce ? 1 : 0.86)
                    .animation(reduce ? nil : .easeOut(duration: pressed ? 0.045 : 0.32), value: pressed)
            }
            .animation(reduce ? nil : pressed ? .easeOut(duration: 0.055) :
                        .spring(duration: 0.27, bounce: 0.26), value: pressed)
    }
}

struct TrackSlider: View {
    let remote: Remote
    let state: Snapshot
    var volume = false
    @State private var original: Snapshot?
    @State private var drag: Double?

    private var action: String { volume ? "volume" : "seek" }
    private var upper: Double { volume ? 100 : max(1, ceil(state.duration ?? 1) - 1) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: volume || state.state != .playing || remote.offline)) { _ in
            let elapsed = drag ?? remote.position
            VStack(spacing: 0) {
              HStack(spacing: 12) {
                if volume { Image(systemName: "speaker.fill") }
                slider
                if volume {
                    if let drag { Text("\(Int(drag))%") }
                    else { Image(systemName: "speaker.wave.3.fill") }
                }
              }
              if !volume {
                HStack {
                    Text(clock(elapsed))
                    Spacer()
                    Text("−" + clock(state.duration.map { max(0, $0 - (elapsed ?? 0)) }))
                }.foregroundStyle(.white.opacity(0.72))
              }
            }
            .font(.caption.weight(.medium)).monospacedDigit()
            .frame(minHeight: 44)
            .disabled(state.tickets[action] == nil || remote.writing != nil)
        }
    }

    private var currentValue: Double {
        if volume { return (state.volume ?? 0) * 100 }
        return remote.position ?? 0
    }

    private var value: Binding<Double> {
        Binding<Double>(get: {
            let sample = drag ?? currentValue
            return min(upper, max(0.0, sample))
        }, set: { proposed in
            if original == nil { original = state }
            drag = proposed
        })
    }

    private var slider: some View {
        let spoken = volume ? String(Int(value.wrappedValue)) + " percent" : clock(value.wrappedValue)
        return Slider(value: value, in: 0.0...upper, onEditingChanged: editing)
            .tint(.white)
            .accessibilityLabel(volume ? "Cider volume" : "Seek")
            .accessibilityValue(spoken)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(by: volume ? 1 : 5)
                case .decrement: adjust(by: volume ? -1 : -5)
                @unknown default: break
                }
            }
    }

    private func editing(_ began: Bool) {
        if began {
            if original == nil { original = state }
        } else { commit() }
    }

    private func adjust(by delta: Double) {
        original = state
        drag = min(upper, max(0.0, currentValue + delta))
        commit()
    }

    private func commit() {
        defer { drag = nil; original = nil }
        guard let drag, let original else { return }
        let value = Int(drag.rounded())
        remote.send(action, .number(value), from: original)
    }
}

struct MiniPlayer: View {
    let remote: Remote
    let state: Snapshot
    let expand: () -> Void
    var inlineOverride: Bool? = nil
    var placementChanged: ((Bool) -> Void)? = nil
    var covered = false
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    private var compact: Bool { inlineOverride ?? (placement == .inline) }
    private var image: UIImage? {
        if let row = remote.preview { return row.cover.flatMap { remote.thumbnails[$0] } }
        return remote.artwork
    }

    var body: some View {
        let layout = MiniBarLayout(compact: compact)
        let title = remote.preview?.title ?? state.title
        HStack(spacing: layout.spacing) {
            Button(action: expand) {
                HStack(spacing: 8) {
                    Sleeve(image: image, radius: layout.corner)
                        .frame(width: layout.side, height: layout.side)
                    VStack(alignment: .leading, spacing: 2) {
                        MiniTitle(title: title, canScroll: compact && !covered && inlineOverride == nil)
                            .font(.subheadline.bold()).id(title)
                        if !compact {
                            Text(verbatim: remote.preview == nil ? state.artist : "In Queue · Changing track")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityHint("Open Now Playing")
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                if drag.translation.height < -32 && abs(drag.translation.width) < -drag.translation.height { expand() }
            })
            PlaybackButton(remote: remote, state: state, direction: 0, size: 18, small: true)
            PlaybackButton(remote: remote, state: state, direction: 1, size: 17, small: true)
        }
        .buttonStyle(.plain)
        .padding(.leading, layout.leading)
        .padding(.trailing, layout.trailing)
        .onChange(of: compact, initial: true) { _, value in placementChanged?(value) }
        .background {
            if placement == nil { Capsule().fill(.ultraThinMaterial) }
        }
    }
}

private struct MiniTitle: View {
    let title: String
    let canScroll: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var phase
    @State private var textWidth: CGFloat = 0
    @State private var travel: CGFloat = 0

    var body: some View {
        let label = Text(verbatim: title).lineLimit(1)
        if canScroll && !reduce && phase == .active {
            // The measured text never participates in the bar's layout.
            label.hidden().overlay {
                GeometryReader { bounds in
                    let distance = max(0, textWidth - bounds.size.width)
                    label.fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                        .offset(x: direction == .rightToLeft ? travel : -travel)
                        .task(id: distance) {
                            travel = 0
                            guard distance > 1 else { return }
                            let duration = max(1.1, Double(distance) / 27)
                            while !Task.isCancelled {
                                do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                                withAnimation(.linear(duration: duration)) { travel = travel == 0 ? distance : 0 }
                                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                            }
                        }
                }
                .mask {
                    GeometryReader { box in
                        let overflow = textWidth - box.size.width
                        HStack(spacing: 0) {
                            LinearGradient(colors: [travel > 0 ? .clear : .white, .white],
                                           startPoint: .leading, endPoint: .trailing).frame(width: 8)
                            Color.white
                            LinearGradient(colors: [.white, overflow - travel > 1 ? .clear : .white],
                                           startPoint: .leading, endPoint: .trailing).frame(width: 8)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
        } else {
            label.minimumScaleFactor(0.90)
        }
    }
}
