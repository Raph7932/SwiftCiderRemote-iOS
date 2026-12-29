import SwiftUI

struct MusicPlayer: View {
    let remote: Remote
    let state: Snapshot
    let motion: URL?
    let origin: CGRect
    let inlineOrigin: Bool
    let active: Bool
    let close: () -> Void
    let connection: () -> Void
    let sound: () -> Void
    @AppStorage("padLandscapeStyle") private var landscapeStyle = PadStyle.solarium
    @AppStorage("padPortraitStyle") private var portraitStyle = PadStyle.sonoma
    @State private var selection: PlayerPanel?
    @State private var readyFilm: URL?
    @State private var timing = false
    @State private var audioDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .title3) private var nameSize: CGFloat = 20

    private var hasLyrics: Bool { state.assets?.lyrics?.lines.isEmpty == false }
    private var playing: Bool { state.state == .playing && !remote.offline }
    private var busy: Bool { remote.offline || remote.changingTrack }
    private var spring: Animation? { reduce ? nil : .spring(duration: 0.34, bounce: 0.20) }
    private var fade: Animation? { reduce ? nil : .smooth(duration: 0.22) }

    @State private var expanded = false
    @State private var dismissing = false
    @State private var releaseY: CGFloat = 0
    @State private var returnTime: Double = 0
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.30, bounce: 0.22)))
    private var pull: CGFloat = 0
    @GestureState private var interacting = false
    @State private var reading = false
    @State private var activity = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        GeometryReader { proxy in
            let edge = proxy.safeAreaInsets
            let width = proxy.size.width + edge.leading + edge.trailing
            let height = proxy.size.height + edge.top + edge.bottom
            let screen = proxy.frame(in: .global)
            let local = origin.offsetBy(dx: edge.leading - screen.minX, dy: edge.top - screen.minY)
            let bar = local.width > 0 && local.midY > height * 0.4 && local.midY < height
                ? local : CGRect(x: 16, y: max(0, height - edge.bottom - 124), width: width - 32, height: 54)
            let full = expanded || reduce
            let shift = full ? (reduce ? 0 : pull) : bar.minY
            let shrink = min(1, pull / max(height, 1))
            ZStack(alignment: .topLeading) {
                Color.black.opacity(expanded ? 0.40 * (1 - shrink) : 0)
                Group {
                    if UIDevice.current.userInterfaceIdiom == .pad,
                       proxy.size.width >= 740, proxy.size.height >= 560 {
                        tablet(proxy.size)
                    } else {
                        content(proxy)
                    }
                }
                    .padding(edge)
                    .frame(width: width, height: height)
                    .background(Color(white: 0.075))
                    .animation(.easeOut(duration: 0.16).delay(0.19)) { layer in
                        layer.opacity(dismissing && !reduce ? 0 : 1)
                    }
                    .overlay(alignment: .topLeading) {
                        MiniPlayer(remote: remote, state: state, expand: {}, inlineOverride: inlineOrigin)
                            .frame(width: bar.width, height: bar.height)
                            .offset(x: bar.minX)
                            .opacity(expanded || reduce ? 0 : 1)
                            .animation(.easeOut(duration: expanded ? 0.10 : 0.19), value: expanded)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    .mask(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: full ? min(54, pull * 0.45) : bar.height / 2,
                                         style: .continuous)
                            .frame(width: full ? width : bar.width, height: full ? height : bar.height)
                            .offset(x: full ? 0 : bar.minX)
                    }
                    .modifier(PlayerTravel(offset: shift, elapsed: returnTime,
                                           release: releaseY, destination: bar.minY))
                    .opacity(reduce && !expanded ? 0 : 1)
            }
            .frame(width: width, height: height)
            .offset(x: -edge.leading, y: -edge.top)
        }
        .onAppear {
            withAnimation(reduce ? .easeOut(duration: 0.16) : .spring(duration: 0.38, bounce: 0.14)) {
                expanded = true
            }
        }
        .accessibilityAction(.escape, dismiss)
        .sheet(isPresented: $timing) {
            LyricTimingControls().padding()
                .presentationDetents([.height(160)]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $audioDetails) {
            AudioQualitySheet(remote: remote)
                .presentationDetents([.height(350), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        }
    }

    private func dismiss() {
        guard !dismissing else { return }
        releaseY = pull
        dismissing = true
        if reduce {
            withAnimation(.easeOut(duration: 0.14)) { expanded = false } completion: { close() }
            return
        }
        // The cover and mask finish shrinking while the bar is still
        // settling. Keep the overlay alive until it meets the real bar.
        withAnimation(.smooth(duration: 0.39)) { expanded = false }
        withAnimation(.linear(duration: PlayerLanding.duration), completionCriteria: .removed) {
            returnTime = PlayerLanding.duration
        } completion: { close() }
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($pull) { sample, value, _ in
                if sample.translation.height > abs(sample.translation.width) {
                    value = sample.translation.height
                }
            }
            .onEnded { sample in
                guard sample.translation.height > abs(sample.translation.width) else { return }
                if sample.translation.height > 90 || sample.predictedEndTranslation.height > 215 { dismiss() }
            }
    }

    private func wakeControls() {
        activity &+= 1
        if reading { withAnimation(reduce ? nil : .spring(duration: 0.28, bounce: 0.16)) { reading = false } }
    }

    private func tablet(_ size: CGSize) -> some View {
        let landscape = size.width > size.height
        let style = landscape ? landscapeStyle : portraitStyle
        let panel = selection ?? (style == .one && hasLyrics ? .lyrics : .artwork)
        let open = panel != .artwork
        let classic = style == .classic
        let full = style == .solarium && !opaque
        let inset = min(58, size.width * 0.043)
        let column = (size.width - 3 * inset) / 2
        let room = size.height - (classic ? 236 : 100)
        let side = min(column, room) * (style == .spectrum ? 0.79 : 1)
        return ZStack {
            backdrop(dark: open, wide: true, fullBleed: false)
                .ignoresSafeArea()
            if (full || (style == .sonoma && !opaque)) && remote.artwork != nil {
                tabletArt(side: full ? max(size.width, size.height) : size.height, radius: 0)
                    .frame(width: size.width, height: size.height, alignment: .leading).clipped()
                    .mask(LinearGradient(colors: [.white, .white.opacity(full ? 0.7 : 0.45), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .overlay(.black.opacity(open ? 0.43 : 0.22))
                    .allowsHitTesting(false)
            }
            if style == .spectrum || style == .minimal {
                PadLevels(meter: remote.meter, running: playing && active && !reduce,
                          wave: style == .minimal)
            }
            VStack(spacing: 12) {
                HStack {
                    Button(action: dismiss) {
                        Image(systemName: "chevron.down").frame(width: 44, height: 44)
                    }.accessibilityLabel("Minimise Now Playing")
                    Spacer()
                    if remote.offline {
                        Button("Reconnect to Cider") { remote.reload() }
                    }
                    Spacer()
                    Menu {
                        PadStylePicker(selection: landscape ? $landscapeStyle : $portraitStyle)
                    } label: {
                        Label(style.rawValue, systemImage: "rectangle.on.rectangle")
                            .font(.headline).frame(minHeight: 44)
                    }.accessibilityLabel("Immersive style, " + style.rawValue)
                }
                .buttonStyle(.plain).simultaneousGesture(dismissDrag)
                HStack(spacing: inset) {
                    VStack(spacing: 14) {
                        let stacked = open && !classic
                        let edge = stacked ? min(column, max(110, room - 284)) : side
                        if remote.artwork == nil || (!full && (style != .sonoma || opaque)) {
                            tabletArt(side: edge, radius: style == .minimal ? 6 : 20)
                                .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
                                .simultaneousGesture(dismissDrag)
                        } else {
                            Color.clear.frame(height: edge).contentShape(Rectangle()).gesture(dismissDrag)
                        }
                        if stacked { tabletCard(style, width: column) }
                    }.frame(width: column)
                    if open {
                        panelBody(panel, wide: true)
                            .padding(.horizontal, 14)
                            .frame(width: column, height: room)
                    } else if classic {
                        title(compact: false).frame(width: column)
                    } else {
                        tabletCard(style, width: column)
                    }
                }
                .frame(maxHeight: .infinity)
                if classic {
                    HStack(spacing: 22) {
                        if open { title(compact: true).frame(maxWidth: 310) }
                        Transport(remote: remote, state: state, primaryOnly: open || size.width < 950)
                            .frame(width: open || size.width < 950 ? 200 : 310).disabled(busy)
                        VStack(spacing: 4) {
                            MusicSlider(remote: remote, state: state, volume: false) { audioDetails = true }
                            MusicSlider(remote: remote, state: state, volume: true)
                        }
                    }
                    .padding(.horizontal, 22).frame(height: 112)
                    .background(.regularMaterial, in: .rect(cornerRadius: 26))
                }
            }
            .padding(.horizontal, inset).padding(.top, 10).padding(.bottom, 22)
            .overlay(alignment: .top) {
                HStack(spacing: 16) {
                    toggle(.lyrics, symbol: "quote.bubble", label: "Lyrics", current: panel)
                    Button(action: sound) {
                        Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                    }.accessibilityLabel("Sound settings")
                    toggle(.queue, symbol: "list.bullet", label: "Playing Next", current: panel)
                }.frame(width: 180).buttonStyle(.plain).padding(.top, 10)
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(.white)
        .onChange(of: style) { _, _ in selection = nil }
        .animation(fade, value: panel)
        .animation(fade, value: style)
    }

    private func tabletArt(side: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            Sleeve(image: remote.preview?.cover.flatMap { remote.thumbnails[$0] } ?? remote.artwork,
                   radius: radius)
            if motion != nil, let url = state.squareCover, remote.preview == nil {
                MotionCover(url: url, playing: playing && active, onDisplay: { _ in }, square: true)
                    .id(url)
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: radius))
        .accessibilityHidden(true)
    }

    private func tabletCard(_ style: PadStyle, width: CGFloat) -> some View {
        VStack(spacing: 8) {
            title(compact: width < 380)
            MusicSlider(remote: remote, state: state, volume: false) { audioDetails = true }
            Transport(remote: remote, state: state, primaryOnly: width < 390)
                .disabled(busy)
                .background {
                    if style == .solarium { Capsule().fill(.ultraThinMaterial) }
                }
            MusicSlider(remote: remote, state: state, volume: true)
        }
        .padding(.horizontal, 20).frame(width: width, height: 260)
        .background {
            if style == .sonoma || style == .solarium || opaque {
                RoundedRectangle(cornerRadius: style == .solarium ? 44 : 24)
                    .fill(opaque ? AnyShapeStyle(Color(white: 0.13)) : AnyShapeStyle(Material.regularMaterial))
            }
        }
    }

    private func content(_ proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let wide = size.width >= 560 && size.width > size.height
        let panel = selection ?? .artwork
        let layout = PlayerLayout(size: size, panel: panel)
        let open = panel != .artwork
        let thumb = open && !wide
        let square = motion == nil ? nil : state.squareCover
        let film = wide || square == motion ? nil : motion
        let autoHide = panel == .lyrics && !wide && playing && active && hasLyrics && !voiceOver && !timing
        let hidden = reading && autoHide
        let extra = hidden ? layout.deck.height : 0
        let details = CGRect(x: layout.details.minX, y: layout.details.minY,
                             width: layout.details.width, height: layout.details.height + extra)
        return ZStack(alignment: .topLeading) {
            backdrop(dark: open, wide: wide, fullBleed: !open && film != nil && readyFilm == film && remote.preview == nil)
                .padding(EdgeInsets(top: -proxy.safeAreaInsets.top, leading: -proxy.safeAreaInsets.leading,
                                    bottom: -proxy.safeAreaInsets.bottom, trailing: -proxy.safeAreaInsets.trailing))
            Color.clear.contentShape(Rectangle()).gesture(dismissDrag)
            sleeve(in: layout, canvas: proxy, thumbnail: thumb, film: film, square: film == nil ? square : nil)
                .zIndex(1)
            if contrast == .increased && !wide && !open && film != nil {
                Color.black.opacity(0.27).allowsHitTesting(false).zIndex(1)
            }
            if open {
                panelBody(panel, wide: wide)
                    .slot(details)
                    .transition(panelTransition)
            }
            title(compact: thumb || layout.compact)
                .padding(.trailing, -6)
                .slot(layout.heading)
                .zIndex(2)
            controls(panel, layout: layout)
                .slot(layout.deck)
                .opacity(hidden || !expanded ? 0 : 1)
                .offset(y: reduce ? 0 : hidden ? 64 : expanded ? 0 : 46)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
                .zIndex(2)
            grabber.frame(width: size.width, height: wide ? 34 : 24)
                .zIndex(3)
            if remote.offline {
                Button("Reconnect to Cider") { remote.reload() }
                    .buttonStyle(.glass).frame(maxWidth: .infinity).padding(.top, 38).zIndex(4)
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(.white)
        .simultaneousGesture(SpatialTapGesture().onEnded { _ in wakeControls() })
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .updating($interacting) { _, value, _ in value = true }
            .onEnded { _ in wakeControls() })
        .onChange(of: panel) { _, _ in wakeControls() }
        .task(id: autoHide && !interacting ? activity : nil) {
            guard autoHide && !interacting else { reading = false; return }
            do { try await Task.sleep(for: .seconds(2.65)) } catch { return }
            guard !Task.isCancelled, remote.writing == nil else { return }
            withAnimation(reduce ? nil : .smooth(duration: 0.31)) { reading = true }
        }
        .animation(spring, value: panel)
    }

    private var panelTransition: AnyTransition {
        if reduce { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 38)).animation(.spring(duration: 0.29, bounce: 0.16).delay(0.065)),
            removal: .opacity.combined(with: .offset(y: 42)).animation(.easeOut(duration: 0.13))
        )
    }

    private func backdrop(dark: Bool, wide: Bool, fullBleed: Bool) -> some View {
        ZStack {
            ArtworkMesh(cover: remote.cover, meter: remote.meter, playing: playing,
                        visible: active, shade: 0.08)
            if !opaque, let wash = remote.cover?.wash {
                GeometryReader { bounds in
                    Image(uiImage: wash).resizable().scaledToFill()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .clipped().saturation(wide ? 1.38 : 1.24).opacity(wide ? 0.63 : 0.46)
                        .id(remote.cover?.id)
                        .transition(.opacity)
                }
            }
            if wide {
                LinearGradient(colors: [.clear, .black.opacity(dark ? 0.16 : 0.06),
                                        .black.opacity(dark ? 0.50 : 0.34)],
                               startPoint: .leading, endPoint: .trailing)
            }
            LinearGradient(colors: [.black.opacity(dark ? 0.34 : 0.10),
                                    .black.opacity(dark ? 0.39 : 0.29)],
                           startPoint: .top, endPoint: .bottom)
            if fullBleed, !opaque, let edge = remote.cover?.edge {
                // Retain a little of the live mesh beneath the colour carried
                // down from the film. Avoid a second wash of the central subject.
                edge.opacity(0.88)
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.53),
                    .init(color: .black.opacity(0.08), location: 0.60),
                    .init(color: .black.opacity(0.30), location: 0.73),
                    .init(color: .black.opacity(0.38), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .animation(fade, value: fullBleed)
        .animation(reduce ? nil : .easeInOut(duration: 0.74), value: remote.cover?.id)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var grabber: some View {
        Button(action: dismiss) {
            Capsule().fill(.white.opacity(0.36)).frame(width: 60, height: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Minimise Now Playing")
        .simultaneousGesture(dismissDrag)
    }

    private func sleeve(in layout: PlayerLayout, canvas: GeometryProxy, thumbnail: Bool, film: URL?, square: URL?) -> some View {
        let motionForLandscape = square ?? motion
        let preview = remote.preview
        let image = preview?.cover.flatMap { remote.thumbnails[$0] } ?? remote.artwork
        let radius: CGFloat = thumbnail ? 10 : 9
        let visualPlayback = remote.pendingPlayback ?? playing
        let lifted = !thumbnail && visualPlayback
        return ZStack(alignment: .topLeading) {
            ZStack {
                Sleeve(image: image, radius: radius)
                if !layout.wide, let square {
                    MotionCover(url: square, playing: playing && active && preview == nil,
                                onDisplay: { _ in }, square: true)
                        .id(square)
                        .opacity(preview == nil ? 1 : 0)
                        .transition(.opacity)
                }
            }
            .clipShape(.rect(cornerRadius: radius))
            .shadow(color: .black.opacity(lifted ? 0.32 : 0.20),
                    radius: thumbnail ? 5 : lifted ? 22 : 11, y: thumbnail ? 2 : lifted ? 13 : 6)
            .scaleEffect(thumbnail || lifted || reduce || film != nil ? 1 : 0.73)
            .animation(reduce ? nil : .spring(duration: 0.36, bounce: 0.20), value: visualPlayback)
            .opacity(readyFilm == (layout.wide ? motionForLandscape : film) && readyFilm != nil &&
                     !thumbnail && preview == nil && expanded ? 0 : 1)
            .contentShape(Rectangle())
            .simultaneousGesture(dismissDrag)
            .onTapGesture { if thumbnail { selection = .artwork } }
            .accessibilityHidden(!thumbnail)
            .accessibilityLabel("Show artwork")
            .accessibilityAddTraits(.isButton)
            .slot(expanded || reduce ? layout.art : CGRect(
                x: max(16, origin.minX - canvas.frame(in: .global).minX + 12),
                y: 6 - canvas.safeAreaInsets.top, width: 40, height: 40))
            if layout.wide, let movie = motionForLandscape {
                let edges = canvas.safeAreaInsets
                let rect = layout.landscapeFilm(height: canvas.size.height, top: edges.top,
                                                bottom: edges.bottom, leading: edges.leading)
                LandscapeFilm(url: movie, square: movie == square,
                              playing: playing && active && preview == nil, ready: $readyFilm)
                    .id(movie)
                    .slot(rect)
                    .opacity(preview == nil && expanded ? 1 : 0)
                    .transition(.opacity)
            } else if let film {
                PortraitFilm(url: film, playing: playing && active && !thumbnail && preview == nil,
                             titleTop: PlayerLayout(size: canvas.size, panel: .artwork).heading.minY + canvas.safeAreaInsets.top,
                             ready: $readyFilm)
                    .frame(width: canvas.size.width, height: canvas.size.height + canvas.safeAreaInsets.top)
                    .offset(y: -canvas.safeAreaInsets.top)
                    .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
                    .id(film)
                    .scaleEffect(thumbnail && !reduce ? layout.art.width / max(1, canvas.size.width) : 1,
                                 anchor: .topLeading)
                    .offset(x: thumbnail && !reduce ? layout.art.minX : 0,
                            y: thumbnail && !reduce ? layout.art.minY + canvas.safeAreaInsets.top : 0)
                    .opacity(thumbnail || preview != nil || !expanded ? 0 : 1)
                    .animation(reduce ? nil : .easeOut(duration: thumbnail ? 0.11 : 0.25), value: thumbnail)
                    .transition(.opacity)
            }
        }
        .onChange(of: layout.wide) { _, _ in readyFilm = nil }
        .onChange(of: layout.wide ? motionForLandscape : film) { _, _ in readyFilm = nil }
        .animation(fade, value: readyFilm)
        .animation(fade, value: film)
        .animation(fade, value: square)
        .animation(fade, value: preview?.index)
    }

    private func title(compact: Bool) -> some View {
        HStack(spacing: 1) {
            VStack(alignment: .leading, spacing: 2) {
                PlayerLabel(value: remote.preview?.title ?? (state.title.isEmpty ? "Nothing playing" : state.title),
                            animate: active && expanded && !compact && !reduce && !voiceOver)
                    .font(.system(size: min(24, nameSize) * (compact ? 0.85 : 1), weight: .semibold))
                PlayerLabel(value: remote.preview?.artist ?? (state.artist.isEmpty ? state.album : state.artist),
                            animate: active && expanded && !compact && !reduce && !voiceOver)
                    .font(.system(size: min(24, nameSize) * (compact ? 0.85 : 1) - 1))
                    .foregroundStyle(.white.opacity(!compact && readyFilm != nil ? 0.92 : 0.68))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shadow(color: .black.opacity(readyFilm == nil ? 0 : 0.20), radius: 4, y: 1)
            .contentTransition(.opacity)
            .animation(fade, value: remote.preview?.title ?? state.title)
            Button { remote.send("favourite", from: state) } label: {
                Group {
                    if remote.writing == "favourite" { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: state.favourite == true ? "star.fill" : "star")
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.bounce, options: .nonRepeating, value: state.favourite == true && !reduce)
                    }
                }.frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(state.favourite == true ? "Remove from Favourites" : "Add to Favourites")
            .disabled(busy || state.tickets["favourite"] == nil || remote.writing != nil)
            Menu {
                if !state.album.isEmpty { Text(verbatim: state.album) }
                Button("Cider on PC", systemImage: "desktopcomputer", action: connection)
                if state.assets?.lyrics?.timed == true {
                    Button("Lyric timing", systemImage: "clock") { timing = true }
                }
                Button("Speed  \(state.rate ?? 1, specifier: "%g")×", systemImage: "speedometer") {
                    remote.send("rate", from: state)
                }.disabled(busy || state.tickets["rate"] == nil || remote.writing != nil)
            } label: {
                Image(systemName: "ellipsis").font(.body.bold())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Playback options")
        }
        .font(.title3.weight(.medium)).buttonStyle(.plain)
    }

    @ViewBuilder private func panelBody(_ panel: PlayerPanel, wide: Bool) -> some View {
        if panel == .queue {
            VStack(spacing: 0) {
                PlaybackModes(remote: remote, state: state, sound: sound)
                QueueView(remote: remote, state: state, visible: active, embedded: true)
            }
            .disabled(busy)
            .transition(.opacity)
        } else {
            LyricsView(remote: remote, lyrics: state.assets?.lyrics, visible: active, immersive: wide, embedded: true)
                .id(state.context)
                .padding(.horizontal, wide ? -12 : -28)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black, location: 0.08),
                                           .init(color: .black, location: 0.89),
                                           .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .disabled(busy)
                .overlay(alignment: .bottomTrailing) {
                    if wide && state.assets?.lyrics?.timed == true {
                        Button { timing = true } label: {
                            Image(systemName: "clock").frame(width: 28, height: 28)
                        }
                        .buttonStyle(.glass).buttonBorderShape(.circle)
                        .accessibilityLabel("Lyric timing").padding(.bottom, 12)
                    }
                }
                .transition(.opacity)
        }
    }

    private func controls(_ panel: PlayerPanel, layout: PlayerLayout) -> some View {
        let height = layout.deck.height
        let wide = layout.wide
        return VStack(spacing: 0) {
            if !wide || panel == .artwork {
                VStack(spacing: 0) {
                    MusicSlider(remote: remote, state: state, volume: false) { audioDetails = true }
                    Spacer(minLength: 0)
                    Transport(remote: remote, state: state, primaryOnly: true)
                        .padding(.horizontal, wide ? layout.deck.width / 8 : 28).disabled(busy)
                    Spacer(minLength: 0)
                    MusicSlider(remote: remote, state: state, volume: true)
                }
                .padding(.bottom, wide ? max(0, (height - 188) * 0.64) : max(0, (height - 220) * 0.10))
                .transition(.opacity.combined(with: .offset(y: reduce ? 0 : 18)))
            }
            HStack(spacing: 0) {
                toggle(.lyrics, symbol: "quote.bubble", label: "Lyrics", current: panel)
                    .frame(maxWidth: wide ? 44 : .infinity)
                if wide { Spacer(minLength: 0) }
                Button(action: sound) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 22, weight: .medium))
                        .frame(maxWidth: wide ? 44 : .infinity, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Sound settings")
                if wide { Spacer(minLength: 0) }
                toggle(.queue, symbol: "list.bullet", label: "Playing Next", current: panel)
                    .frame(maxWidth: wide ? 44 : .infinity)
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.74))
            .padding(.horizontal, wide ? 0 : 16)
            .padding(.bottom, wide ? 0 : max(0, (height - 220) * 0.24))
            .sensoryFeedback(.selection, trigger: selection)
        }
        .frame(height: height, alignment: .bottom)
    }

    private func toggle(_ target: PlayerPanel, symbol: String, label: String, current: PlayerPanel) -> some View {
        let selected = current == target
        return Button {
            if target == .lyrics && !selected && !hasLyrics { remote.retryLyrics() }
            selection = current.toggling(target)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(selected ? Color.black.opacity(0.76) : .white.opacity(0.74))
                .frame(width: 38, height: 38)
                .background(.white.opacity(selected ? 0.63 : 0), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if target == .queue && !selected {
                        if state.repeat == "one" || state.repeat == "all" || state.shuffle == true {
                            Image(systemName: state.repeat == "one" ? "repeat.1" : state.repeat == "all" ? "repeat" : "shuffle")
                                .font(.system(size: 10, weight: .bold)).frame(width: 19, height: 19)
                                .background(.thinMaterial, in: Circle()).offset(x: 10, y: -7)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(target == .lyrics && !hasLyrics && !selected ? "Check Cider for lyrics" : "")
    }
}


// Keep the original type size on long tracks. Only overflow labels
// move, and the repeated copy stays out of the accessibility tree.
struct PlayerLabel: View {
    let value: String
    let animate: Bool
    @State private var length: CGFloat = 0
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let label = Text(verbatim: value)
        label.lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                GeometryReader { proxy in
                    let scrolling = length > proxy.size.width + 1 && animate && !reduce && !voiceOver && phase == .active
                    ZStack(alignment: .leading) {
                        label.fixedSize().hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { length = $0 }
                        if scrolling {
                            ScrollingName(text: label, distance: length + 36, rtl: direction == .rightToLeft)
                                .id(value).transition(.opacity)
                        } else {
                            label.lineLimit(1).frame(width: proxy.size.width, alignment: .leading)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                    .mask {
                        if scrolling {
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .black, location: 0.035),
                                                   .init(color: .black, location: 0.94),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                        } else { Color.black }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: value))
    }
}

private struct ScrollingName: View {
    let text: Text
    let distance: CGFloat
    let rtl: Bool
    @State private var moving = false

    var body: some View {
        HStack(spacing: 36) { text; text }.lineLimit(1).fixedSize()
            .offset(x: moving ? (rtl ? distance : -distance) : 0)
            .task(id: distance) {
                moving = false
                do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                withAnimation(.linear(duration: Double(distance) / 32).repeatForever(autoreverses: false)) {
                    moving = true
                }
            }
    }
}

private struct PlayerTravel: GeometryEffect {
    var offset: CGFloat
    var elapsed: Double
    let release: CGFloat
    let destination: CGFloat

    var animatableData: AnimatablePair<CGFloat, Double> {
        get { AnimatablePair(offset, elapsed) }
        set { offset = newValue.first; elapsed = newValue.second }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let y = elapsed > 0
            ? PlayerLanding.position(from: release, to: destination, elapsed: elapsed)
            : offset
        return ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
    }
}

private extension View {
    func slot(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}

// Only the sides dissolve into the surrounding album colour. Keep the
// centre sharp and the video mounted while switching the right-hand pane.
private struct LandscapeFilm: View {
    let url: URL
    let square: Bool
    let playing: Bool
    @Binding var ready: URL?

    var body: some View {
        MotionCover(url: url, playing: playing, onDisplay: { displayed in
            if displayed { ready = url } else if ready == url { ready = nil }
        }, square: square)
        .clipped()
        .overlay {
            Rectangle().fill(.ultraThinMaterial)
                .mask(falloff(outer: .black, inner: .clear, band: 0.105))
        }
        .mask(falloff(outer: .clear, inner: .black, band: 0.095))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func falloff(outer: Color, inner: Color, band: CGFloat) -> LinearGradient {
        LinearGradient(stops: [.init(color: outer, location: 0),
                               .init(color: inner, location: band),
                               .init(color: inner, location: 1 - band),
                               .init(color: outer, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }
}

// The tall cut stays mounted and paused underneath Lyrics, Queue and Sound.
// Restrict the live material to the lower edge where the player fades in.
private struct PortraitFilm: View {
    let url: URL
    let playing: Bool
    let titleTop: CGFloat
    @Binding var ready: URL?

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = max(1, min(proxy.size.height, max(w * 4 / 3, titleTop + 54)))
            let end = min(h, titleTop + 54)
            let band = min(205, end * 0.34)
            let start = end - band
            MotionCover(url: url, playing: playing) { displayed in
                if displayed { ready = url } else if ready == url { ready = nil }
            }
            .frame(width: w, height: h)
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.11), location: 0),
                                       .init(color: .clear, location: 0.16),
                                       .init(color: .clear, location: 0.8),
                                       .init(color: .black.opacity(0.14), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: start / h),
                    .init(color: .black.opacity(0.91), location: (start + band * 0.25) / h),
                    .init(color: .black.opacity(0.54), location: (start + band * 0.5) / h),
                    .init(color: .black.opacity(0.13), location: (start + band * 0.78) / h),
                    .init(color: .clear, location: end / h)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct PlaybackModes: View {
    let remote: Remote
    let state: Snapshot
    let sound: () -> Void
    @State private var confirm: String?
    @State private var original: Snapshot?

    var body: some View {
        HStack(spacing: 12) {
            mode("shuffle", "shuffle", "Shuffle", state.shuffle == true)
            mode("repeat", state.repeat == "one" ? "repeat.1" : "repeat", "Repeat", state.repeat == "one" || state.repeat == "all")
            mode("autoplay", "infinity", "Autoplay", state.autoplay == true)
            mode("sound", "circle.grid.2x1.fill", "Crossfade and Automix", false)
        }
        .buttonStyle(.plain)
        .confirmationDialog(confirm == "shuffle" ? "Change shuffle on the PC?" : "Change Autoplay on the PC?",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            if let original, let action = confirm {
                Button(action == "shuffle" ? "Change shuffle" : "Change Autoplay") {
                    remote.send(action, from: original)
                }
            }
        }
    }

    private func mode(_ action: String, _ symbol: String, _ label: String, _ selected: Bool) -> some View {
        Button {
            switch action {
            case "sound": sound()
            case "repeat": remote.send(action, from: state)
            default:
                original = state
                confirm = action
            }
        } label: {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .foregroundStyle(selected ? Color.black.opacity(0.80) : Color.white)
                .frame(maxWidth: .infinity, minHeight: 37)
                .background(.white.opacity(selected ? 0.82 : 0.16), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(action != "sound" && (state.tickets[action] == nil || remote.writing != nil))
    }
}

// The two halves stay legible at caption size. Use the stream flag for
// active playback and spell out availability when the PC is playing stereo.
private struct AtmosMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width = rect.width * 0.46
        for side in [CGFloat(1), -1] {
            let x = side > 0 ? rect.minX : rect.maxX
            let edge = x + width * side
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            let shoulder = x + width * side * 0.28
            path.addLine(to: CGPoint(x: shoulder, y: rect.maxY))
            path.addCurve(to: CGPoint(x: edge, y: rect.midY),
                          control1: CGPoint(x: x + width * side * 0.7, y: rect.maxY),
                          control2: CGPoint(x: edge, y: rect.midY + rect.height * 0.28))
            path.addCurve(to: CGPoint(x: shoulder, y: rect.minY),
                          control1: CGPoint(x: edge, y: rect.midY - rect.height * 0.28),
                          control2: CGPoint(x: x + width * side * 0.7, y: rect.minY))
            path.closeSubpath()
        }
        return path
    }
}

private struct AudioQualitySheet: View {
    let remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var output: [String: String]?

    private var current: Snapshot? {
        guard !remote.offline, !remote.changingTrack, remote.preview == nil,
              let song = remote.state, song.state != .stopped else { return nil }
        return song
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let song = current {
                    details(song)
                } else {
                    Label(remote.offline ? "Waiting for Cider" : "Waiting for playback", systemImage: "waveform")
                        .foregroundStyle(.secondary).padding(.top, 60)
                }
            }
            .navigationTitle("Audio Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .task(id: [current?.context, current?.audioFlavor]) {
            output = nil
            guard current != nil, let link = remote.pairedLink else { return }
            let sound = try? await link.sound()
            guard !Task.isCancelled, remote.pairedLink === link else { return }
            output = sound?.values ?? [:]
        }
    }

    private func details(_ song: Snapshot) -> some View {
        let stream = StreamDetails(flavor: song.audioFlavor, route: output?["atmosRoute"])
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if let cover = remote.artwork {
                    Image(uiImage: cover).resizable().scaledToFill()
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: song.title).font(.headline)
                    Text(verbatim: song.artist).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            VStack(spacing: 10) {
                LabeledContent("Stream", value: stream.quality)
                Divider()
                LabeledContent("Playback", value: stream.mode)
                if let output, let device = StreamDetails.output(output) {
                    Divider()
                    LabeledContent("PC output", value: device)
                }
            }
            .font(.subheadline.weight(.medium)).monospacedDigit()
            .padding(16)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            if let label = song.atmosLabel {
                HStack(spacing: 6) {
                    AtmosMark().frame(width: 17, height: 12).accessibilityHidden(true)
                    Text(label).font(.footnote.weight(.semibold))
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
    }
}

private struct MusicSlider: View {
    let remote: Remote
    let state: Snapshot
    let volume: Bool
    var showDetails: (() -> Void)? = nil
    @GestureState private var translation: CGFloat?
    @State private var original: Snapshot?
    @State private var scrub: PlayerScrub?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.layoutDirection) private var direction

    private var quality: String? {
        guard !volume, !remote.offline, !remote.changingTrack, remote.preview == nil else { return nil }
        return state.qualityLabel
    }

    private var action: String { volume ? "volume" : "seek" }
    private var upper: Double { volume ? 100 : max(1, ceil(state.duration ?? 1) - 1) }
    private var current: Double { min(upper, max(0, volume ? (state.volume ?? 0) * 100 : (remote.position ?? 0))) }
    private var sign: Double { direction == .rightToLeft ? -1 : 1 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: volume || state.state != .playing || remote.offline)) { _ in
            HStack(spacing: 12) {
                if volume { Image(systemName: "speaker.fill") }
                GeometryReader { bounds in
                    let width = max(1, bounds.size.width)
                    let sample = value(width: width)
                    let dragging = translation != nil
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Rectangle().fill(.white.opacity(dragging ? 1 : 0.66))
                            .frame(width: width * CGFloat(sample / upper))
                    }
                    .frame(height: dragging ? 14 : 7)
                    .clipShape(Capsule())
                    .animation(reduce ? nil : .snappy(duration: 0.2), value: dragging)
                    .frame(width: width, height: volume ? 44 : 21)
                    if !volume {
                        HStack {
                            Text(clock(sample))
                            Spacer()
                            Text("−" + clock(state.duration.map { max(0, $0 - sample) }))
                        }
                        .frame(width: width, height: 18)
                        .overlay {
                            if remote.changingTrack { TransitionWave() }
                        }
                        .offset(y: 23)
                    }
                }
                .frame(height: 44).contentShape(Rectangle())
                .overlay {
                    GeometryReader { bounds in
                        Color.clear.contentShape(Rectangle())
                            .gesture(drag(width: max(1, bounds.size.width)))
                    }
                }
                if volume { Image(systemName: "speaker.wave.3.fill") }
            }
            .foregroundStyle(.white.opacity(0.70))
            .font(.caption.weight(.medium)).monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(volume ? "Cider volume" : "Seek")
            .accessibilityValue(volume ? "\(Int(current)) percent" : clock(current))
            .accessibilityAdjustableAction { step in
                let delta: Double = volume ? 1 : 5
                switch step {
                case .increment: send(current + delta, from: state)
                case .decrement: send(current - delta, from: state)
                @unknown default: break
                }
            }
        }
        .frame(height: 44)
        .disabled(state.tickets[action] == nil || remote.writing != nil || remote.offline || remote.changingTrack)
        // Separate from the seek gesture and its disabled/VoiceOver state.
        .overlay {
            if let quality, let showDetails {
                GeometryReader { bounds in
                    Button(action: showDetails) {
                        HStack(spacing: 3) {
                            if state.atmosLabel != nil {
                                AtmosMark().frame(width: 16, height: 11)
                            } else {
                                Image(systemName: "waveform").font(.system(size: 12, weight: .semibold))
                            }
                            Text(verbatim: quality)
                                .font(.system(size: state.dolbyAtmos == true ? 14 : 12, weight: .semibold))
                                .lineLimit(1).minimumScaleFactor(0.70)
                        }
                        .foregroundStyle(.white.opacity(state.dolbyAtmos == true ? 0.92 : 0.73))
                        .offset(y: -8)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: bounds.size.width * 0.54, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(quality)
                    .accessibilityHint("Shows audio quality and playback mode")
                    .position(x: bounds.size.width / 2, y: 40)
                }
            }
        }
        .onChange(of: translation == nil) { _, ended in
            if ended { original = nil; scrub = nil }
        }
    }

    private func value(width: CGFloat) -> Double {
        guard let scrub, let translation else { return current }
        return scrub.value(translation: Double(translation) * sign, width: Double(width))
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($translation) { drag, shift, _ in shift = drag.translation.width }
            .onChanged { _ in
                if original == nil {
                    original = state
                    scrub = PlayerScrub(start: current, upper: upper)
                }
            }
            .onEnded { drag in
                defer { original = nil; scrub = nil }
                guard let original, let scrub else { return }
                send(scrub.value(translation: Double(drag.translation.width) * sign, width: Double(width)), from: original)
            }
    }

    private func send(_ value: Double, from snapshot: Snapshot) {
        remote.send(action, .number(Int(min(upper, max(0, value)).rounded())), from: snapshot)
    }
}

enum PadStyle: String, CaseIterable, Hashable {
    case solarium = "Solarium", sonoma = "Sonoma", spectrum = "Spectrum Deck"
    case minimal = "Minimal", one = "One", classic = "One Classic"
}

struct PadStylePicker: View {
    @Binding var selection: PadStyle
    var label = "Immersive style"
    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(PadStyle.allCases, id: \.self) { style in
                Text(style.rawValue).tag(style)
            }
        }
    }
}

// Plot actual peak history, not synthetic frequency bands.
private struct PadLevels: View {
    let meter: MusicEnvelope
    let running: Bool
    let wave: Bool
    @State private var samples = Array(repeating: 0.0, count: 96)
    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(samples.count)
            var path = Path()
            for (i, sample) in samples.enumerated() {
                let x = CGFloat(i) * step
                let height = size.height * (0.015 + 0.44 * CGFloat(sample))
                if wave {
                    let point = CGPoint(x: x, y: size.height * 0.68 + sin(CGFloat(i) * 0.13) * (36 + height * 0.35))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                } else {
                    path.addRoundedRect(in: CGRect(x: x, y: size.height - height, width: step * 0.64, height: height),
                                        cornerSize: CGSize(width: 4, height: 4))
                }
            }
            if wave { context.stroke(path, with: .color(.white.opacity(0.24)), lineWidth: 3) }
            else { context.fill(path, with: .color(.white.opacity(0.30))) }
        }
        .task(id: running) {
            guard running else { return }
            while !Task.isCancelled {
                samples.removeFirst()
                samples.append(meter.strength(at: ProcessInfo.processInfo.systemUptime))
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
