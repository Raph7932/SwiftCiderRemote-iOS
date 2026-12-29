#if PRIVATE_PLAYER
import AVFoundation
import SwiftUI

@MainActor @Observable
final class PhoneVolume {
    private static let preference = "cider.phoneVolumeMode"
    private(set) var mode: VolumeSteps.Mode = .off
    private(set) var changes = 0
    private(set) var last = "Waiting"
    private var observation: NSKeyValueObservation?
    private var routeObserver: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private var token = UUID()
    private var outputs = [String]()
    private var steps = VolumeSteps(level: 0, now: 0)
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var route: [String] {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
    }

    init() {
        mode = VolumeSteps.Mode(rawValue: UserDefaults.standard.string(forKey: Self.preference) ?? "") ?? .off
    }

    func set(_ next: VolumeSteps.Mode, remote: Remote) {
        mode = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.preference)
        changes = 0
        attach(remote)
    }

    func detach() {
        token = UUID()
        pending?.cancel()
        pending = nil
        observation?.invalidate()
        observation = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        outputs = []
        last = "Waiting"
    }

    func attach(_ remote: Remote) {
        detach()
        guard mode != .off, remote.systemPlayer.keeping else { return }
        let audio = AVAudioSession.sharedInstance()
        let id = token
        outputs = route
        steps = VolumeSteps(level: audio.outputVolume, now: now)
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: audio, queue: .main
        ) { [weak self, weak remote] _ in
            Task { @MainActor in
                guard let self, let remote, self.token == id else { return }
                self.attach(remote)
            }
        }
        observation = Self.listen(audio) { [weak self, weak remote] old, new, time in
            guard let self, let remote, self.token == id else { return }
            self.receive(old: old, new: new, at: time, remote: remote)
        }
    }

    private nonisolated static func listen(_ audio: AVAudioSession,
        deliver: @escaping @MainActor @Sendable (Float, Float, TimeInterval) -> Void
    ) -> NSKeyValueObservation {
        audio.observe(\.outputVolume, options: [.old, .new]) { _, change in
            guard let old = change.oldValue, let new = change.newValue else { return }
            let time = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in deliver(old, new, time) }
        }
    }

    private func ready(_ remote: Remote) -> Bool {
        remote.systemPlayer.keeping && remote.systemPlayer.loopRunning &&
        !remote.offline && !remote.denied && !outputs.isEmpty && route == outputs &&
        !AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
    }

    private func receive(old: Float, new: Float, at time: TimeInterval, remote: Remote) {
        guard ready(remote), now - time < 0.5 else { attach(remote); return }
        switch steps.observe(old: old, new: new, at: time) {
        case .ignored: return
        case .reset:
            attach(remote)
            last = "Change ignored"
            return
        case .up, .down:
            changes += 1
            last = "\(steps.pending?.percent ?? 0)%"
        }
        guard mode == .match, let song = remote.state, song.context != nil else {
            _ = steps.take()
            return
        }
        guard pending == nil else { return }
        let id = token
        let followingVolume = remote.writing == "systemVolume"
        pending = Task { [weak self, weak remote] in
            // Combine nearby presses and give route-change notifications
            // time to invalidate the gesture before issuing any request.
            do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            guard let self, let remote, self.token == id else { return }
            while remote.writing == "systemVolume",
                  let latest = self.steps.pending, self.now - latest.time < 0.85 {
                do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            }
            guard self.token == id else { return }
            self.pending = nil
            guard let change = self.steps.take(), self.mode == .match, self.ready(remote),
                  self.steps.current(change, level: AVAudioSession.sharedInstance().outputVolume, now: self.now),
                  remote.writing == nil, !remote.changingTrack,
                  let current = remote.state, current.context == song.context,
                  current.state == song.state, followingVolume || current.volume == song.volume,
                  VolumeSteps.target(from: current.volume, percent: change.percent) != nil else { return }
            remote.receiveSystemCommand(.volume(change.percent)) { [weak self, weak remote] in
                guard let self, let remote else { return false }
                return self.token == id && self.mode == .match && self.ready(remote) &&
                       self.steps.current(change, level: AVAudioSession.sharedInstance().outputVolume, now: self.now)
            }
        }
    }
}

struct PhoneVolumeSettings: View {
    let remote: Remote

    var body: some View {
        let volume = remote.systemPlayer.phoneVolume
        Section {
            Picker(selection: Binding(get: { volume.mode }, set: { volume.set($0, remote: remote) })) {
                Text("Off").tag(VolumeSteps.Mode.off)
                Text("Test only").tag(VolumeSteps.Mode.test)
                Text("Match phone").tag(VolumeSteps.Mode.match)
            } label: {
                Label("Phone volume", systemImage: "speaker.wave.2.fill")
            }
            .tint(.pink)
            if volume.mode != .off {
                if let level = remote.state?.volume {
                    LabeledContent("Cider volume", value: level.formatted(.percent.precision(.fractionLength(0))))
                }
                LabeledContent("Changes detected", value: "\(volume.changes) · \(volume.last)")
            }
        } footer: {
            Text("Match phone sets Cider to the new phone level, including zero. The first change can make the PC much louder. Buttons, sliders and accessories can all change the level. Connecting alone sends nothing. Test only leaves Cider unchanged.")
        }
    }
}
#endif
