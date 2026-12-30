import SwiftUI

private enum LibraryRoute: Hashable {
    case category(LibraryCategory)
    case collection(LibraryItem, Namespace.ID)
    case chart(LibraryCategory, Int)
}

private let genres: [(id: Int, name: String)] = [
    (0, "All Genres"), (14, "Pop"), (18, "Hip-Hop"), (20, "Alternative"),
    (17, "Dance"), (21, "Rock"), (15, "R&B"), (7, "Electronic"), (6, "Country"), (11, "Jazz")
]

struct LibraryScreen: View {
    let remote: Remote
    let visible: Bool
    let page: Pane
    private var searchMode: Bool { page == .search }
    let connection: () -> Void
    let sound: () -> Void
    @State private var path: [LibraryRoute] = []
    @State private var term = ""
    @State private var scope = LibraryCategory.all
    @State private var source = MusicSource.catalogue
    @State private var genre = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var browsing: Bool { term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if page == .new {
                    results(.songs, source: .new)
                } else if page == .home {
                    results(.songs, source: .home)
                } else if searchMode {
                    search
                        .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: source == .library ? "Search your library" : "Songs, artists, albums and playlists")
                        .searchScopes($source) {
                            Text("Apple Music").tag(MusicSource.catalogue)
                            Text("Your Library").tag(MusicSource.library)
                        }
                } else {
                    results(.recent)
                }
            }
            .frame(maxWidth: .infinity)
            .navigationTitle(page == .home ? "Home" : page == .new ? "New" : searchMode ? "Search" : "Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(remote.offline ? "Reconnecting" : "Cider",
                           systemImage: remote.offline ? "wifi.slash" : "desktopcomputer", action: connection)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sound settings", systemImage: "slider.horizontal.3", action: sound)
                        .disabled(remote.pairedLink == nil)
                }
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .category(let category):
                    results(category, route: route).navigationTitle(category.title)
                case .chart(let kind, let genre):
                    results(kind, route: route, source: .catalogue, genre: genre)
                        .navigationTitle("Top \(kind.title)")
                case .collection(let item, let source):
                    detail(item, route: route, source: source)
                }
            }
        }
        .tint(.white)
        .onChange(of: browsing) { _, empty in
            if empty { scope = .all }
        }
        .sensoryFeedback(.selection, trigger: scope)
        .sensoryFeedback(.selection, trigger: genre)
        .sensoryFeedback(.success, trigger: remote.lastStarted) { _, value in visible && value != nil }
    }

    @ViewBuilder private var search: some View {
        if browsing && source == .catalogue {
            VStack(spacing: 4) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(genres, id: \.id) { item in
                            Button {
                                withAnimation(reduce ? nil : .snappy(duration: 0.25)) { genre = item.id }
                            } label: {
                                Text(item.name).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 15).frame(height: 37)
                                    .foregroundStyle(genre == item.id ? Color.black : .white)
                                    .background(genre == item.id ? Color.white : Color.white.opacity(0.11), in: Capsule())
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 20)
                }.scrollIndicators(.hidden).padding(.top, 14)
                results(.songs, source: .featured, genre: genre)
            }
        } else {
            VStack(spacing: 0) {
                SearchFilters(selection: $scope, includeAll: !browsing)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                results(scope, search: term, source: source)
            }
        }
    }

    @ViewBuilder private func detail(_ item: LibraryItem, route: LibraryRoute, source: Namespace.ID) -> some View {
        let view = LibraryDetail(remote: remote, item: item, visible: visible && path.last == route)
            .navigationBarTitleDisplayMode(.inline)
            .containerBackground(Color(white: 0.075), for: .navigation)
            .toolbarBackground(.hidden, for: .navigationBar)
        if reduce {
            view
        } else {
            view.navigationTransition(.zoom(sourceID: item.id, in: source))
        }
    }

    private func results(_ category: LibraryCategory, route: LibraryRoute? = nil,
                         search: String = "", source: MusicSource = .library, genre: Int = 0) -> some View {
        let query = LibraryQuery(category, collection: nil, search: search, source: source, genre: genre)
        return LibraryResults(remote: remote, query: query, collection: nil,
                              visible: visible && path.last == route)
            .id(query)
            .containerBackground(.clear, for: .navigation)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct CollectionVisible: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

private struct SearchFilters: View {
    @Binding var selection: LibraryCategory
    let includeAll: Bool
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var current: LibraryCategory { !includeAll && selection == .all ? .songs : selection }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(LibraryCategory.filters.filter { includeAll || $0 != .all }, id: \.self) { kind in
                        let active = current == kind
                        Button { selection = kind } label: {
                            Text(kind.title).font(.subheadline.weight(.semibold))
                                .fixedSize().padding(.horizontal, 12).frame(minHeight: 35)
                                .foregroundStyle(active ? Color.black : .white)
                                .background {
                                    if active {
                                        Capsule().fill(.white).matchedGeometryEffect(id: "scope", in: highlight)
                                    } else {
                                        Capsule().fill(.white.opacity(0.10))
                                    }
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(kind)
                    }
                }
                .padding(.horizontal, 18)
                .animation(reduce ? nil : .snappy(duration: 0.23), value: current)
            }
            .scrollIndicators(.hidden)
            .onChange(of: current) { _, next in
                withAnimation(reduce ? nil : .smooth(duration: 0.24)) { proxy.scrollTo(next, anchor: .center) }
            }
        }
    }
}

private struct LibraryDetail: View {
    let remote: Remote
    let item: LibraryItem
    let visible: Bool
    @State private var songs = true
    @State private var artwork: CoverArt?
    @State private var collapsed = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let artist = item.kind == .artists
        let query = LibraryQuery(item.kind, collection: item, search: "", source: item.catalogue == true ? .catalogue : .library,
                                 top: artist && songs)
        VStack(spacing: 6) {
            if artist {
                Picker("Artist", selection: $songs) {
                    Text("Top Songs").tag(true)
                    Text("Albums").tag(false)
                }.pickerStyle(.segmented).padding(.horizontal, 20)
            }
            LibraryResults(remote: remote, query: query, collection: item, visible: visible,
                           onArtwork: { artwork = $0 }, onTitleVisibility: { collapsed = !$0 })
                .id(query)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Own the entire destination from frame one, even before a cover
            // arrives. A PC track change must never recolour an open album.
            ZStack {
                Color(white: 0.065)
                if !opaque {
                    (item.artColor ?? artwork?.edge ?? .clear).opacity(0.68)
                    if let wash = artwork?.wash {
                        Image(uiImage: wash).resizable().saturation(1.18)
                            .transition(.opacity).opacity(0.78)
                    }
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.15), location: 0),
                        .init(color: .black.opacity(0.32), location: 0.29),
                        .init(color: .black.opacity(0.66), location: 0.57),
                        .init(color: Color(white: 0.04).opacity(0.97), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .animation(reduce ? nil : .easeOut(duration: 0.34), value: artwork?.id)
            .ignoresSafeArea().allowsHitTesting(false)
        }
        .navigationTitle(collapsed ? item.title : "")
        .preference(key: CollectionVisible.self, value: visible)
    }
}

private struct LibraryResults: View {
    let remote: Remote
    let query: LibraryQuery
    let collection: LibraryItem?
    let visible: Bool
    var onArtwork: ((CoverArt) -> Void)? = nil
    var onTitleVisibility: ((Bool) -> Void)? = nil
    // A chart and its preview can show the same album. Zoom from the page that was tapped.
    @Namespace private var zoom
    @AppStorage("playlistSort") private var sort = PlaylistSort.used.rawValue
    @State private var rows: [LibraryItem] = []
    @State private var total: Int?
    @State private var next: Int? = 0
    @State private var failure: (message: String, offset: Int)?
    @State private var retrying = false
    @State private var visibleIDs: [String] = []
    @State private var pictures: [String: UIImage] = [:]
    @State private var revision = UUID()
    @State private var refreshing = false
    @State private var footerVisible = false
    @State private var atTop = true
    @State private var paginated = false
    @State private var showingPreview = false
    @State private var seenChange: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var libraryRoot: Bool { query.kind == .recent }
    private var discovery: Bool { query.source == .new }
    private var home: Bool { query.source == .home }
    @State private var lastHomeLoad: TimeInterval?
    private var featured: Bool { query.source == .featured }
    private var playlists: Bool { collection == nil && query.kind == .playlists && query.source == .library && query.term.isEmpty }
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    private var roomForColumns: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSize == .regular && !typeSize.isAccessibilitySize
    }
    private var grid: Bool {
        (collection?.kind == .artists && !query.top) || (collection == nil && [.albums, .recent].contains(query.kind))
    }
    private var columns: [GridItem] {
        if grid {
            return [GridItem(.adaptive(minimum: 136, maximum: 230), spacing: 16, alignment: .topLeading)]
        }
        if roomForColumns {
            return [GridItem(.adaptive(minimum: 380), spacing: 30, alignment: .leading)]
        }
        return [GridItem(.flexible())]
    }

    private func canSend(_ action: String) -> Bool {
        !showingPreview && remote.pairedLink != nil && !remote.changingTrack &&
            remote.writing == nil && remote.state?.tickets[action] != nil
    }
    private var order: PlaylistSort { PlaylistSort(rawValue: sort) ?? .used }
    private var displayed: [LibraryItem] {
        playlists ? remote.playlistUsage.sorted(rows, by: order) : rows
    }
    private var syncsLibrary: Bool {
        home || (query.source == .library && query.term.isEmpty)
    }
    private var syncKey: Int? {
        guard syncsLibrary, visible, remote.pairedLink != nil, !paginated || atTop else { return nil }
        return remote.libraryRevision
    }
    private var automaticOffset: Int? {
        guard visible, !refreshing, !retrying, remote.pairedLink != nil, failure == nil, let next else { return nil }
        if next == 0 && syncsLibrary { return nil }
        if next == 0 || footerVisible { return next }
        if !playlists && rows.suffix(grid ? 6 : 7).contains(where: { visibleIDs.contains($0.displayID) }) { return next }
        return nil
    }
    private var covers: [String] {
        guard visible, showingPreview || remote.pairedLink != nil else { return [] }
        let visibleSet = Set(visibleIDs)
        var ids = rows.compactMap { visibleSet.contains($0.displayID) ? $0.id : nil }
        if let cover = collection?.cover { ids.insert(cover, at: 0) }
        return ids
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if libraryRoot { shortcuts }
                if let collection { collectionHeader(collection) }
                if collection == nil && query.kind == .songs && query.source == .library && query.term.isEmpty {
                    playButtons(nil)
                }
                if playlists { sorting }
                if libraryRoot { Text("Recently Added").font(.title2.bold()).padding(.top, 8) }
                if discovery {
                    discoveryShelves
                } else if home {
                    homeShelves
                } else if featured {
                    shelves
                } else {
                    LazyVGrid(columns: columns, spacing: grid ? 19 : 0) {
                        ForEach(displayed, id: \.displayID) { row in
                            entry(row).id(row.displayID)
                        }
                    }
                    .scrollTargetLayout()
                }
                footer.frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top < 48
        } action: { _, value in atTop = value }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.03) { ids in
            guard !featured && !home && !discovery else { return }
            if Set(visibleIDs) != Set(ids) { visibleIDs = ids }
        }
        .task(id: visible) { await restorePreview() }
        .task(id: syncKey) {
            guard let key = syncKey else { return }
            await synchronize(key)
        }
        .task(id: visible && !remote.offline) {
            guard discovery, visible, !remote.offline, let lastHomeLoad, !refreshing, !retrying,
                  ProcessInfo.processInfo.systemUptime - lastHomeLoad > 60 else { return }
            await load(0, version: revision, refresh: true)
        }
        .task(id: automaticOffset) {
            if let automaticOffset { await load(automaticOffset, version: revision) }
        }
        .task(id: retrying) {
            guard retrying else { return }
            defer { retrying = false }
            guard let failure, !remote.offline else { return }
            await load(failure.offset, version: revision, refresh: true)
        }
        .refreshable {
            guard remote.pairedLink != nil, !retrying, !refreshing else { return }
            refreshing = true
            revision = UUID()
            failure = nil
            await load(0, version: revision, refresh: true)
            refreshing = false
        }
        .task(id: covers) { await loadImages(covers) }
        .task(id: collection.flatMap { pictures[$0.id] }.map { ObjectIdentifier($0) }) {
            guard let collection, let image = pictures[collection.id], let onArtwork else { return }
            let art = await Task.detached(priority: .userInitiated) { CoverArt.collection(image) }.value
            if !Task.isCancelled, let art { onArtwork(art) }
        }
    }

    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(roomForColumns ? .adaptive(minimum: 270) : .flexible(), spacing: 28)], spacing: 0) {
            ForEach([LibraryCategory.playlists, .artists, .albums, .songs], id: \.self) { category in
                NavigationLink(value: LibraryRoute.category(category)) {
                    HStack(spacing: 14) {
                        Image(systemName: category.symbol).font(.title3.weight(.medium))
                            .foregroundStyle(.pink).frame(width: 26)
                        Text(category.title).font(.title3)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                    }.frame(minHeight: 51).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .overlay(alignment: .bottom) { Divider().padding(.leading, 40) }
            }
        }
    }

    private var sorting: some View {
        HStack {
            if let total {
                Text("\(total.formatted()) playlists").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Picker("Sort playlists", selection: $sort) {
                    ForEach(PlaylistSort.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option.rawValue)
                    }
                }
            } label: {
                Label(order.rawValue, systemImage: "arrow.up.arrow.down").font(.subheadline.weight(.medium))
                    .frame(minHeight: 34)
            }.buttonStyle(.glass)
        }
    }

    @ViewBuilder private var homeShelves: some View {
        ForEach(HomeShelf.allCases, id: \.self) { section in
            let items = rows.filter { $0.section == section.rawValue }
            if let heading = items.first?.heading {
                VStack(alignment: .leading, spacing: 10) {
                    if section == .picks0 {
                        Label("Recommended for You", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(verbatim: heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if section == .tracks {
                        trackShelf(items)
                    } else {
                        carousel(items, kind: .albums, wide: section == .made)
                    }
                }
                .padding(.bottom, 11)
            }
        }
    }

    private func trackShelf(_ items: [LibraryItem]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(stride(from: 0, to: items.count, by: 3)), id: \.self) { start in
                    VStack(spacing: 0) {
                        ForEach(items.dropFirst(start).prefix(3), id: \.displayID) { row in
                            entry(row).onScrollVisibilityChange(threshold: 0.04) { track(row, visible: $0) }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in min(398, width * 0.92) }
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
    }

    @ViewBuilder private var discoveryShelves: some View {
        ForEach(DiscoveryShelf.allCases, id: \.self) { shelf in
            let items = rows.filter { $0.section == shelf.rawValue }
            if let first = items.first {
                VStack(alignment: .leading, spacing: 10) {
                    switch shelf {
                    case .daily:
                        NavigationLink(value: LibraryRoute.collection(first, zoom)) {
                            HStack(spacing: 18) {
                                artwork(first, large: true)
                                    .frame(maxWidth: 168)
                                    .matchedTransitionSource(id: first.id, in: zoom)
                                    .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("UPDATED DAILY").font(.caption2.bold()).tracking(0.8).foregroundStyle(.secondary)
                                    Text(verbatim: first.title).font(.title2.bold())
                                    Text(verbatim: first.artist).font(.subheadline).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(14)
                            .background {
                                LinearGradient(colors: [(first.artColor ?? .pink).opacity(0.64), .white.opacity(0.07)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                            .clipShape(.rect(cornerRadius: 22))
                        }.buttonStyle(.plain).contextMenu { actions(first) }
                            .onScrollVisibilityChange(threshold: 0.04) { track(first, visible: $0) }
                    case .singles, .chart:
                        if shelf == .chart { shelfTitle(.songs) }
                        else { Text("New Music").font(.title2.bold()).accessibilityAddTraits(.isHeader) }
                        trackShelf(items)
                    case .releases:
                        Text("Latest Albums in the Charts").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        carousel(items, kind: .albums, wide: false)
                    case .playlists:
                        shelfTitle(.playlists)
                        carousel(items, kind: .playlists, wide: true)
                    }
                }.padding(.bottom, 10)
            }
        }
    }

    // One chart request feeds all three shelves. Only visible artwork is fetched.
    @ViewBuilder private var shelves: some View {
        let mixes = rows.filter { $0.kind == .playlists }
        let albums = rows.filter { $0.kind == .albums }
        let songs = rows.filter { $0.kind == .songs }
        if !mixes.isEmpty { carousel(mixes, kind: .playlists, wide: true) }
        if !songs.isEmpty {
            shelfTitle(.songs)
            ForEach(Array(songs.prefix(5).enumerated()), id: \.element.id) { index, row in
                HStack(spacing: 10) {
                    Text("\(index + 1)").font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(.secondary).frame(width: 16)
                    entry(row)
                }
                .onScrollVisibilityChange(threshold: 0.04) { track(row, visible: $0) }
            }
        }
        if !albums.isEmpty { carousel(albums, kind: .albums, wide: false) }
    }

    private func track(_ row: LibraryItem, visible: Bool) {
        guard row.cover != nil else { return }
        if visible {
            if !visibleIDs.contains(row.displayID) { visibleIDs.append(row.displayID) }
        } else { visibleIDs.removeAll { $0 == row.displayID } }
    }

    @ViewBuilder private func shelfTitle(_ kind: LibraryCategory) -> some View {
        let label = HStack(spacing: 6) {
            Text("Top \(kind.title)").font(.title2.bold())
            Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
        }.frame(minHeight: 40).contentShape(Rectangle())
        NavigationLink(value: LibraryRoute.chart(kind, query.genre)) { label }.buttonStyle(.plain)
    }

    @ViewBuilder private func carousel(_ items: [LibraryItem], kind: LibraryCategory, wide: Bool) -> some View {
        if !home && !discovery { shelfTitle(kind) }
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items, id: \.displayID) { row in
                    NavigationLink(value: LibraryRoute.collection(row, zoom)) {
                        VStack(alignment: kind == .artists ? .center : .leading, spacing: 7) {
                            artwork(row, large: true)
                                .matchedTransitionSource(id: row.id, in: zoom)
                            Text(verbatim: row.title).font(wide ? .headline : .subheadline.bold()).lineLimit(1)
                            if home || discovery {
                                Text(verbatim: row.resultCredit.isEmpty ? row.kind.itemLabel : row.resultCredit)
                                    .foregroundStyle(.secondary).font(.subheadline).lineLimit(1)
                            } else {
                                resultType(row)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .containerRelativeFrame(.horizontal) { width, _ in
                        if home { return min(wide ? 244 : 184, width * (wide ? 0.56 : 0.42)) }
                        return kind == .artists ? min(124, width * 0.29) : min(wide ? 296 : 192, width * (wide ? 0.73 : 0.44))
                    }
                    .contextMenu { actions(row) }
                    .disabled(row.isPreview || remote.pairedLink == nil)
                    .onScrollVisibilityChange(threshold: 0.04) { track(row, visible: $0) }
                    .scrollTransition(.interactive, axis: .horizontal) { [reduce] content, phase in
                        content.scaleEffect(phase.isIdentity || reduce ? 1 : 0.955)
                            .opacity(phase.isIdentity || reduce ? 1 : 0.8)
                    }
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func collectionHeader(_ item: LibraryItem) -> some View {
        VStack(spacing: 12) {
            if item.cover != nil {
                artwork(item, large: true)
                    .containerRelativeFrame(.horizontal) { width, _ in
                        item.kind == .artists ? min(170, width * 0.42) : min(306, width * 0.68)
                    }
                    .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
            }
            Text(verbatim: item.title)
                .font(.title2.bold()).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .onScrollVisibilityChange(threshold: 0.05) { onTitleVisibility?($0) }
            if !item.artist.isEmpty {
                Text(item.artist).font(.title3.weight(.medium)).multilineTextAlignment(.center)
            }
            if item.kind != .artists {
                let n = total ?? item.count ?? (next == nil && !rows.isEmpty ? rows.count : nil)
                Text(n.map { $0 == 1 ? "1 song" : "\($0.formatted()) songs" } ?? (item.kind == .albums ? "Album" : "Playlist"))
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            playButtons(item)
            if item.kind != .artists {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) {
                        queueButton(item, next: true)
                        queueButton(item, next: false)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 0) {
                        queueButton(item, next: true)
                        queueButton(item, next: false)
                    }
                }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 8)
    }

    private func playButtons(_ row: LibraryItem?) -> some View {
        HStack(spacing: 12) {
            selectionButton(row, shuffle: false)
            selectionButton(row, shuffle: true)
        }.buttonStyle(.glassProminent)
            .frame(maxWidth: 580)
            .frame(maxWidth: .infinity)
            .tint(collection == nil ? Color.pink : Color.white.opacity(0.19))
            .foregroundStyle(.white)
            .controlSize(.large)
    }

    private func selectionButton(_ row: LibraryItem?, shuffle: Bool) -> some View {
        let action = shuffle ? "shuffleSelection" : "startSelection"
        let key = row?.id ?? "songs"
        return Button {
            start(row, shuffle: shuffle)
        } label: {
            HStack {
                if remote.selecting == key && remote.writing == action {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: shuffle ? "shuffle" : "play.fill")
                        .symbolEffect(.bounce, options: .nonRepeating, value: remote.lastStarted == key && !reduce)
                }
                Text(shuffle ? "Shuffle" : "Play")
            }.font(.headline).frame(maxWidth: .infinity)
        }
        .disabled(!canSend(action) || rows.isEmpty)
        .accessibilityHint("Starts a new Cider queue")
    }

    private func start(_ row: LibraryItem?, shuffle: Bool = false) {
        guard row?.isPreview != true, !showingPreview, let state = remote.state else { return }
        remote.send(shuffle ? "shuffleSelection" : "startSelection", .library(row?.id ?? "songs"), from: state,
                    playlist: row?.playlistKey ?? collection?.playlistKey)
    }

    private func queueButton(_ row: LibraryItem, next: Bool) -> some View {
        let prefix = row.kind == .songs ? "library" : (row.kind == .playlists && row.catalogue != true ? "playlist" : "collection")
        let action = prefix + (next ? "Next" : "Last")
        return Button {
            if !row.isPreview, let state = remote.state {
                remote.send(action, .library(row.id), from: state, playlist: row.playlistKey ?? collection?.playlistKey)
            }
        } label: {
            Label(next ? "Play Next" : "Add to End", systemImage: next ? "text.line.first.and.arrowtriangle.forward" : "text.append")
                .frame(minHeight: 44)
        }.disabled(!canSend(action))
    }

    @ViewBuilder private func actions(_ row: LibraryItem) -> some View {
        Button("Play", systemImage: "play.fill") { start(row) }
            .disabled(!canSend("startSelection"))
        if row.kind != .songs {
            Button("Shuffle", systemImage: "shuffle") { start(row, shuffle: true) }
                .disabled(!canSend("shuffleSelection"))
        }
        if row.kind != .artists {
            Divider()
            queueButton(row, next: true)
            queueButton(row, next: false)
        }
    }

    @ViewBuilder private var footer: some View {
        if remote.offline {
            Label("Waiting for Cider", systemImage: "wifi.slash").foregroundStyle(.secondary).padding()
        } else if let failure {
            VStack(spacing: 12) {
                Text(failure.message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if retrying {
                    ProgressView().accessibilityLabel("Retrying")
                } else {
                    Button("Try Again") { retrying = true }.buttonStyle(.glass)
                }
            }.padding()
        } else if (home || discovery) && next == 0 && rows.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ForEach([CGFloat(196), CGFloat(142)], id: \.self) { width in
                    Capsule().frame(width: 144, height: 18)
                    HStack(spacing: 14) {
                        ForEach(0..<5, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 14).frame(width: width, height: width)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).clipped()
                }
            }
            .foregroundStyle(.white.opacity(0.10))
            .accessibilityElement(children: .ignore).accessibilityLabel(discovery ? "Loading New" : "Loading Home")
        } else if home && rows.isEmpty {
            ContentUnavailableView("No recommendations yet", systemImage: "music.note",
                                   description: Text("Pull to refresh or explore Search."))
        } else if next == 0, rows.isEmpty, grid {
            LazyVGrid(columns: columns, spacing: 19) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 13).aspectRatio(1, contentMode: .fit)
                        Capsule().frame(maxWidth: 112).frame(height: 11)
                        Capsule().frame(maxWidth: 72).frame(height: 9)
                    }
                }
            }
            .foregroundStyle(.white.opacity(0.09))
            .accessibilityElement(children: .ignore).accessibilityLabel("Loading artwork")
        } else if next == 0, rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8).frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 7) {
                            Capsule().frame(width: 128, height: 11)
                            Capsule().frame(width: 86, height: 9)
                        }
                        Spacer()
                    }.padding(.vertical, 6)
                }
            }.foregroundStyle(.white.opacity(0.09)).accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading music")
        } else if next != nil {
            ProgressView().padding()
                .onScrollVisibilityChange(threshold: 0.01) { footerVisible = $0 }
        } else if rows.isEmpty {
            ContentUnavailableView(query.term.isEmpty ? "Nothing here yet" : "No results",
                                   systemImage: query.term.isEmpty ? query.kind.symbol : "magnifyingglass")
        } else if !playlists, let total {
            Text("\(total.formatted()) \(total == 1 ? "item" : "items")")
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    private func loadImages(_ ids: [String]) async {
        guard !ids.isEmpty, let link = remote.previewLink else { return }
        let wanted = Set(ids)
        // Long pages retain only a small working set of decoded images.
        if pictures.count > max(24, wanted.count * 2) { pictures = pictures.filter { wanted.contains($0.key) } }
        var visibleRows = rows.filter { $0.cover != nil && wanted.contains($0.id) }
        if playlists { visibleRows = remote.playlistUsage.sorted(visibleRows, by: order) }
        if let collection, collection.cover != nil { visibleRows.insert(collection, at: 0) }
        var cached = [String:UIImage]()
        var pending = visibleRows.filter { row in
            guard pictures[row.id] == nil else { return false }
            guard let image = link.libraryImages.object(forKey: row.coverCacheKey as NSString) else { return true }
            cached[row.id] = image
            return false
        }
        if !cached.isEmpty { pictures.merge(cached) { _, new in new } }
        guard !pending.isEmpty else { return }
        // Coalesce visibility callbacks from the same layout pass.
        await Task.yield()
        guard !Task.isCancelled else { return }
        let local = await link.cachedLibraryCovers(pending)
        guard !Task.isCancelled, remote.previewLink === link else { return }
        if !local.isEmpty {
            pictures.merge(local) { _, new in new }
            pending.removeAll { local[$0.id] != nil }
        }
        guard !showingPreview, !pending.contains(where: \.isPreview) else { return }
        for start in stride(from: 0, to: pending.count, by: 12) {
            let batch = Array(pending.dropFirst(start).prefix(12))
            for attempt in 0..<2 {
                guard !Task.isCancelled, remote.pairedLink === link else { return }
                do {
                    try await link.libraryCovers(batch) { decoded in
                        guard remote.pairedLink === link else { return }
                        withAnimation(reduce ? nil : .easeOut(duration: 0.16)) {
                            pictures.merge(decoded) { _, new in new }
                        }
                    }
                    break
                } catch LinkError.denied {
                    return
                } catch {
                    if attempt == 0 { try? await Task.sleep(for: .milliseconds(180)) }
                }
            }
        }
    }

    private func restorePreview() async {
        guard visible, query.snapshotKey != nil, next == 0, rows.isEmpty,
              let link = remote.previewLink, let saved = await link.preview(query),
              !Task.isCancelled, remote.previewLink === link, next == 0, rows.isEmpty else { return }
        rows = saved.items ?? []
        total = saved.total
        next = nil
        showingPreview = true
    }

    private func synchronize(_ change: Int) async {
        // A local Music edit can precede the cloud response. Collapse bursts
        // and check again after propagation. Only the visible view polls.
        var followUp = change != 0 && seenChange != change
        if followUp {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        while !Task.isCancelled && syncKey == change {
            if !refreshing && !retrying && (!paginated || atTop) {
                await load(0, version: revision, refresh: true, automatic: true)
                if Task.isCancelled { return }
                seenChange = change
            }
            if home && !followUp && failure == nil { return }
            do { try await Task.sleep(for: .seconds(followUp ? 5 : 30)) } catch { return }
            followUp = false
        }
    }

    private func load(_ offset: Int, version: UUID, refresh: Bool = false, automatic: Bool = false) async {
        guard let link = remote.pairedLink else { return }
        do {
            if offset == 0 && !query.term.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
            let request = LibraryQuery(query.kind, collection: collection, search: query.term, offset: offset,
                                       source: query.source, genre: query.genre, top: query.top)
            let page = try await link.library(request, refresh: refresh)
            guard !Task.isCancelled, version == revision, remote.pairedLink === link else { return }
            guard page.accepts(request), let items = page.items else {
                failure = ("This collection expired. Go back and pull down to refresh.", offset)
                return
            }
            guard refresh || offset == next else { return }
            if automatic && paginated && !atTop { return }
            failure = nil
            let rendered = query.snapshotKey != nil && offset == 0 ? page.displayItems() : items
            if offset == 0 {
                showingPreview = false
                paginated = false
                let displays = Set(rendered.map(\.displayID))
                visibleIDs.removeAll { !displays.contains($0) }
                let currentIDs = Set(rendered.map(\.id))
                pictures = pictures.filter { $0.key == collection?.id || currentIDs.contains($0.key) }
            }
            if home || discovery {
                lastHomeLoad = ProcessInfo.processInfo.systemUptime
            }
            if query.kind == .all {
                rows = LibraryItem.mixed(items, matching: query.term)
            } else if offset == 0 {
                rows = rendered
            } else {
                paginated = true
                rows.append(contentsOf: rendered)
            }
            if playlists && query.term.isEmpty { remote.playlistUsage.observe(rows) }
            total = page.total
            next = page.next
        } catch {
            guard !Task.isCancelled, version == revision else { return }
            failure = ("Couldn’t load music. Check Cider and its Library permission on the PC.", offset)
        }
    }

    @ViewBuilder private func entry(_ row: LibraryItem) -> some View {
        if !row.available {
            label(row, accessory: "icloud.slash").foregroundStyle(.secondary)
                .accessibilityHint("Unavailable for queueing")
        } else if row.kind == .songs {
            HStack(spacing: 8) {
                Button { start(row) } label: {
                    label(row, accessory: "")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Play now in a new Cider queue")
                .disabled(!canSend("startSelection"))
                if remote.selecting == row.id {
                    ProgressView().controlSize(.small).frame(width: 44)
                } else {
                    Menu { actions(row) } label: {
                        Image(systemName: "ellipsis").font(.body.bold()).frame(width: 44, height: 44)
                    }.accessibilityLabel("More options for \(row.title)")
                }
            }
            .contextMenu { actions(row) }
            .disabled(row.isPreview || remote.pairedLink == nil)
        } else {
            NavigationLink(value: LibraryRoute.collection(row, zoom)) {
                label(row, accessory: "chevron.right")
            }.buttonStyle(.plain)
                .matchedTransitionSource(id: row.id, in: zoom)
                .contextMenu { actions(row) }
                .disabled(row.isPreview || remote.pairedLink == nil)
        }
    }

    private func artwork(_ row: LibraryItem, large: Bool) -> some View {
        (row.artColor ?? Color.white.opacity(0.09))
            .aspectRatio(1, contentMode: .fit)
            .frame(width: large ? nil : 54, height: large ? nil : 54)
            .overlay {
                if let image = pictures[row.id] ?? remote.previewLink?.libraryImages.object(forKey: row.coverCacheKey as NSString) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: row.kind.symbol).font(large ? .largeTitle : .title3)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: row.kind == .artists ? 120 : large ? 13 : 8))
            .accessibilityHidden(true)
    }

    private func resultType(_ row: LibraryItem) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: row.kind.symbol).font(.caption2.bold()).accessibilityHidden(true)
                Text(row.kind.itemLabel).font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(0.88))
            .layoutPriority(1)
            if !row.resultCredit.isEmpty {
                Text("· " + row.resultCredit).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func label(_ row: LibraryItem, accessory: String) -> some View {
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
                          : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            artwork(row, large: grid)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(row.title).font(grid ? .subheadline.weight(.semibold) : .body.weight(.medium))
                        if row.explicit == true {
                            Image(systemName: "e.square.fill").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if collection == nil && !home && !discovery && !libraryRoot && (!query.term.isEmpty || query.source != .library) {
                        resultType(row)
                    } else if !row.subtitle.isEmpty {
                        Text(row.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }.lineLimit(1)
                Spacer(minLength: 2)
                if accessory.isEmpty, let duration = row.duration {
                    Text(clock(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if !accessory.isEmpty && (!grid || !row.available || row.kind == .songs) {
                    Image(systemName: accessory).font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary).frame(minWidth: 22)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, grid ? 3 : 6)
        .overlay(alignment: .bottom) {
            if !grid { Divider().padding(.leading, 66) }
        }
        .privacySensitive()
    }
}

private extension LibraryItem {
    var artColor: Color? {
        guard let tint, tint.count == 6, let rgb = Int(tint, radix: 16) else { return nil }
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
