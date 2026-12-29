import SwiftUI

struct SoundSheet: View {
    let remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var state: SoundState?
    @State private var message: String?
    @State private var loading = false
    @State private var pending: SoundState.Change?
    @State private var expanded = false
    @State private var failed = false
    @State private var session = UUID()

    private var connection: ObjectIdentifier? { remote.pairedLink.map { ObjectIdentifier($0) } }
    private var playing: Bool { remote.state?.state == .playing && !remote.offline }

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Label(message, systemImage: "exclamationmark.circle").font(.callout)
                }
                if connection == nil {
                    Label("Waiting for Cider on your PC", systemImage: "wifi.slash")
                } else if let state {
                    controls(state)
                        .disabled(pending != nil || failed)
                } else if !failed {
                    HStack { ProgressView(); Text("Reading sound settings…") }
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                ArtworkMesh(cover: remote.cover, meter: remote.meter, playing: playing, visible: true, shade: 0.44)
            }
            .navigationTitle("Sound").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if pending != nil { ProgressView().controlSize(.small).accessibilityLabel("Applying setting") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .onDisappear { pending = nil }
        .task(id: connection) {
            let id = UUID()
            session = id
            state = nil
            failed = false
            message = nil
            pending = nil
            loading = false
            guard let link = remote.pairedLink else { return }
            while !Task.isCancelled && session == id {
                if pending == nil { await refresh(link, id) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .task(id: pending?.ticket) {
            guard let change = pending, let link = remote.pairedLink else { return }
            let id = session
            // Finish any in-flight read and use its ticket only if the field still matches.
            let previous = change.previous
            while loading && !Task.isCancelled && id == session {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard !Task.isCancelled, id == session, remote.pairedLink === link else { return }
            defer { if session == id { pending = nil } }
            guard !failed, let state, previous == state.values[change.field],
                  let field = SoundState.Field(rawValue: change.field),
                  let fresh = state.change(field, to: change.value) else {
                message = "Cider changed. Check the latest setting and try again."
                return
            }
            do {
                let reply = try await link.setSound(fresh)
                guard !Task.isCancelled, id == session else { return }
                switch reply.result {
                case "confirmed": message = nil
                case "stale": message = "Cider changed. Check the latest setting and try again."
                default: message = "Cider couldn’t confirm this change. Check the PC."
                }
            } catch {
                guard !Task.isCancelled, id == session else { return }
                message = "Couldn’t confirm the change. Check Cider before trying again."
            }
            await refresh(link, id)
        }
    }

    private func refresh(_ link: Bridge, _ id: UUID) async {
        loading = true
        defer { if session == id { loading = false } }
        do {
            let updated = try await link.sound()
            guard id == session, !Task.isCancelled else { return }
            guard updated.values["listening"] != nil || updated.values["atmos"] != nil ||
                    updated.values["crossfade"] != nil || updated.values["automix"] != nil ||
                    updated.values["output"] != nil else { throw LinkError.invalid }
            state = updated
            if failed { message = nil }
            failed = false
        } catch {
            guard id == session, !Task.isCancelled else { return }
            failed = true
            message = "Sound settings unavailable. Check the Windows helper. Retrying…"
        }
    }

    @ViewBuilder private func controls(_ data: SoundState) -> some View {
        let values = data.values
        Section {
            if let raw = values["sampleRate"], let hz = Double(raw) {
                LabeledContent {
                    Text("\((hz / 1000).formatted()) kHz").monospacedDigit()
                } label: {
                    Label("PC output", systemImage: "hifispeaker")
                }
            }
            if values["output"] != nil {
                Picker(selection: choice(data, .output)) {
                    Text("Off").tag("off")
                    Text("Capture").tag("capture")
                    Text("Exclusive").tag("exclusive")
                } label: {
                    Label("Output Modes", systemImage: "cpu")
                }
                .pickerStyle(.menu)
                .accessibilityHint("Capture lets apps like OBS hear Cider. Exclusive bypasses the Windows mixer.")
            }
            if values["atmos"] != nil {
                Picker(selection: choice(data, .atmos)) {
                    Text("Off").tag("off")
                    Text("Standard").tag("standard")
                    Text("Binaural").tag("binaural")
                } label: { Label("Dolby Atmos", systemImage: "waveform.circle") }
                .pickerStyle(.menu)
            }
            if values["listening"] != nil {
                Picker(selection: choice(data, .listening)) {
                    Label("Off", systemImage: "power").tag("off")
                    Label("Gaming", systemImage: "gamecontroller").tag("game")
                    Label("Unwind", systemImage: "moon.stars").tag("antifatigue")
                    Label("Cozy", systemImage: "cup.and.saucer").tag("cozy")
                } label: { Label("Listening Modes", systemImage: "headphones") }
                .pickerStyle(.menu)
                .disabled(values["listeningAvailable"] != "on")
            }
        } footer: {
            if values["output"] != nil {
                Text("Capture lets apps like OBS hear Cider. Exclusive bypasses the Windows mixer.")
            }
            if values["listeningAvailable"] == "off" {
                Text("Listening Modes are unavailable during Atmos passthrough.")
            }
        }

        Section {
            toggle(data, .crossfade, "Crossfade", "arrow.triangle.branch")
            toggle(data, .automix, "Automix", "shuffle")
            if values["duration"] != nil || values["smoothSkip"] != nil ||
                values["tempoAlign"] != nil || values["vocalGuard"] != nil {
                DisclosureGroup("Transition settings", isExpanded: $expanded) {
                    if values["duration"] != nil {
                        Picker("Crossfade length", selection: choice(data, .duration)) {
                            if let raw = values["duration"], Int(raw) == nil { Text("\(raw) s").tag(raw) }
                            ForEach(0...30, id: \.self) { seconds in
                                Text("\(seconds) s").tag(String(seconds))
                            }
                        }
                    }
                    toggle(data, .smoothSkip, "Smooth Skip", "forward.end")
                    toggle(data, .tempoAlign, "Align tempo", "metronome")
                    toggle(data, .vocalGuard, "Vocal Guard", "mic")
                }
            }
        } footer: {
            if values["crossfade"] == "on" && values["crossfadeActive"] == "off" ||
                values["automix"] == "on" && values["automixActive"] == "off" {
                Text("Cider has temporarily suspended a transition effect for this playback.")
            }
        }
    }

    private func choice(_ data: SoundState, _ field: SoundState.Field) -> Binding<String> {
        Binding(get: {
            if pending?.field == field.rawValue, let pending { return pending.value }
            return data.values[field.rawValue] ?? ""
        }, set: { value in
            guard pending == nil, !failed, remote.pairedLink != nil else { return }
            pending = data.change(field, to: value)
        })
    }

    @ViewBuilder private func toggle(_ data: SoundState, _ field: SoundState.Field, _ title: String, _ icon: String) -> some View {
        if data.values[field.rawValue] != nil {
            let selection = choice(data, field)
            Toggle(isOn: Binding(get: { selection.wrappedValue == "on" },
                                 set: { selection.wrappedValue = $0 ? "on" : "off" })) {
                Label(title, systemImage: icon)
            }
            .tint(.pink)
        }
    }
}
