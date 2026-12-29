import SwiftUI

struct HandoffButton: View {
    let remote: Remote
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Apple Music handoff", systemImage: "arrow.left.arrow.right")
                .frame(minHeight: 32)
        }
        .sheet(isPresented: $showing) {
            HandoffCheck(remote: remote)
                .presentationDragIndicator(.visible)
        }
    }
}

struct HandoffCheck: View {
    let remote: Remote
    @AppStorage("suggestHandoff") private var suggestHandoff = true
    @State private var sending = false
    @State private var receiving = false
    @State private var received: SongTransfer?
    @State private var phoneMessage: String?
    @State private var success = false
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var music = PhoneMusic()
    @State private var request = false
    @State private var meter = MusicEnvelope()

    var body: some View {
        NavigationStack {
            ZStack {
                ArtworkMesh(cover: music.cover, meter: meter, playing: false, visible: true, shade: 0.35)
                if phase != .active {
                    Color.black.ignoresSafeArea()
                } else if music.access == .allowed {
                    observations
                } else {
                    permission
                }
            }
            .navigationTitle("Apple Music handoff")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.disabled(sending || receiving)
                }
            }
        }
        .interactiveDismissDisabled(sending || receiving)
        .task { await music.begin(prompt: false) }
        .task(id: request) {
            if request {
                await music.begin()
                request = false
            }
        }
        .task(id: phase == .active && music.access == .allowed) {
            guard phase == .active, music.access == .allowed else { return }
            while !Task.isCancelled {
                music.sample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: music.song?.catalogue) { previous, current in
            if previous != current && !sending { success = false; message = nil }
        }
        .onChange(of: remote.state?.state) { _, current in
            if current != .playing && !sending { success = false }
        }
        .onChange(of: music.state) { _, current in
            if current != "Playing" { received = nil }
        }
        .onChange(of: remote.state?.context) { _, _ in
            received = nil
            if !receiving { phoneMessage = nil }
        }
        .onChange(of: phase) { _, next in
            if next != .active { music.clear() }
        }
        .onDisappear { music.clear() }
    }

    private var permission: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "music.note").font(.system(size: 44, weight: .medium))
                    .foregroundStyle(.pink).frame(width: 94, height: 94)
                    .glassEffect(.regular, in: .rect(cornerRadius: 26))
                Text("Pick up where you left off").font(.title2.bold())
                Text("Move the current song between Cider and Apple Music. Each player keeps its own Up Next.")
                switch music.access {
                case .checking:
                    ProgressView("Checking access…")
                case .missingDescription:
                    Text("The music permission description couldn’t be verified for this app or its host. No access was requested.")
                        .foregroundStyle(.orange)
                case .restricted:
                    Text("Media access is restricted on this device.").foregroundStyle(.orange)
                case .ready, .denied:
                    if music.access == .denied {
                        Text("Access is off. Check Settings → Privacy & Security → Media & Apple Music, then return here.")
                    } else {
                        Text("iOS may ask for media library access under LiveContainer’s name. Other apps in that host may share the permission.")
                            .foregroundStyle(.secondary)
                    }
                    Button(music.access == .denied ? "Check again" : "Check Apple Music") { request = true }
                        .buttonStyle(.glassProminent).tint(.pink).controlSize(.large)
                        .disabled(request)
                case .allowed: EmptyView()
                }
                Text("Only Continue on Cider sends a song ID and position to your PC.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).frame(maxWidth: 410).padding(28)
            .frame(maxWidth: .infinity).padding(.top, 32)
        }
    }

    @ViewBuilder private var transferControl: some View {
        if sending {
            HStack { ProgressView(); Text("Continuing on Cider…") }
        } else if success, let point = music.frozen {
            Label("Playing on Cider from \(clock(Double(point.ms) / 1000))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if remote.pairedLink == nil {
            Label("Connect to your paired PC to continue.", systemImage: "desktopcomputer")
        } else if let song = music.transfer, let pc = remote.state {
            if let action = pc.transferAction(song) {
                VStack(spacing: 12) {
                    Button {
                        guard !sending, !receiving else { return }
                        phoneMessage = nil
                        received = nil
                        sending = true
                        message = nil
                        Task {
                            message = await remote.continueOnPC(music, from: pc)
                            success = message == nil
                            sending = false
                        }
                    } label: {
                        Label("Continue on Cider at \(clock(Double(song.ms) / 1000))", systemImage: "desktopcomputer")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.glassProminent).tint(.pink)
                    .disabled(remote.writing != nil || remote.changingTrack)
                    Text(action == "continueNext"
                         ? "Pauses Apple Music, plays this song next on your PC, then continues Cider’s queue. Up Next on your phone stays as it is."
                         : "Pauses Apple Music if playing and resumes this song on your PC. Both queues stay as they are.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            } else {
                if pc.desktopSongID == song.id && pc.state != .paused {
                    Text("This song is already playing on Cider. Pause it to resume from the phone’s position.")
                } else {
                    Text("Waiting for the PC queue. Check that Cider has a song loaded and the helper is updated.")
                }
            }
        } else {
            Text("Choose a paused or playing Apple Music song with a catalogue ID and more than a second remaining.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if let message {
            Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
        }
    }

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    @ViewBuilder private var pcSection: some View {
        if let pc = remote.state, remote.pairedLink != nil {
            Section("Cider on PC") {
                HStack(spacing: 14) {
                    if let image = remote.artwork {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 10))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pc.title).font(.headline).lineLimit(2)
                        Text(pc.artist).foregroundStyle(.secondary).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("\(clock(remote.position)) / \(clock(pc.duration))")
                                .font(.subheadline.monospacedDigit())
                        }
                    }
                }.padding(.vertical, 4).privacySensitive()
                if receiving {
                    HStack { ProgressView(); Text("Continuing in Apple Music…") }
                } else if let received, pc.state == .paused, received.id == music.song?.catalogue {
                    Label("Playing in Apple Music from \(clock(received.seconds))", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if let source = DesktopTransfer(pc) {
                    if let destination = music.destination {
                        VStack(spacing: 12) {
                            Button {
                                guard !receiving, !sending else { return }
                                receiving = true
                                success = false
                                message = nil
                                phoneMessage = nil
                                Task {
                                    defer { receiving = false }
                                    do {
                                        received = try await remote.continueOnPhone(music, from: pc, to: destination)
                                    } catch let error as PhoneHandoffError {
                                        phoneMessage = error.message
                                    } catch {
                                        phoneMessage = "Check both players before trying again."
                                    }
                                }
                            } label: {
                                Label("Continue on \(device)", systemImage: device.lowercased())
                                    .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.glassProminent).tint(.pink)
                            .disabled(sending || remote.writing != nil || remote.changingTrack)
                            Text(source.song.id == music.song?.catalogue
                                 ? "Pauses Cider and resumes this song in Apple Music. Both queues stay as they are."
                                 : "Pauses Cider and plays this song next in Apple Music. Your existing Up Next follows it.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    } else {
                        Text("Load a song in Apple Music first so you can keep Up Next.").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Choose a Cider song with a catalogue ID and more than a second remaining.")
                        .foregroundStyle(.secondary)
                }
                if let phoneMessage {
                    Label(phoneMessage, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }

    private var observations: some View {
        List {
            pcSection
            Section {
                HStack(spacing: 16) {
                    Group {
                        if let image = music.cover?.image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "music.note").font(.largeTitle)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.thinMaterial)
                        }
                    }
                    .frame(width: 78, height: 78).clipShape(.rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(music.title ?? (music.song == nil ? "No song returned" : "Untitled"))
                            .font(.headline).lineLimit(2)
                        if let artist = music.artist { Text(artist).foregroundStyle(.secondary).lineLimit(1) }
                        Text(music.state).font(.subheadline.weight(.medium))
                    }
                }.padding(.vertical, 6).privacySensitive()
                if let song = music.song, let time = song.position {
                    VStack(spacing: 6) {
                        if let total = song.duration {
                            ProgressView(value: time, total: total).tint(.white)
                        }
                        HStack {
                            Text(clock(time))
                            Spacer()
                            Text(music.motion)
                            Spacer()
                            Text(clock(song.duration))
                        }.font(.footnote.monospacedDigit())
                    }
                    .padding(.vertical, 4)
                } else {
                    LabeledContent("Position", value: "Unavailable")
                }
                if !receiving { transferControl }
            } header: {
                Text("Apple Music")
            }
            Section {
                Toggle("Suggest on open", isOn: $suggestHandoff).tint(.pink)
            } footer: {
                Text("Checks for your Apple Music song when you open Swift Cider. Only tapping Continue on Cider sends the song ID and position.")
            }
            Section {
                LabeledContent("Catalogue ID", value: music.song?.catalogue == nil ? "Unavailable" : "Present")
                LabeledContent("Queue position", value: music.song?.row.map { String($0) } ?? "Unavailable")
                LabeledContent("Shuffle", value: music.shuffle)
                LabeledContent("Repeat", value: music.repeatMode)
            } header: {
                Text("Song details")
            } footer: {
                Text(music.song == nil
                     ? "Try playing a song in Apple Music, then return here. You can also try MusicKit below."
                     : "A queue position tells us where the song sits. It doesn’t reveal the upcoming songs.")
            }
            Section {
                if let result = music.comparison {
                    LabeledContent("Current entry", value: result.entry ?? "Unavailable").privacySensitive()
                    LabeledContent("Position", value: clock(result.position)).monospacedDigit()
                    LabeledContent("Song ID", value: result.idStatus)
                } else {
                    Button { music.compare() } label: {
                        Label("Compare with MusicKit", systemImage: "music.note.list")
                    }
                }
            } header: {
                Text("MusicKit")
            } footer: {
                Text("The comparison stays on this device. Apple Music doesn’t share the full Up Next list.")
            }
        }
        .scrollContentBackground(.hidden)
    }
}
