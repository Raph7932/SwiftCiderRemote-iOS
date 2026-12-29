import Foundation

enum LibraryCategory: String, CaseIterable, Codable {
    case recent = "recently-added"
    case all, playlists, artists, albums, songs

    static let filters: [Self] = [.all, .songs, .artists, .albums, .playlists]

    var title: String { self == .recent ? "Recently Added" : rawValue.capitalized }

    var itemLabel: String {
        switch self {
        case .songs: "Song"
        case .artists: "Artist"
        case .albums: "Album"
        case .playlists: "Playlist"
        case .recent, .all: title
        }
    }

    var symbol: String {
        switch self {
        case .recent: "clock"
        case .all: "square.grid.2x2"
        case .playlists: "music.note.list"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .songs: "music.note"
        }
    }
}

struct LibraryItem: Codable, Identifiable, Hashable {
    var id: String
    let kind: LibraryCategory
    let title, artist, album: String
    let count: Int?
    var cover: String?
    let available: Bool
    var imageKey: String?
    var coverCacheKey: String { imageKey ?? id }
    var playlistKey: String?
    var recentIndex: Int?
    var added: Double?
    var modified: Double?
    var catalogue: Bool?
    var explicit: Bool?
    var duration: Double?
    var tint: String?
    var section: String?
    var heading: String?

    // Keep cells mounted when a live read replaces preview IDs or renews
    // action handles. Repeated recordings in a list still have unique slots.
    var slot: Int?
    var displayID: String {
        guard let slot else { return id }
        return "\(slot)|\(section ?? "")|\(kind.rawValue)|\(title)|\(artist)"
    }
    var isPreview: Bool { id.hasPrefix("preview-") }

    // The service ranks each type separately. Promote exact titles, then
    // interleave by position within each type, preferring title prefixes on ties.
    static func mixed(_ items: [Self], matching term: String) -> [Self] {
        let locale = Locale.current
        func key(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        }
        let needle = key(term)
        guard !needle.isEmpty else { return items }
        var positions: [LibraryCategory: Int] = [:]
        var ranked: [(item: Self, rank: (Int, Int, Int, Int))] = []
        for (index, item) in items.enumerated() {
            let title = key(item.title)
            let position = positions[item.kind, default: 0]
            positions[item.kind] = position + 1
            ranked.append((item, (title == needle ? 0 : 1, position, title.hasPrefix(needle) ? 0 : 1, index)))
        }
        return ranked.sorted { $0.rank < $1.rank }.map { $0.item }
    }

    // The type is laid out independently so the artist can truncate first.
    var resultCredit: String {
        if kind == .artists { return "" }
        if !artist.isEmpty { return artist }
        if kind == .songs { return album }
        if let count { return count == 1 ? "1 song" : "\(count) songs" }
        return ""
    }

    var subtitle: String {
        if kind == .songs { return [artist, album].filter { !$0.isEmpty }.joined(separator: " · ") }
        if !artist.isEmpty { return artist }
        if let count { return count == 1 ? "1 song" : "\(count) songs" }
        return kind == .playlists ? "Playlist" : ""
    }
}

enum MusicSource: String, Codable { case library, catalogue, featured, home, new }

enum DiscoveryShelf: String, CaseIterable {
    case daily, singles, releases, playlists, chart

    var kind: LibraryCategory {
        switch self {
        case .daily, .playlists: .playlists
        case .singles, .chart: .songs
        case .releases: .albums
        }
    }
}

enum HomeShelf: String, CaseIterable {
    case made, recent, tracks, picks0, picks1, picks2

    func supports(_ kind: LibraryCategory) -> Bool {
        switch self {
        case .tracks: kind == .songs
        case .made: kind == .playlists
        default: kind == .playlists || kind == .albums
        }
    }
}

struct LibraryQuery: Encodable, Hashable {
    var source: MusicSource = .library
    var genre = 0
    var top = false
    let kind: LibraryCategory
    let parent: String?
    let term: String
    let offset: Int
    let fullList = true
    var refresh = false

    init(_ category: LibraryCategory, collection: LibraryItem?, search: String, offset: Int = 0,
         source: MusicSource = .library, genre: Int = 0, top: Bool = false) {
        self.source = source
        self.genre = genre
        self.top = top
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        term = collection == nil ? String(trimmed.prefix(60)) : ""
        if let collection { kind = collection.kind }
        else if category == .all && term.isEmpty { kind = .songs }
        else if category == .recent && !term.isEmpty { kind = .songs }
        else { kind = category }
        parent = collection?.id
        self.offset = offset
    }
}

extension LibraryQuery {
    var snapshotKey: String? {
        guard parent == nil, term.isEmpty, offset == 0, !top, genre == 0 else { return nil }
        if source == .home && kind == .songs { return "home" }
        guard source == .library, kind != .all else { return nil }
        return kind.rawValue
    }
}

struct LibraryPage: Codable {
    let items: [LibraryItem]?
    let error: String?
    let total, next: Int?

    func accepts(_ query: LibraryQuery, preview: Bool = false) -> Bool {
        if query.source == .new {
            guard query.kind == .songs, query.offset == 0, query.parent == nil, query.term.isEmpty,
                  !query.top, query.genre == 0, next == nil, let items else { return false }
            for row in items {
                guard let shelf = DiscoveryShelf(rawValue: row.section ?? ""), shelf.kind == row.kind,
                      row.catalogue == true, row.available else { return false }
            }
        }
        if query.source == .home {
            guard query.kind == .songs, query.offset == 0, query.parent == nil, query.term.isEmpty,
                  !query.top, query.genre == 0, next == nil, let items else { return false }
            for row in items {
                guard let name = row.heading, !name.isEmpty, name.count <= 100,
                      let section = HomeShelf(rawValue: row.section ?? ""), section.supports(row.kind),
                      row.catalogue == true, row.available else { return false }
            }
        }
        if query.kind == .all {
            guard !query.term.isEmpty, query.offset == 0, next == nil,
                  items?.allSatisfy({ $0.kind != .all && $0.kind != .recent }) == true else { return false }
        }
        let limit = query.kind == .playlists && query.parent == nil && query.term.isEmpty ? 100 : 40
        guard let items, items.count <= limit, error == nil else { return false }
        if let next, !(next > query.offset && next <= query.offset + limit) { return false }
        return Set(items.map(\.id)).count == items.count && items.enumerated().allSatisfy { index, row in
            (preview ? (row.id == "preview-\(index)" && row.slot == index) :
                (row.id.utf8.count == 48 && row.id.allSatisfy(\.isHexDigit))) &&
                (row.cover == nil || row.cover == row.id) &&
                (row.imageKey.map { row.cover != nil && $0.utf8.count == 48 && $0.allSatisfy(\.isHexDigit) } ?? true)
        }
    }

    func displayItems(offset: Int = 0, preview: Bool = false) -> [LibraryItem] {
        (items ?? []).enumerated().map { index, item in
            var row = item
            row.slot = offset + index
            if preview {
                row.id = "preview-\(index)"
                row.cover = item.cover == nil ? nil : row.id
            }
            return row
        }
    }
}

// Six fixed slots per saved pairing. No searches, action handles, playback
// state, collection contents or pagination cursors ever enter these files.
actor LibraryPageCache {
    static let shared = LibraryPageCache(root: URL.cachesDirectory.appendingPathComponent("LibraryPages-v1"))
    private let root: URL
    private let limit = 512 * 1024
    private let files = FileManager.default
    private var retired = Set<UUID>()

    init(root: URL) { self.root = root }

    private func folder(_ scope: UUID) -> URL {
        root.appendingPathComponent(scope.uuidString, isDirectory: true)
    }

    func clear(_ scope: UUID) {
        retired.insert(scope)
        try? files.removeItem(at: folder(scope))
    }

    func store(_ page: LibraryPage, for query: LibraryQuery, scope: UUID) {
        guard let key = query.snapshotKey, !retired.contains(scope), page.accepts(query) else { return }
        let dir = folder(scope)
        let url = dir.appendingPathComponent(key)
        let snapshot = LibraryPage(items: page.displayItems(preview: true), error: nil, total: page.total, next: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            let data = try encoder.encode(snapshot)
            guard data.count <= limit else { try? files.removeItem(at: url); return }
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            if let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
               info.fileSize == data.count, let date = info.contentModificationDate,
               Date().timeIntervalSince(date) < 86400, (try? Data(contentsOf: url)) == data { return }
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            options.insert(.completeFileProtection)
            #endif
            try data.write(to: url, options: options)
        } catch { /* Storage pressure must not interrupt a live response. */ }
    }

    func read(_ query: LibraryQuery, scope: UUID, now: Date = Date()) -> LibraryPage? {
        guard let key = query.snapshotKey, !retired.contains(scope) else { return nil }
        let url = folder(scope).appendingPathComponent(key)
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let date = info.contentModificationDate, let size = info.fileSize else { return nil }
        guard (1...limit).contains(size), now.timeIntervalSince(date) < 7 * 86400,
              let bytes = try? Data(contentsOf: url),
              let page = try? JSONDecoder().decode(LibraryPage.self, from: bytes),
              page.next == nil, page.accepts(query, preview: true) else {
            try? files.removeItem(at: url)
            return nil
        }
        return page
    }
}

// Keep visible order and ask once for a repeated image. Only the original
// short-lived row handle goes to the helper, never the image cache key.
struct LibraryCoverBatch {
    let ids: [String]
    let rowsByID: [String: [LibraryItem]]

    init(_ visible: [LibraryItem]) {
        var ids = [String]()
        var first = [String: String]()
        var groups = [String: [LibraryItem]]()
        for row in visible {
            guard !row.isPreview, let id = row.cover, id == row.id else { continue }
            if first[row.coverCacheKey] == nil {
                first[row.coverCacheKey] = id
                ids.append(id)
            }
            groups[first[row.coverCacheKey] ?? id, default: []].append(row)
        }
        self.ids = ids
        rowsByID = groups
    }
}

enum PlaylistSort: String, CaseIterable {
    case used = "Last Used"
    case name = "Name"
    case added = "Recently Added"
    case modified = "Recently Updated"
}

// The account feed only gives relative order. Promote new plays ahead of
// locally queued playlists without treating every feed refresh as a play.
struct PlaylistUsage {
    private let defaults: UserDefaults
    private var order: [String]
    private var lastFeed: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        order = defaults.stringArray(forKey: "playlistOrder") ?? []
        lastFeed = defaults.stringArray(forKey: "playlistFeed") ?? []
    }

    mutating func used(_ key: String) {
        order.removeAll { $0 == key }
        order.insert(key, at: 0)
        order = Array(order.prefix(500))
        defaults.set(order, forKey: "playlistOrder")
    }

    mutating func observe(_ rows: [LibraryItem]) {
        let feed = rows.filter { $0.recentIndex != nil }
            .sorted { ($0.recentIndex ?? 0) < ($1.recentIndex ?? 0) }.compactMap(\.playlistKey)
        guard !feed.isEmpty, feed != lastFeed else { return }
        let previousHead = lastFeed.first(where: { feed.contains($0) })
        let promoted = feed.prefix { $0 != previousHead }
        for key in promoted.reversed() { used(key) }
        lastFeed = feed
        defaults.set(feed, forKey: "playlistFeed")
    }

    func sorted(_ items: [LibraryItem], by sort: PlaylistSort) -> [LibraryItem] {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return items.sorted { left, right in
            switch sort {
            case .used:
                let a = rank[left.playlistKey ?? ""] ?? Int.max
                let b = rank[right.playlistKey ?? ""] ?? Int.max
                if a != b { return a < b }
            case .added, .modified:
                let a = (sort == .added ? left.added : left.modified) ?? 0
                let b = (sort == .added ? right.added : right.modified) ?? 0
                if a != b { return a > b }
            case .name: break
            }
            return left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
    }
}
