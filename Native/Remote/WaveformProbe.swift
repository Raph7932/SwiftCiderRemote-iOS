#if PRIVATE_PLAYER
import AVFoundation
import MediaPlayer
import SwiftUI

struct WaveformTestButton: View {
    let remote: Remote
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Waveform test", systemImage: "waveform")
        }
        .sheet(isPresented: $showing) {
            WaveformTestScreen(remote: remote)
        }
    }
}

private struct WaveformTestScreen: View {
    let remote: Remote
    @Environment(\.dismiss) private var dismiss
    @StateObject private var probe = WaveformProbe()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "speaker.slash.fill")
                            .font(.largeTitle).foregroundStyle(.pink).accessibilityHidden(true)
                        Text("0% player volume").font(.title2.bold())
                        if probe.loaded {
                            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                                let elapsed = probe.elapsed
                                let phase = WaveformSignal.isPulsing(at: elapsed) ? "Double pulses" : "Silence"
                                Text("\(phase) · \(Int(elapsed)) / 60 s").monospacedDigit()
                            }
                        } else {
                            Text(probe.message).foregroundStyle(.secondary)
                        }
                        if probe.loaded {
                            HStack {
                                Button(probe.paused ? "Resume" : "Pause") { probe.toggle() }
                                    .buttonStyle(.glass)
                                Button("Stop") { probe.stop() }.buttonStyle(.glassProminent)
                            }
                        } else {
                            Button("Start silent test") {
                                remote.systemPlayer.testingWaveform = true
                                remote.systemPlayer.stop()
                                probe.start()
                            }
                            .buttonStyle(.glassProminent)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .controlSize(.large)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                } footer: {
                    Text("The test runs on this device. It may pause other media and leaves your device volume alone.")
                }
                Section("Watch the system bars") {
                    Text("Lock your device or go to the Home Screen to check the Dynamic Island on iPhone.")
                    LabeledContent("Silence", value: "0–10, 20–30, 40–50 s")
                    LabeledContent("Double pulses", value: "10–20, 30–40, 50–60 s")
                    Text("Look for two quick jumps every second during the pulse sections and flat bars in between. Constant motion alone is inconclusive.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Waveform test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.pink)
        .onDisappear {
            guard remote.systemPlayer.testingWaveform else { return }
            probe.stop()
            remote.systemPlayer.testingWaveform = false
            remote.systemPlayer.startIfReady(remote)
        }
    }
}

// Keep a single player, item, playback rate and gain across all six phases.
// The only difference between phases is the PCM data before the volume control.
@MainActor
private final class WaveformProbe: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var message = "One minute · No PC required"
    @Published private(set) var paused = false
    @Published private var player: AVAudioPlayer?
    var loaded: Bool { player != nil }
    var elapsed: TimeInterval { player?.currentTime ?? 0 }
    private var targets: [(MPRemoteCommand, Any, Bool)] = []
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var sessionID = UUID()

    func start() {
        guard player == nil else { return }
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let source = try AVAudioPlayer(data: WaveformSignal.wav())
            source.volume = 0
            source.delegate = self
            player = source
            guard source.prepareToPlay(), source.volume == 0, source.play() else {
                stop("Couldn’t start muted playback. Try again.")
                return
            }
            let center = MPRemoteCommandCenter.shared()
            register(center.pauseCommand) { $0.setPaused(true) }
            register(center.playCommand) { $0.setPaused(false) }
            register(center.togglePlayPauseCommand) { $0.toggle() }
            register(center.stopCommand) { $0.stop() }
            NotificationCenter.default.addObserver(self, selector: #selector(interruption(_:)),
                name: AVAudioSession.interruptionNotification, object: session)
            NotificationCenter.default.addObserver(self, selector: #selector(reset(_:)),
                name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
            publish()
        } catch {
            stop("Couldn’t start the test. \(error.localizedDescription)")
        }
    }

    func toggle() { setPaused(!paused) }

    private func setPaused(_ value: Bool) {
        guard let player, paused != value else { return }
        if value {
            player.pause()
        } else {
            player.volume = 0
            guard player.volume == 0, player.play() else {
                stop("Couldn’t resume muted playback.")
                return
            }
        }
        paused = value
        publish()
    }

    private func publish() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: "0% waveform test",
            MPMediaItemPropertyArtist: "Pulses at 0:10, 0:30 and 0:50",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0,
            MPMediaItemPropertyPlaybackDuration: WaveformSignal.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed
        ]
        if let mark = UIImage(named: "Mark") {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: mark.size) { _ in mark }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func register(_ command: MPRemoteCommand,
                          action: @escaping @MainActor @Sendable (WaveformProbe) -> Void) {
        let id = sessionID
        let enabled = command.isEnabled
        command.isEnabled = true
        let token = command.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self, self.sessionID == id else { return }
                action(self)
            }
            return .success
        }
        targets.append((command, token, enabled))
    }

    @objc private func interruption(_ note: Notification) {
        if let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
           type == AVAudioSession.InterruptionType.began.rawValue {
            stop("Test interrupted. Start again when ready.")
        }
    }

    @objc private func reset(_ note: Notification) { stop("Audio reset. Start again when ready.") }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let source = self.player, ObjectIdentifier(source) == id else { return }
            self.stop(flag ? "One minute complete" : "Playback ended early.")
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let source = self.player, ObjectIdentifier(source) == id else { return }
            self.stop("Audio decoding failed. Start again to retry.")
        }
    }

    func stop(_ result: String = "Test stopped") {
        guard let previous else { return }
        sessionID = UUID()
        NotificationCenter.default.removeObserver(self)
        player?.delegate = nil
        player?.stop()
        player = nil
        paused = false
        for (command, token, enabled) in targets {
            command.removeTarget(token)
            command.isEnabled = enabled
        }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
        self.previous = nil
        message = result
    }
}
#endif
