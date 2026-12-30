import SwiftUI

enum Pane: Hashable {
    case home, new, library, settings, search, player, queue, lyrics
}

struct Immersive: View {
    let remote: Remote
    @State private var pane: Pane = .home
    @State private var playerOpen = false
    @State private var widePlayer = false
    @State private var showWords = true
    @State private var playerInfo = false
    @State private var playerSound = false
    @State private var barFrame = CGRect.zero
    @State private var barInline = false
    private var playerVisible: Bool { playerOpen || (!remote.remembered && pane == .home) }
    @AppStorage("padLandscapeStyle") private var landscapeStyle = PadStyle.solarium
    @AppStorage("padPortraitStyle") private var portraitStyle = PadStyle.sonoma
    @AppStorage("motionCovers") private var motionCovers = true
    @AppStorage("suggestHandoff") private var suggestHandoff = true
    @Environment(\.scenePhase) private var phase
    @State private var checkedOpen = false
    @State private var offered: String?
    @State private var showHandoff = false
    @State private var showSound = false
    @State private var info = false
    @State private var forget = false
    @State private var adjustLyrics = false
    @State private var collectionOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var displayedMotion: URL?
    private var motion: URL? {
        guard motionCovers, !remote.offline, phase != .background,
              remote.state?.state == .playing || remote.state?.state == .paused,
              !info, !showSound, !showHandoff, !reduceMotion, !reduceTransparency else { return nil }
        return remote.state?.animatedCover ?? remote.state?.squareCover
    }

    private var playing: Bool { remote.state?.state == .playing && !remote.offline }
    private var meshStatus: String {
        if reduceTransparency { return "Reduce Transparency" }
        if reduceMotion { return "Reduce Motion" }
        if remote.cover == nil { return "Waiting for artwork" }
        guard playing else { return "Paused" }
        return remote.meter.fresh(at: ProcessInfo.processInfo.systemUptime) ? "Live audio" : "No audio levels"
    }

    var body: some View {
        TabView(selection: $pane) {
            if remote.remembered {
                Tab("Home", systemImage: "house.fill", value: Pane.home) { content(.home) }
                Tab("New", systemImage: "square.grid.2x2.fill", value: Pane.new) { content(.new) }
                Tab("Library", systemImage: "square.stack.fill", value: Pane.library) { content(.library) }
                Tab("Settings", systemImage: "gearshape.fill", value: Pane.settings) { settingsTab }
                Tab(value: Pane.search, role: .search) { content(.search) }
            } else {
                // The temporary trial has no expandable mini player.
                Tab("Now Playing", systemImage: "play.circle", value: Pane.home) { content(.player) }
                Tab("Queue", systemImage: "list.bullet", value: Pane.queue) { content(.queue) }
                Tab("Lyrics", systemImage: "quote.bubble", value: Pane.lyrics) { content(.lyrics) }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(Color(red: 1, green: 0.22, blue: 0.36))
        .modifier(PlayerAccessory(remote: remote, frame: $barFrame, inline: $barInline, covered: playerOpen, enabled: remote.remembered || pane != .home,
                                  expand: expandPlayer))
        .allowsHitTesting(!playerOpen)
        .accessibilityHidden(playerOpen)
        .overlay {
            if playerOpen {
                expandedPlayer
                    .sheet(isPresented: $playerSound) { soundPanel }
                    .sheet(isPresented: $playerInfo) { connectionPanel }
            }
        }
        .statusBarHidden(playerOpen && UIDevice.current.userInterfaceIdiom == .pad &&
                         !playerInfo && !playerSound)
        .onPreferenceChange(CollectionVisible.self) { collectionOpen = $0 }
        .tabBarMinimizeBehavior(.onScrollDown)
        .task(id: phase == .active && remote.previewLink != nil) {
            guard phase == .active, remote.previewLink != nil else { return }
            await PhoneMusic.watchLibrary(remote)
        }
        .task(id: phase == .active && remote.pairedLink != nil) {
            guard phase == .active, let link = remote.pairedLink else { return }
            do {
                try await Task.sleep(for: .milliseconds(450))
                guard pane != .library else { return }
                _ = try await link.library(LibraryQuery(.recent, collection: nil, search: ""), refresh: true)
                try Task.checkCancellation()
                guard pane != .library, remote.pairedLink === link else { return }
                _ = try await link.library(LibraryQuery(.playlists, collection: nil, search: ""), refresh: true)
            } catch { return }
        }
        .onChange(of: motionCovers) { _, _ in remote.publishSystemState() }
        .onChange(of: motion) { _, _ in displayedMotion = nil }
        .onChange(of: phase) { _, next in
            if next == .background { checkedOpen = false }
        }
        .task(id: phase == .active && remote.state != nil && !remote.offline) {
            guard phase == .active, remote.state != nil, !remote.offline, !checkedOpen else { return }
            checkedOpen = true
            guard suggestHandoff, phase == .active, let pc = remote.state,
                  pc.tickets["handoff"] != nil || pc.tickets["continueNext"] != nil,
                  remote.remembered else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !playerOpen, !info, !showSound, !remote.offline, remote.writing == nil,
                  let id = await PhoneMusic.authorizedSong(), offered != id, !Task.isCancelled,
                  pc.desktopSongID != id || pc.state == .paused else { return }
            offered = id
            showHandoff = true
        }
        .sheet(isPresented: $showHandoff) {
            HandoffCheck(remote: remote)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSound) { soundPanel }
        .sheet(isPresented: $info) { connectionPanel }
    }

    private func expandPlayer() {
        if remote.remembered {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            playerOpen = true
        } else { pane = .home }
    }

    @ViewBuilder private var expandedPlayer: some View {
        if let state = remote.state {
            MusicPlayer(remote: remote, state: state, motion: motion, origin: barFrame, inlineOrigin: barInline,
                        active: playerVisible && !playerInfo && !playerSound && phase == .active,
                        close: { playerOpen = false }, connection: { playerInfo = true },
                        sound: { playerSound = true })
                .tint(.white)
                .overlay(alignment: .top) { noticeBanner.padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 90 : 32) }
        } else {
            playerContent(.player)
        }
    }

    private var soundPanel: some View {
        SoundSheet(remote: remote)
            .presentationDetents([.fraction(0.62), .large])
            .presentationDragIndicator(.visible)
    }

    private var settingsTab: some View {
        NavigationStack {
            List {
                Section {
                    Button { info = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "desktopcomputer")
                                .font(.title2).frame(width: 46, height: 46)
                                .background(.white.opacity(0.10), in: .rect(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Cider on PC").font(.headline)
                                Text(remote.status).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle()).padding(.vertical, 5)
                    }.buttonStyle(.plain)
                    NavigationLink {
                        TailscaleSettings(remote: remote)
                    } label: {
                        Label("Tailscale", systemImage: "network")
                    }
                }
                Section("Playback") {
                    Button { showSound = true } label: {
                        Label("Sound settings", systemImage: "slider.horizontal.3")
                    }.disabled(remote.pairedLink == nil || remote.offline)
                    HandoffButton(remote: remote)
                    Toggle(isOn: $suggestHandoff) { Label("Suggest handoff", systemImage: "iphone.and.arrow.forward") }
                }
                Section {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        PadStylePicker(selection: $landscapeStyle, label: "Landscape")
                        PadStylePicker(selection: $portraitStyle, label: "Portrait")
                        Text("Spectrum Deck shows recent Cider volume peaks. Narrow windows use the compact player.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle(isOn: $motionCovers) { Label("Animated artwork", systemImage: "livephoto") }
                    NavigationLink {
                        LyricTimingControls().padding().navigationTitle("Word timing")
                    } label: { Label("Word timing", systemImage: "quote.bubble") }
                } header: { Text("Now Playing") } footer: {
                    Text("Animated covers stream on Wi-Fi and mobile data. Reduce Motion keeps the still cover.")
                }
                #if PRIVATE_PLAYER
                PhoneVolumeSettings(remote: remote)
                #endif
                LockScreenSettings(remote: remote)
                Section {
                    LabeledContent("Swift Cider", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .tint(.pink)
            .overlay(alignment: .top) { noticeBanner }
        }
        .safeAreaInset(edge: .bottom, spacing: 6) {
            if #available(iOS 26.1, *) {
                EmptyView()
            } else if let state = remote.state {
                MiniPlayer(remote: remote, state: state, expand: expandPlayer)
                    .frame(maxWidth: 560).padding(.horizontal, 16).opacity(playerOpen ? 0 : 1)
            }
        }
    }

    private var connectionPanel: some View {
            NavigationStack {
                List {
                    Section { HandoffButton(remote: remote) }
                    #if PRIVATE_PLAYER
                    PhoneVolumeSettings(remote: remote)
                    #endif
                    LockScreenSettings(remote: remote)
                    LabeledContent("Connection", value: remote.status)
                    LabeledContent("Network", value: remote.route)
                    LabeledContent("Network changes", value: String(remote.routeChanges))
                    LabeledContent("Cover", value: remote.state?.animatedCover != nil ? "Animation available" :
                                   remote.artwork == nil ? "Unavailable" : "Still")
                    Toggle("Animated artwork", isOn: $motionCovers).tint(.pink)
                    Text("Streams available cover videos from Apple on Wi-Fi and mobile data. Reduce Motion keeps the still cover.")
                        .font(.footnote).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        LabeledContent("Background", value: meshStatus)
                    }
                    if let date = remote.checkedAt {
                        LabeledContent("Last snapshot", value: date.formatted(date: .omitted, time: .standard))
                    }
                    if let ms = remote.lastReadMS { LabeledContent("Snapshot round trip", value: "\(ms) ms") }
                    if let ms = remote.lastControlMS { LabeledContent("Last control reply", value: "\(ms) ms") }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        LabeledContent("Playback clock", value: remote.clockLocked ? "Live sync" : "Snapshot")
                    }
                    LabeledContent("Event ID", value: String(remote.eventID))
                    LabeledContent("Lyrics", value: remote.state?.assets?.lyrics?.label ?? "Unavailable")
                    Button("Refresh from Cider") { remote.reload(); info = false; playerInfo = false }
                    Section {
                        if remote.remembered {
                            Button("Forget this PC", role: .destructive) { forget = true }
                                .confirmationDialog("Forget this PC and stop reconnecting?", isPresented: $forget) {
                                    Button("Forget PC", role: .destructive) { info = false; remote.forget() }
                                }
                        } else {
                            Button("Disconnect", role: .destructive) { info = false; remote.disconnect() }
                        }
                    } footer: {
                        Text(remote.remembered
                             ? "This iPhone or iPad reconnects when you open Swift Cider. To block access from the PC, choose Forget all devices in the tray menu."
                             : "Temporary connection. Remove the trial permission in Cider when finished.")
                    }
                }
                .scrollContentBackground(.hidden)
                .background {
                    ArtworkMesh(cover: remote.cover, meter: remote.meter, playing: playing, visible: info || playerInfo, shade: 0.42)
                }
                .navigationTitle("Cider on PC").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { info = false; playerInfo = false } }
            }
            .presentationDetents([.medium, .large])
    }

    // Give the system zoom the entire tab, including the regions behind
    // the status bar and tab accessory. Inset rows, never the navigation stack.
    @ViewBuilder private func content(_ page: Pane) -> some View {
        if !remote.denied && (page == .home || page == .library ||
                              ((page == .new || page == .search) && remote.state != nil)) {
            let browser = LibraryScreen(remote: remote, visible: pane == page && phase == .active && !playerOpen,
                                        page: page, connection: { info = true }, sound: { showSound = true })
                .background {
                    ArtworkMesh(cover: remote.cover, meter: remote.meter, playing: playing,
                                visible: phase == .active && page == pane && !playerOpen && !info && !showSound && !showHandoff && !collectionOpen,
                                shade: 0.34)
                }
                // Keep navigation responsive through Smooth Skip. Library
                // actions check the playback state and ticket individually.
                .overlay(alignment: .top) { noticeBanner }
            if #available(iOS 26.1, *) {
                browser
            } else {
                browser.safeAreaInset(edge: .bottom, spacing: 6) {
                    if let state = remote.state {
                        MiniPlayer(remote: remote, state: state, expand: expandPlayer)
                            .frame(maxWidth: 560).padding(.horizontal, 16).opacity(playerOpen ? 0 : 1)
                    }
                }
            }
        } else {
            playerContent(page)
        }
    }

    @ViewBuilder private var noticeBanner: some View {
        if let message = remote.notice {
            Button { remote.notice = nil } label: {
                HStack {
                    Text(message).font(.callout)
                    Image(systemName: "xmark.circle.fill")
                }.padding(12).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
            }.padding(.horizontal)
        }
    }

    private func playerContent(_ page: Pane) -> some View {
        ZStack {
            ArtworkMesh(cover: remote.cover, meter: remote.meter, playing: playing,
                        visible: (page == .player ? playerVisible : page == pane && !playerOpen)
                            && !info && !showSound && !showHandoff && !playerInfo && !playerSound,
                        shade: page == .player ? 0.10 : page == .queue ? 0.39 : 0.34)
            if page == .player, playerVisible, !playerOpen, let url = motion {
                MotionBackdrop(url: url, playing: playing) { ready in
                    guard motion == url else { return }
                    displayedMotion = ready ? url : nil
                }
                .id(url)
                .transition(.opacity)
            }
            VStack(spacing: 6) {
                if page == .player || page == .lyrics || page == .queue { header(page) }
                noticeBanner
                if let state = remote.state {
                    VStack(spacing: 6) {
                        switch page {
                        case .player:
                            PlayerSurface(remote: remote, state: state, expanded: motion != nil && motion == displayedMotion,
                                          showWords: showWords, active: playerVisible && !playerInfo && !playerSound && phase == .active)
                                .onGeometryChange(for: Bool.self) { geometry in
                                    geometry.size.width > geometry.size.height && geometry.size.width >= 570
                                } action: { widePlayer = $0 }
                        case .home, .new, .library, .settings, .search:
                            EmptyView() // Connected browsers own the full tab above.
                        case .queue:
                            QueueView(remote: remote, state: state, visible: pane == .queue && !playerOpen).frame(maxWidth: .infinity)
                        case .lyrics:
                            LyricsView(remote: remote, lyrics: state.assets?.lyrics, visible: pane == .lyrics && !playerOpen)
                                .id(state.context).frame(maxWidth: .infinity)
                            if adjustLyrics && state.assets?.lyrics?.timed == true {
                                LyricTimingControls().frame(maxWidth: 530).padding(.horizontal, 16)
                            }
                        }
                        if #available(iOS 26.1, *) {
                            EmptyView()
                        } else if page != .player {
                            MiniPlayer(remote: remote, state: state, expand: expandPlayer)
                                .frame(maxWidth: 560).padding(.horizontal, 16).opacity(playerOpen ? 0 : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .disabled(remote.offline || remote.changingTrack)
                    .opacity(remote.offline ? 0.58 : 1)
                } else {
                    Spacer()
                    if remote.denied {
                        ContentUnavailableView("Access denied", systemImage: "lock.fill",
                                               description: Text("Check the helper in the Windows tray. If this device was forgotten, tap Cider, forget this PC and pair again."))
                    } else if remote.offline && remote.remembered {
                        ContentUnavailableView("Waiting for your PC", systemImage: "desktopcomputer",
                                               description: Text("Open Cider on the PC and check Tailscale. Swift Cider will reconnect automatically."))
                    } else if remote.offline {
                        ContentUnavailableView("Connection lost", systemImage: "wifi.slash",
                                               description: Text("Check Tailscale and the PC bridge. Commands won’t be replayed."))
                    } else { ProgressView("Reading Cider…") }
                    Spacer()
                }
            }.padding(.vertical, 8)
        }
    }

    private func header(_ page: Pane) -> some View {
        HStack(spacing: 10) {
            if page == .player && playerOpen {
                Button { playerOpen = false } label: {
                    Image(systemName: "chevron.down").font(.headline).frame(width: 30, height: 30)
                }.buttonStyle(.glass).accessibilityLabel("Minimise Now Playing")
            }
            Button {
                if playerOpen { playerInfo = true } else { info = true }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: remote.offline ? "wifi.slash" : "desktopcomputer")
                    Text(remote.offline ? "Reconnecting…" : "Cider")
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 5).frame(minHeight: 30)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Cider connection, " + remote.status)
            Spacer()
            if page == .player, widePlayer, remote.state?.assets?.lyrics?.lines.isEmpty == false {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { showWords.toggle() }
                } label: {
                    Image(systemName: showWords ? "quote.bubble.fill" : "quote.bubble")
                        .font(.body.weight(.semibold)).frame(width: 28, height: 30)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(showWords ? "Show full controls" : "Show immersive lyrics")
            }
            if remote.offline {
                Button("Retry") { remote.reload() }.buttonStyle(.glass)
            } else if remote.changingTrack {
                HStack(spacing: 8) {
                    if remote.preview == nil || page != .player { ProgressView().controlSize(.small) }
                    Text(remote.writing == "previous" ? "Going back" : "Changing track")
                        .font(.subheadline.weight(.medium))
                }
            } else if let action = remote.writing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(action == "move" ? "Checking order" : "Syncing").font(.caption.weight(.medium))
                }
            } else if page == .lyrics, let lyrics = remote.state?.assets?.lyrics {
                if lyrics.timed {
                    Button {
                        adjustLyrics.toggle()
                    } label: {
                        Label(adjustLyrics ? "Done" : lyrics.label, systemImage: adjustLyrics ? "checkmark" : "slider.horizontal.3")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel(adjustLyrics ? "Finish adjusting lyrics" : "Adjust lyric timing")
                } else {
                    Text(lyrics.label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            } else if remote.pairedLink != nil {
                Button {
                    if playerOpen { playerSound = true } else { showSound = true }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body.weight(.semibold)).frame(width: 28, height: 30)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Sound settings")
            }
        }.frame(minHeight: 44).padding(.horizontal, 20)
    }
}

private struct PlayerSurface: View {
    let remote: Remote
    let state: Snapshot
    let expanded: Bool
    let showWords: Bool
    let active: Bool
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let wide = w > h && w >= 570 && !type.isAccessibilitySize
            if wide, showWords, let lyrics = state.assets?.lyrics, !lyrics.lines.isEmpty {
                let column = w * 0.42
                let side = max(62, min(column - 36, h - (h >= 490 ? 235 : 176)))
                HStack(spacing: 16) {
                    ViewThatFits(in: .vertical) {
                        landscapeDeck(side: side, volume: h >= 490)
                        ScrollView { landscapeDeck(side: side, volume: true) }
                    }
                    .frame(width: column)
                    LyricsView(remote: remote, lyrics: lyrics, visible: active, immersive: true)
                        .id(state.context)
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .black, location: 0.10),
                                                   .init(color: .black, location: 0.90),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                }
                .padding(.horizontal, 24).frame(width: w, height: h)
                .background {
                    if expanded {
                        LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea()
                    }
                }
            } else if wide {
                HStack(spacing: 44) {
                    album.frame(width: max(80, min(w * 0.41, h - 16)))
                    ViewThatFits(in: .vertical) {
                        Deck(remote: remote, state: state)
                        ScrollView { Deck(remote: remote, state: state) }
                    }.frame(maxWidth: w * 0.48)
                }.padding(.horizontal, 28).frame(width: w, height: h)
            } else {
                let size = min(w - 60, max(110, h - 302), 480)
                ScrollView {
                    VStack(spacing: 20) {
                        Spacer(minLength: 0)
                        album.frame(width: max(72, size))
                        Spacer(minLength: 0)
                        Deck(remote: remote, state: state).frame(maxWidth: 496)
                    }
                    .padding(.horizontal, 30).frame(width: w).frame(minHeight: h)
                }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
            }
        }
    }

    private func landscapeDeck(side: CGFloat, volume: Bool) -> some View {
        VStack(spacing: 3) {
            album.frame(width: side, height: side).padding(.bottom, 6)
            TitleRow(remote: remote, state: state)
            TrackSlider(remote: remote, state: state)
            Transport(remote: remote, state: state)
            if volume { TrackSlider(remote: remote, state: state, volume: true) }
        }
    }

    private var album: some View {
        let playing = state.state == .playing
        return Sleeve(image: remote.artwork, radius: 14)
            .opacity(expanded ? 0 : 1)
            .animation(reduce ? nil : .easeInOut(duration: 0.4), value: expanded)
            .shadow(color: .black.opacity(0.32), radius: playing ? 22 : 10, y: playing ? 15 : 8)
            .scaleEffect(reduce ? 1 : remote.changingTrack ? 0.91 : playing ? 1 : 0.84)
            .animation(reduce ? nil : .spring(duration: 0.55, bounce: 0.15), value: playing)
            .overlay(alignment: .bottom) {
                if remote.changingTrack, let row = remote.preview {
                    HStack(spacing: 10) {
                        if let key = row.cover, let image = remote.thumbnails[key] {
                            Sleeve(image: image, radius: 7).frame(width: 42, height: 42)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("In Queue").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: row.title).font(.headline).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        ProgressView().controlSize(.small)
                    }
                    .padding(12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18))
                    .padding(.horizontal, 10)
                    .transition(reduce ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduce ? nil : .smooth(duration: 0.42), value: remote.changingTrack)
    }
}

// A quiet or disconnected source settles to dots. Each bar represents a
// different recent sample from Cider, shared across all visible player views.
struct PlaybackWave: View {
    let meter: MusicEnvelope
    let playing: Bool
    var width: CGFloat = 24
    var height: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let live = playing && scene == .active && !reduce
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !live)) { _ in
            let levels = meter.waveform(at: ProcessInfo.processInfo.systemUptime)
            let pitch = width / CGFloat(levels.count)
            HStack(spacing: pitch * 0.34) {
                ForEach(levels.indices, id: \.self) { index in
                    let amount = live ? CGFloat(levels[index]) : 0
                    let base = pitch * 0.66
                    Capsule().frame(width: base, height: base + (height - base) * amount)
                }
            }
            .frame(width: width, height: height)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Portrait · offline") { Immersive(remote: .canvas()).preferredColorScheme(.dark).tint(.white) }
#Preview("Wide · offline", traits: .landscapeLeft) { Immersive(remote: .canvas()).preferredColorScheme(.dark).tint(.white) }
#endif

private struct PlayerAccessory: ViewModifier {
    let remote: Remote
    @Binding var frame: CGRect
    @Binding var inline: Bool
    let covered: Bool
    let enabled: Bool
    let expand: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: enabled && remote.state != nil) {
                if let state = remote.state {
                    MiniPlayer(remote: remote, state: state, expand: expand,
                               placementChanged: { inline = $0 }, covered: covered)
                        .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? .infinity : 620)
                        .opacity(covered ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                            if rect.width > 0 && rect.height > 0 { frame = rect }
                        }
                }
            }
        } else {
            content
        }
    }
}
