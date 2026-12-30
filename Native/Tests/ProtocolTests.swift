import Foundation
import CoreGraphics
import XCTest
@testable import CiderProtocol

final class ProtocolTests: XCTestCase {
    let claim = String(repeating: "a", count: 64)
    let origin = "https://desktop.example.ts.net:51040"

    func testHomeAndLibrarySnapshotsAreDisplayOnlyAndStableAcrossRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = UUID()
        let cache = LibraryPageCache(root: root)
        let handle = String(repeating: "b", count: 48)
        let art = String(repeating: "a", count: 48)
        var queries = [LibraryQuery(.songs, collection: nil, search: "", source: .home)]
        queries += [LibraryCategory.recent, .playlists, .artists, .albums, .songs].map {
            LibraryQuery($0, collection: nil, search: "")
        }
        XCTAssertEqual(Set(queries.compactMap(\.snapshotKey)).count, 6)
        for query in queries {
            let home = query.source == .home
            let row = CiderProtocol.LibraryItem(id: handle, kind: query.kind == .recent ? .albums : query.kind,
                title: "Sample", artist: "Artist", album: "", count: nil, cover: handle, available: true,
                imageKey: art, catalogue: home, section: home ? "tracks" : nil, heading: home ? "Recently Played" : nil)
            let live = LibraryPage(items: [row], error: nil, total: home ? 1 : 8, next: home ? nil : 1)
            await cache.store(live, for: query, scope: scope)
            let reopened = LibraryPageCache(root: root)
            let hit = await reopened.read(query, scope: scope)
            let preview = try XCTUnwrap(hit)
            let rows = try XCTUnwrap(preview.items)
            XCTAssertNil(preview.next)
            XCTAssertEqual(preview.total, live.total)
            XCTAssertFalse(preview.accepts(query))
            XCTAssertTrue(preview.accepts(query, preview: true))
            XCTAssertTrue(LibraryCoverBatch(rows).ids.isEmpty)
            XCTAssertEqual(rows.map(\.displayID), live.displayItems().map(\.displayID))
            XCTAssertNotNil(rows.first?.diskImageID)
            XCTAssertEqual(rows.first?.diskImageID, live.displayItems().first?.diskImageID)
            let file = root.appendingPathComponent(scope.uuidString).appendingPathComponent(try XCTUnwrap(query.snapshotKey))
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(handle))
            let wrongPC = await reopened.read(query, scope: UUID())
            XCTAssertNil(wrongPC)
        }
    }

    func testSnapshotsExcludeSearchDetailsAndContinuationPages() {
        let collection = CiderProtocol.LibraryItem(id: "fake", kind: .playlists, title: "", artist: "",
            album: "", count: nil, cover: nil, available: true)
        XCTAssertNil(LibraryQuery(.songs, collection: collection, search: "").snapshotKey)
        XCTAssertNil(LibraryQuery(.albums, collection: nil, search: "private").snapshotKey)
        XCTAssertNil(LibraryQuery(.songs, collection: nil, search: "", offset: 40).snapshotKey)
        for source in [MusicSource.new, .featured, .catalogue] {
            XCTAssertNil(LibraryQuery(.songs, collection: nil, search: "", source: source).snapshotKey)
        }
    }

    func testPageCacheSurvivesFailureAndHandlesRemovalExpiryCorruptionAndForget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = UUID()
        let cache = LibraryPageCache(root: root)
        let query = LibraryQuery(.albums, collection: nil, search: "")
        let album = CiderProtocol.LibraryItem(id: String(repeating: "c", count: 48), kind: .albums,
            title: "Example", artist: "", album: "", count: 3, cover: nil, available: true)
        let live = LibraryPage(items: [album], error: nil, total: 1, next: nil)
        let error = LibraryPage(items: nil, error: "offline", total: nil, next: nil)
        await cache.store(live, for: query, scope: scope)
        await cache.store(error, for: query, scope: scope)
        let saved = await cache.read(query, scope: scope)
        XCTAssertEqual(saved?.items?.first?.title, "Example")
        await cache.store(LibraryPage(items: [], error: nil, total: 0, next: nil), for: query, scope: scope)
        let empty = await cache.read(query, scope: scope)
        XCTAssertEqual(empty?.items?.count, 0)
        let old = await cache.read(query, scope: scope, now: Date().addingTimeInterval(8 * 86400))
        XCTAssertNil(old)
        await cache.store(live, for: query, scope: scope)
        let file = root.appendingPathComponent(scope.uuidString).appendingPathComponent("albums")
        try Data([1,2,3]).write(to: file)
        let invalid = await cache.read(query, scope: scope)
        XCTAssertNil(invalid)
        await cache.store(live, for: query, scope: scope)
        await cache.clear(scope)
        await cache.store(live, for: query, scope: scope)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testPlaylistThumbnailsSurviveRelaunchAndRespectRevisionsAndPairing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let scope = UUID()
        let first = LibraryCoverCache(root: dir)
        let original = CiderProtocol.LibraryItem(id: "row1", kind: .playlists, title: "Mix", artist: "", album: "",
            count: 2, cover: "row1", available: true, imageKey: "art1", playlistKey: "stable", modified: 123)
        var reopened = CiderProtocol.LibraryItem(id: "row2", kind: .playlists, title: "Mix", artist: "", album: "",
            count: 2, cover: "row2", available: true, imageKey: "art2", playlistKey: "stable", modified: 123)
        let data = Data([1,2,3,4])
        await first.store(data, for: [original], scope: scope)
        let second = LibraryCoverCache(root: dir)
        let hit = await second.images(for: [reopened], scope: scope)
        XCTAssertEqual(hit, ["art2": data])
        let unrelated = await second.images(for: [reopened], scope: UUID())
        XCTAssertTrue(unrelated.isEmpty)
        reopened.modified = 124
        let changed = await second.images(for: [reopened], scope: scope)
        XCTAssertTrue(changed.isEmpty)
        await second.clear(scope)
        let forgotten = await second.images(for: [original], scope: scope)
        XCTAssertTrue(forgotten.isEmpty)
    }

    func testAlbumsAndEveryHomeShelfReuseDiskImagesAcrossLaunches() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let scope = UUID()
        let writer = LibraryCoverCache(root: dir)
        func item(_ kind: LibraryCategory, _ section: HomeShelf?, _ key: String) -> CiderProtocol.LibraryItem {
            let handle = UUID().uuidString
            return .init(id: handle, kind: kind, title: "Same name", artist: "", album: "", count: nil,
                         cover: handle, available: true, imageKey: key, section: section?.rawValue)
        }
        let album = item(.albums, nil, "album")
        let bytes = Data([9, 8, 7])
        await writer.store(bytes, for: [album], scope: scope)
        var rows = [CiderProtocol.LibraryItem]()
        for shelf in HomeShelf.allCases {
            let kind: LibraryCategory = shelf == .tracks ? .songs : (shelf == .made ? .playlists : .albums)
            let key = kind == .albums ? "album" : shelf.rawValue
            if kind != .albums { await writer.store(bytes, for: [item(kind, shelf, key)], scope: scope) }
            rows.append(item(kind, shelf, key))
        }
        let reader = LibraryCoverCache(root: dir)
        let hit = await reader.images(for: rows, scope: scope)
        XCTAssertEqual(hit.count, 3)
        for row in rows { XCTAssertEqual(hit[row.coverCacheKey], bytes) }
        let miss = await reader.images(for: [item(.albums, nil, "replacement"), item(.songs, nil, "tracks")], scope: scope)
        XCTAssertTrue(miss.isEmpty)
        XCTAssertNil(item(.artists, nil, "artist").diskImageID)
    }

    func testLibraryCacheIsBoundedAndExpiresAndIgnoresOrdinarySongRows() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let scope = UUID()
        let cache = LibraryCoverCache(root: dir, limit: 6)
        func row(_ id: String, _ kind: LibraryCategory) -> CiderProtocol.LibraryItem {
            .init(id: id, kind: kind, title: "", artist: "", album: "", count: nil,
                  cover: id, available: true, imageKey: id)
        }
        let a = row("one", .playlists), b = row("two", .playlists)
        XCTAssertNil(row("song", .songs).diskImageID)
        XCTAssertNotNil(row("album", .albums).diskImageID)
        await cache.store(Data(repeating: 1, count: 4), for: [a], scope: scope)
        let aURL = dir.appendingPathComponent(scope.uuidString).appendingPathComponent(try XCTUnwrap(a.diskImageID))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: aURL.path)
        await cache.store(Data(repeating: 2, count: 4), for: [b], scope: scope)
        let retained = await cache.images(for: [a,b], scope: scope)
        XCTAssertEqual(retained, ["two": Data(repeating: 2, count: 4)])
        let expired = await cache.images(for: [b], scope: scope, now: Date().addingTimeInterval(8 * 86400))
        XCTAssertTrue(expired.isEmpty)
    }

    func testCoverBatchUsesVisibleHandlesAndSharesOnlyMatchingImages() {
        let key = String(repeating: "f", count: 48)
        func playlist(_ token: String, _ image: String?) -> CiderProtocol.LibraryItem {
            let id = String(repeating: token, count: 48)
            return .init(id: id, kind: .playlists, title: "Mix", artist: "", album: "", count: 2,
                         cover: id, available: true, imageKey: image)
        }
        let a = playlist("c", key), b = playlist("a", nil), c = playlist("b", key)
        let query = LibraryQuery(.playlists, collection: nil, search: "")
        func accepts(_ rows: [CiderProtocol.LibraryItem]) -> Bool {
            LibraryPage(items: rows, error: nil, total: rows.count, next: nil).accepts(query)
        }
        XCTAssertTrue(accepts([a,b,c]))
        XCTAssertFalse(accepts([playlist("a", "invalid")]))
        let batch = LibraryCoverBatch([a,b,c])
        XCTAssertEqual(batch.ids, [a.id,b.id])
        XCTAssertEqual(batch.rowsByID[a.id], [a,c])
        XCTAssertEqual(b.coverCacheKey, b.id)
        XCTAssertEqual(a.coverCacheKey, c.coverCacheKey)
        XCTAssertNotEqual(a.coverCacheKey, playlist("c", String(repeating: "e", count: 48)).coverCacheKey)
    }

    func testPlaylistSortMatchesPlaysAndConfirmedQueueUse() throws {
        let suite = "test.playlists." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var usage = PlaylistUsage(defaults: defaults)
        func row(_ name: String, _ play: Int?, _ added: Double, _ updated: Double) -> CiderProtocol.LibraryItem {
            CiderProtocol.LibraryItem(id: name, kind: .playlists, title: name, artist: "", album: "", count: 2, cover: nil,
                        available: true, playlistKey: name, recentIndex: play, added: added, modified: updated)
        }
        var list = [row("B", 1, 3, 1), row("A", nil, 2, 2), row("C", 0, 1, 3)]
        usage.observe(list)
        XCTAssertEqual(usage.sorted(list, by: .used).map(\.id), ["C", "B", "A"])
        usage.used("A")
        usage.observe(list)
        usage = PlaylistUsage(defaults: defaults)
        XCTAssertEqual(usage.sorted(list, by: .used).map(\.id), ["A", "C", "B"])
        list[0].recentIndex = 0
        list[2].recentIndex = 1
        usage.observe(list)
        XCTAssertEqual(usage.sorted(list, by: .used).map(\.id), ["B", "A", "C"])
        XCTAssertEqual(usage.sorted(list, by: .added).map(\.id), ["B", "A", "C"])
        XCTAssertEqual(usage.sorted(list, by: .modified).map(\.id), ["C", "A", "B"])
        XCTAssertEqual(usage.sorted(list, by: .name).map(\.id), ["A", "B", "C"])
    }

    func testFavouriteRequiresSameSongAndPreviousState() throws {
        let patch: [String:Any] = ["tickets":["favourite":claim],"favourite":false,"desktopSongID":"123","context":"one"]
        let shown = try load(patch)
        XCTAssertTrue(shown.permits("favourite", from: shown))
        var changed = shown
        changed.favourite = true
        XCTAssertFalse(changed.permits("favourite", from: shown))
        changed = shown
        changed.desktopSongID = "987"
        XCTAssertFalse(changed.permits("favourite", from: shown))
        changed = shown
        changed.favourite = nil
        XCTAssertFalse(changed.permits("favourite", from: shown))
    }

    func testNowPlayingPanelsAreExclusiveAndToggleBackToArtwork() {
        var panel = PlayerPanel.artwork
        panel = panel.toggling(.lyrics)
        XCTAssertEqual(panel, .lyrics)
        panel = panel.toggling(.queue)
        XCTAssertEqual(panel, .queue)
        XCTAssertEqual(panel.toggling(.queue), .artwork)
        XCTAssertEqual(PlayerPanel.lyrics.toggling(.lyrics), .artwork)
    }

    func testPortraitPlayerSpacingOnLargePhone() {
        let size = CGSize(width: 440, height: 860)
        let cover = PlayerLayout(size: size, panel: .artwork)
        let panel = PlayerLayout(size: size, panel: .lyrics)
        XCTAssertEqual(cover.art.width, 376, accuracy: 1)
        XCTAssertEqual(cover.art.midY + 62, 320, accuracy: 6)
        XCTAssertEqual(cover.heading.midY + 62, 569, accuracy: 6)
        XCTAssertEqual(cover.deck.minY + 62 + 10.5, 629, accuracy: 6)
        XCTAssertEqual(panel.art.minY + 62, 81, accuracy: 5)
        XCTAssertEqual(panel.art.width, 72, accuracy: 1)
        XCTAssertEqual(panel.heading.minX, 116, accuracy: 2)
    }

    func testInlineCoverClearsGlassEndCapAndLeavesSpaceForTitle() {
        let layout = MiniBarLayout(compact: true)
        for height: CGFloat in [44, 48, 52] {
            let radius = height / 2
            let dx = radius - layout.leading - layout.corner
            let dy = layout.side / 2 - layout.corner
            XCTAssertGreaterThan(radius - hypot(dx, dy) - layout.corner, 4)
        }
        let title = 260 - layout.leading - layout.side - 8 - layout.spacing * 2 - 88 - layout.trailing
        XCTAssertGreaterThanOrEqual(title, 110)
        XCTAssertEqual(MiniBarLayout(compact: false).side, 40)
    }

    func testMiniBarReboundMatchesRecordedDismissal() {
        let rest: CGFloat = 817
        func y(_ time: Double) -> CGFloat {
            PlayerLanding.position(from: 142, to: rest, elapsed: time)
        }
        XCTAssertEqual(y(0), 142)
        XCTAssertEqual(y(0.23), rest, accuracy: 2)
        XCTAssertEqual(y(0.29), rest + 10.5, accuracy: 1)
        XCTAssertEqual(y(0.42), rest + 3, accuracy: 1)
        XCTAssertEqual(y(PlayerLanding.duration), rest)
        for fps in [60, 120] {
            let frames = (0...fps).map { y(Double($0) / Double(fps)) }
            XCTAssertEqual(frames.filter { $0 > rest + 11 }.count, 0)
            let peak = frames.firstIndex(of: frames.max()!)!
            XCTAssertEqual(Double(peak) / Double(fps), 0.29, accuracy: 0.012)
            XCTAssertEqual(Array(frames[peak...]), frames[peak...].sorted(by: >))
        }
    }

    func testLandscapeKeepsTheFilmAndFooterInPlace() {
        let size = CGSize(width: 832, height: 419)
        let player = PlayerLayout(size: size, panel: .artwork)
        let lyrics = PlayerLayout(size: size, panel: .lyrics)
        let queue = PlayerLayout(size: size, panel: .queue)
        XCTAssertEqual(player.heading.minX + 62, 468, accuracy: 1)
        XCTAssertEqual(player.heading.midY, 107, accuracy: 2)
        XCTAssertEqual(lyrics.heading.midY, 75, accuracy: 2)
        XCTAssertEqual(player.deck.minY + 10.5, 167, accuracy: 2)
        XCTAssertEqual(player.deck.maxY - 22, 380, accuracy: 2)
        let movie = player.landscapeFilm(height: size.height, top: 0, bottom: 21, leading: 62)
        XCTAssertEqual(movie.width, 440)
        XCTAssertEqual(movie.maxX, player.heading.minX)
        for layout in [queue, lyrics] {
            XCTAssertEqual(layout.art, player.art)
            XCTAssertEqual(layout.landscapeFilm(height: size.height, top: 0, bottom: 21, leading: 62), movie)
            XCTAssertEqual(layout.deck.maxY, player.deck.maxY)
            XCTAssertEqual(layout.deck.height, 44)
            XCTAssertEqual(layout.details.minX, player.heading.minX)
            XCTAssertFalse(layout.details.intersects(layout.deck))
        }
    }

    func testPlayerFramesAcrossPanelChanges() {
        for size in [CGSize(width: 320, height: 510), CGSize(width: 393, height: 759),
                     CGSize(width: 744, height: 1050), CGSize(width: 568, height: 300),
                     CGSize(width: 726, height: 372), CGSize(width: 1194, height: 790)] {
            let bounds = CGRect(origin: .zero, size: size)
            let cover = PlayerLayout(size: size, panel: .artwork)
            let queue = PlayerLayout(size: size, panel: .queue)
            let lyrics = PlayerLayout(size: size, panel: .lyrics)
            XCTAssertEqual(queue.art, lyrics.art)
            XCTAssertEqual(queue.deck, lyrics.deck)
            XCTAssertEqual(queue.heading, lyrics.heading)
            if !cover.wide { XCTAssertEqual(cover.deck, queue.deck) }
            for layout in [cover, queue, lyrics] {
                XCTAssertEqual(layout.art.width, layout.art.height)
                for rect in [layout.art, layout.heading, layout.deck, layout.details] {
                    XCTAssertTrue(bounds.contains(rect), "Frame \(rect) outside \(bounds)")
                }
                XCTAssertFalse(layout.art.intersects(layout.heading))
                XCTAssertFalse(layout.art.intersects(layout.deck))
            }
            XCTAssertFalse(queue.details.intersects(queue.heading))
            XCTAssertFalse(queue.details.intersects(queue.deck))
            XCTAssertFalse(queue.details.intersects(queue.art))
        }
    }

    func testScrubUsesStartingPositionAndStaysWithinLimits() {
        let volume = PlayerScrub(start: 42, upper: 100)
        XCTAssertEqual(volume.value(translation: 0, width: 240), 42)
        XCTAssertEqual(volume.value(translation: 24, width: 240), 52)
        XCTAssertEqual(volume.value(translation: -250, width: 240), 0)
        XCTAssertEqual(volume.value(translation: 900, width: 240), 100)
        XCTAssertEqual(volume.value(translation: 50, width: 0), 42)
        XCTAssertEqual(PlayerScrub(start: 31, upper: 210).value(translation: 50, width: 300), 66)
    }

    func testNewAndAtmos() throws {
        let query = LibraryQuery(.songs, collection: nil, search: "", source: .new)
        var row = CiderProtocol.LibraryItem(id: String(repeating: "a", count: 48), kind: .playlists,
            title: "Mix", artist: "", album: "", count: nil, cover: nil, available: true,
            catalogue: true, section: "daily")
        func accepted() -> Bool { LibraryPage(items: [row], error: nil, total: nil, next: nil).accepts(query) }
        XCTAssertTrue(accepted())
        row.section = "chart"
        XCTAssertFalse(accepted())
        row.section = "made"
        XCTAssertFalse(accepted())
        row.section = "daily"
        row.catalogue = false
        XCTAssertFalse(accepted())
        XCTAssertNil(try load().dolbyAtmos)
        XCTAssertEqual(try load(["dolbyAtmos": true]).dolbyAtmos, true)
    }

    func testHomeRowsAreBoundedAndCanOpenAsCatalogueCollections() throws {
        let home = LibraryQuery(.songs, collection: nil, search: "", source: .home)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(home)) as? [String:Any]
        XCTAssertEqual(json?["source"] as? String, "home")
        XCTAssertFalse(home == LibraryQuery(.songs, collection: nil, search: ""))
        let mix = CiderProtocol.LibraryItem(id: String(repeating: "3", count: 48), kind: .playlists,
            title: "Mix", artist: "", album: "", count: nil, cover: nil, available: true,
            catalogue: true, section: "made", heading: "Made for You")
        let page = LibraryPage(items: [mix], error: nil, total: nil, next: nil)
        XCTAssertTrue(page.accepts(home))
        XCTAssertEqual(LibraryQuery(mix.kind, collection: mix, search: "", source: .catalogue).parent, mix.id)
        XCTAssertFalse(page.accepts(LibraryQuery(.songs, collection: nil, search: "x", source: .home)))
        XCTAssertFalse(LibraryPage(items: [mix], error: nil, total: nil, next: 1).accepts(home))
        XCTAssertFalse(HomeShelf.tracks.supports(.albums))
        XCTAssertTrue(HomeShelf.tracks.supports(.songs))
        XCTAssertFalse(HomeShelf.made.supports(.artists))
        var wrong = mix
        wrong.section = "tracks"
        XCTAssertFalse(LibraryPage(items: [wrong], error: nil, total: nil, next: nil).accepts(home))
        wrong.section = "made"
        wrong.catalogue = false
        XCTAssertFalse(LibraryPage(items: [wrong], error: nil, total: nil, next: nil).accepts(home))
    }

    func testAllInterleavesSourcesOfMatchesWithoutDroppingOrDuplicatingRows() {
        func row(_ id: String, _ kind: LibraryCategory, _ title: String) -> CiderProtocol.LibraryItem {
            CiderProtocol.LibraryItem(id: id, kind: kind, title: title, artist: "", album: "",
                                      count: nil, cover: nil, available: true)
        }
        let items = [row("s1", .songs, "Deep Blue"), row("s2", .songs, "Blue Sky"),
                     row("s3", .songs, "Other"), row("a1", .albums, "Blue Notes"),
                     row("a2", .albums, "BLUÉ"), row("r1", .artists, "The Blues"),
                     row("p1", .playlists, "Blue Hour")]
        let result = CiderProtocol.LibraryItem.mixed(items, matching: "  blue ")
        XCTAssertEqual(result.map(\.id), ["a2", "a1", "p1", "s1", "r1", "s2", "s3"])
        XCTAssertEqual(CiderProtocol.LibraryItem.mixed(items, matching: ""), items)
        XCTAssertTrue(CiderProtocol.LibraryItem.mixed([], matching: "blue").isEmpty)
    }

    func testResultTypesAreDistinctEvenWithIdenticalTitles() {
        let kinds = Array(LibraryCategory.filters.dropFirst())
        XCTAssertEqual(kinds.map(\.itemLabel), ["Song", "Artist", "Album", "Playlist"])
        XCTAssertEqual(Set(kinds.map(\.symbol)).count, 4)
        let rows = kinds.map { kind in
            CiderProtocol.LibraryItem(id: kind.rawValue, kind: kind, title: "Blue", artist: "Blue",
                                      album: "", count: nil, cover: nil, available: true)
        }
        XCTAssertEqual(rows.map(\.resultCredit), ["Blue", "", "Blue", "Blue"])
        let playlist = CiderProtocol.LibraryItem(id: "list", kind: .playlists, title: "Blue",
            artist: "", album: "", count: 1, cover: nil, available: true)
        XCTAssertEqual(playlist.resultCredit, "1 song")
    }

    func testCombinedSearchKeepsSourcesAndFiltersSeparate() throws {
        let search = LibraryQuery(.all, collection: nil, search: "  Blue ", source: .catalogue)
        let library = LibraryQuery(.all, collection: nil, search: "Blue")
        XCTAssertEqual(search.term, "Blue")
        XCTAssertNotEqual(search, library)
        XCTAssertEqual(LibraryCategory.filters, [.all, .songs, .artists, .albums, .playlists])
        XCTAssertEqual(LibraryQuery(.all, collection: nil, search: " ").kind, .songs)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(search)) as? [String:Any]
        XCTAssertEqual(json?["kind"] as? String, "all")
        let items = LibraryCategory.filters.dropFirst().enumerated().map { index, category in
            CiderProtocol.LibraryItem(id: String(repeating: String(index), count: 48), kind: category,
                                      title: "Blue", artist: "", album: "", count: nil, cover: nil, available: true)
        }
        XCTAssertTrue(LibraryPage(items: items, error: nil, total: nil, next: nil).accepts(search))
        XCTAssertTrue(LibraryPage(items: [], error: nil, total: nil, next: nil).accepts(library))
        XCTAssertFalse(LibraryPage(items: items, error: nil, total: nil, next: 4).accepts(library))
        for kind in LibraryCategory.filters.dropFirst() {
            let filter = LibraryQuery(kind, collection: nil, search: "Blue", source: .catalogue)
            XCTAssertNotEqual(filter, search)
            XCTAssertTrue(LibraryPage(items: items.filter { $0.kind == kind }, error: nil, total: nil, next: 1).accepts(filter))
        }
    }

    func testCatalogueScopesAndFreshQueueTickets() throws {
        let search = LibraryQuery(.songs, collection: nil, search: "song", source: .catalogue)
        XCTAssertNotEqual(search, LibraryQuery(.songs, collection: nil, search: "song"))
        XCTAssertNotEqual(search, LibraryQuery(.songs, collection: nil, search: "", source: .featured))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(search)) as? [String:Any]
        XCTAssertEqual(encoded?["source"] as? String, "catalogue")
        let key = String(repeating: "a", count: 48)
        let shown = try load(["tickets":["startSelection":key,"shuffleSelection":key]])
        for action in ["startSelection","shuffleSelection"] {
            XCTAssertTrue(shown.permits(action, from: shown))
            XCTAssertFalse(try load(["tickets":[action:key],"queueVersion":"other"]).permits(action, from: shown))
            XCTAssertFalse(try load(["tickets":[action:key],"context":"other"]).permits(action, from: shown))
            XCTAssertLessThanOrEqual(try JSONEncoder().encode(Command(action:action,ticket:key,value:.library(key))).count,192)
        }
    }

    func testLibraryRequestAndSelection() throws {
        let key = String(repeating: "b", count: 48)
        let query = LibraryQuery(.recent, collection: nil, search: "  R&B  ")
        XCTAssertEqual(query.term, "R&B")
        XCTAssertEqual(query.kind, .songs)
        let album = LibraryItem(id: key, kind: .albums, title: "Test", artist: "", album: "",
                                count: 3, cover: key, available: true)
        let inside = LibraryQuery(.recent, collection: album, search: "old filter")
        XCTAssertEqual(inside.kind, .albums)
        XCTAssertEqual(inside.parent, key)
        XCTAssertEqual(inside.term, "")
        XCTAssertTrue(LibraryPage(items: [album], error: nil, total: 42, next: 1).accepts(query))
        XCTAssertFalse(LibraryPage(items: [album,album], error: nil, total: 2, next: nil).accepts(query))
        XCTAssertFalse(LibraryPage(items: [album], error: nil, total: 2, next: 0).accepts(query))
        let patch: [String:Any] = ["tickets":["libraryNext":key, "libraryLast":key, "playlistNext":key, "playlistLast":key],"queueVersion":"a"]
        let pc = try load(patch)
        let moved = try load(patch.merging(["queueVersion":"b"]) { _, new in new })
        for action in ["libraryNext","libraryLast","playlistNext","playlistLast"] {
            XCTAssertTrue(pc.permits(action, from: pc))
            XCTAssertFalse(moved.permits(action, from: pc))
            let body = try JSONEncoder().encode(Command(action: action, ticket: key, value: .library(key)))
            XCTAssertLessThanOrEqual(body.count, 192)
        }
    }

    func testPhoneHandoffRequiresStablePCAndPauseAuthority() throws {
        func source(_ patch: [String:Any] = [:]) throws -> DesktopTransfer? {
            try DesktopTransfer(load(["desktopSongID":"123", "time":43.125].merging(patch) { _, new in new }))
        }
        let paused = try XCTUnwrap(source())
        let playing = try XCTUnwrap(source(["state":"playing", "tickets":["pause":"ticket"]]))
        XCTAssertNil(try source(["state":"playing"]))
        XCTAssertNil(try source(["state":"stopped"]))
        XCTAssertNil(try source(["time":119.1]))
        XCTAssertNil(try source(["desktopSongID":"library.123"]))
        XCTAssertFalse(paused.canStart(from: playing))
        XCTAssertNil(paused.pausedPosition(after: playing))
        for patch in [["context":"different"], ["desktopSongID":"456"]] {
            let other = try XCTUnwrap(source(patch))
            XCTAssertFalse(other.canStart(from: paused))
            XCTAssertNil(paused.pausedPosition(after: other))
        }
        let shifted = try XCTUnwrap(source(["time":44]))
        XCTAssertFalse(shifted.canStart(from: paused))
        XCTAssertNil(shifted.pausedPosition(after: paused))
        let stable = try XCTUnwrap(source(["time":43.15]))
        XCTAssertEqual(paused.pausedPosition(after: stable)?.seconds, 43.125)
    }

    func testPhonePlaybackRequiresExactRecordingAndResumedPosition() throws {
        let song = try XCTUnwrap(DesktopTransfer(load(["desktopSongID":"123","time":63.25]))).song
        func reading(_ time: Double, id: String = "123", duration: Double = 120) -> MusicObservation {
            MusicObservation(storeID: id, duration: duration, position: time, index: 3)
        }
        XCTAssertTrue(song.playingNearTarget(reading(64), elapsed: 1))
        XCTAssertFalse(song.playingNearTarget(reading(0), elapsed: 1))
        XCTAssertFalse(song.playingNearTarget(reading(95), elapsed: 1))
        XCTAssertFalse(song.canSeek(reading(63, id: "456")))
        XCTAssertFalse(song.canSeek(reading(63, duration: 64)))
        XCTAssertFalse(song.playingNearTarget(reading(63), elapsed: .infinity))
    }

    func testHandoffPayloadIsBoundToObservedRecordingAndTime() throws {
        func sample(_ id: String = "123456789", _ time: Double = 76.375, _ index: Int = 10) -> MusicObservation {
            MusicObservation(storeID: id, duration: 206, position: time, index: index)
        }
        let song = try XCTUnwrap(SongTransfer(sample()))
        XCTAssertEqual(song.ms, 76375)
        XCTAssertTrue(song.settled(after: try XCTUnwrap(SongTransfer(sample("123456789", 76.38)))))
        XCTAssertFalse(song.settled(after: try XCTUnwrap(SongTransfer(sample("123456789", 0)))))
        XCTAssertFalse(song.settled(after: try XCTUnwrap(SongTransfer(sample("987654321")))))
        XCTAssertTrue(song.matches(sample("123456789", 77), row: 11))
        XCTAssertFalse(song.matches(sample("987654321"), row: 11))
        XCTAssertFalse(song.matches(sample("123456789", 91), row: 11))
        XCTAssertFalse(song.matches(sample(), row: 2))
        XCTAssertNil(SongTransfer(sample("0")))
        XCTAssertNil(SongTransfer(sample("123456789", 205.8)))
        let command = Command(action: "handoff", ticket: String(repeating: "a", count: 48), value: .handoff(song))
        let data = try JSONEncoder().encode(command)
        XCTAssertLessThanOrEqual(data.count, 192)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        let payload = try XCTUnwrap(json["value"] as? [String:Any])
        XCTAssertEqual(Set(payload.keys), ["id","ms"])
        XCTAssertEqual(payload["id"] as? String, "123456789")
        XCTAssertEqual(payload["ms"] as? Int, 76375)
    }

    func testTimedLineSeekUsesRealFractionalTime() throws {
        let line = Lyrics.Line(text: "test", start: 12.375, words: nil)
        XCTAssertEqual(line.seekTarget(duration: 30), 12.375)
        XCTAssertNil(line.seekTarget(duration: 12))
        XCTAssertNil(Lyrics.Line(text: "plain", start: nil, words: nil).seekTarget(duration: 30))
        let payload = try JSONEncoder().encode(Command(action: "seek", ticket: "t", value: .seconds(12.375)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
        XCTAssertEqual(object["value"] as? Double, 12.375)
    }

    func testAutomaticLockScreenDefaultsOnAndRemembersOff() throws {
        let name = "SwiftCider.tests." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertTrue(LockScreenStartup.automatic(in: settings))
        settings.set(false, forKey: LockScreenStartup.key)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: name))
        XCTAssertFalse(LockScreenStartup.automatic(in: reopened))
        reopened.set(true, forKey: LockScreenStartup.key)
        XCTAssertTrue(LockScreenStartup.automatic(in: settings))
    }

    func testAutomaticLockScreenRequiresPairedForegroundSongAndYieldsToPhone() throws {
        func check(_ song: Snapshot?, automatic: Bool = true, active: Bool = true,
                   paired: Bool = true, busy: Bool = false, other: Bool = false) -> LockScreenStartup.Decision {
            LockScreenStartup.decide(automatic: automatic, foreground: active, paired: paired,
                                     busy: busy, otherAudio: other, song: song)
        }
        let playing = try load(["state":"playing"])
        XCTAssertEqual(check(playing), .start)
        XCTAssertEqual(check(try load()), .start)
        XCTAssertEqual(check(playing, other: true), .otherAudio)
        XCTAssertEqual(check(playing, automatic: false), .wait)
        XCTAssertEqual(check(playing, active: false), .wait)
        XCTAssertEqual(check(playing, paired: false), .wait)
        XCTAssertEqual(check(playing, busy: true), .wait)
        XCTAssertEqual(check(try load(["state":"stopped"])), .wait)
        XCTAssertEqual(check(try load(["context":NSNull()])), .wait)
        XCTAssertEqual(check(nil), .wait)
    }

    func testVolumeStartupAndRouteChangesCannotSetPCVolume() {
        XCTAssertNil(VolumeSteps.Mode(rawValue: "control"))
        var steps = VolumeSteps(level: 0.5, now: 10)
        XCTAssertNil(steps.take())
        XCTAssertEqual(steps.observe(old: 0.5, new: 0.5625, at: 10.1), .ignored)
        XCTAssertNil(steps.take())
        XCTAssertEqual(steps.observe(old: 0.5625, new: 0.625, at: 11), .up)
        steps = VolumeSteps(level: 0.25, now: 11.01)
        XCTAssertNil(steps.take())
        XCTAssertEqual(steps.observe(old: 0.25, new: 0.7, at: 11.05), .ignored)
        XCTAssertEqual(steps.observe(old: 0.7, new: .nan, at: 12), .reset)
        XCTAssertNil(steps.take())
    }

    func testLargeJumpAndFastVolumeChangesRetainFinalZero() throws {
        var steps = VolumeSteps(level: 0.2, now: 0)
        XCTAssertEqual(steps.observe(old: 0.2, new: 1, at: 1), .up)
        let high = try XCTUnwrap(steps.take())
        XCTAssertEqual(high.percent, 100)
        for i in (1...16).reversed() {
            let result = steps.observe(old: Float(i)/16, new: Float(i-1)/16, at: 1.1 + Double(16-i)/100)
            XCTAssertEqual(result, .down)
        }
        XCTAssertEqual(steps.observe(old: 0, new: 0, at: 1.26), .ignored)
        let final = try XCTUnwrap(steps.take())
        XCTAssertEqual(final.percent, 0)
        XCTAssertFalse(steps.current(high, level: 1, now: 1.3))
        XCTAssertTrue(steps.current(final, level: 0, now: 1.3))
        XCTAssertFalse(steps.current(final, level: 0.5, now: 1.3))
        XCTAssertFalse(steps.current(final, level: 0, now: 3))
        XCTAssertNil(steps.take())
    }

    func testVolumeFineChangesAndOutOfOrderEvents() throws {
        var steps = VolumeSteps(level: 0.7, now: 0)
        XCTAssertEqual(steps.observe(old: 0.7, new: 0.69, at: 1), .down)
        XCTAssertEqual(steps.observe(old: 0.69, new: 0.91, at: 0.9), .ignored)
        XCTAssertEqual(steps.take()?.percent, 69)
        XCTAssertEqual(steps.observe(old: 0.69, new: 0.69, at: 2), .ignored)
        XCTAssertNil(steps.take())
    }

    func testMatchingVolumeUsesOnlyFreshTicketAndStablePCLevel() throws {
        let shown = try load()
        let latest = try load(["tickets":["volume":"current"]])
        let down = try XCTUnwrap(SystemTransport.volume(0).command(shown: shown, fresh: latest))
        XCTAssertEqual(down.ticket, "current")
        XCTAssertEqual(down.action, "volume")
        guard case .number(let level) = down.value else { return XCTFail("Missing volume") }
        XCTAssertEqual(level, 0)
        XCTAssertNil(SystemTransport.volume(40).command(shown: shown, fresh: try load(["volume":0.99])))
        XCTAssertNil(SystemTransport.volume(40).command(shown: shown, fresh: try load(["context":"other"])))
        XCTAssertNil(SystemTransport.volume(40).command(shown: shown, fresh: try load(["tickets":[:]])))
    }

    func testPhoneVolumeTargetBounds() {
        XCTAssertEqual(VolumeSteps.target(from: 0.35, percent: 74), 74)
        XCTAssertEqual(VolumeSteps.target(from: 0.99, percent: 100), 100)
        XCTAssertEqual(VolumeSteps.target(from: 0.001, percent: 0), 0)
        XCTAssertNil(VolumeSteps.target(from: 0, percent: 0))
        XCTAssertNil(VolumeSteps.target(from: 1, percent: 100))
        XCTAssertNil(VolumeSteps.target(from: 0.35, percent: -1))
        XCTAssertNil(VolumeSteps.target(from: 0.35, percent: Int.max))
        XCTAssertNil(VolumeSteps.target(from: nil, percent: 1))
        XCTAssertNil(VolumeSteps.target(from: .infinity, percent: 1))
    }

    func testPrivatePlayerContainsOnlyZeroSamples() {
        let bytes = PrivatePlayerAudio.silence()
        XCTAssertEqual(bytes.count, 44 + 64000)
        XCTAssertEqual(bytes.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(bytes[8..<16], Data("WAVEfmt ".utf8))
        XCTAssertEqual(bytes[36..<40], Data("data".utf8))
        XCTAssertEqual(Array(bytes[40..<44]), [0, 250, 0, 0])
        XCTAssertTrue(bytes.dropFirst(44).allSatisfy { $0 == 0 })
    }

    func testSystemTransportUsesFreshTicketAndChecksPlayState() throws {
        let paused = try load()
        let newer = try load(["tickets": ["play":"replaced","next":"new-next"]])
        let playing = try load(["state":"playing","tickets":["pause":"p","next":"n"]])
        let start = try XCTUnwrap(SystemTransport.toggle.command(shown: paused, fresh: newer))
        XCTAssertEqual(start.action, "play")
        XCTAssertEqual(start.ticket, "replaced")
        XCTAssertEqual(SystemTransport.toggle.command(shown: playing, fresh: playing)?.action, "pause")
        XCTAssertNil(SystemTransport.next.command(shown: paused, fresh: playing))
        XCTAssertNil(SystemTransport.previous.command(shown: paused, fresh: newer))
        XCTAssertNil(SystemTransport.next.command(shown: paused, fresh: try load(["context":"other"])))
        XCTAssertNil(SystemTransport.play.command(shown: paused, fresh: try load(["context":NSNull()])))
    }

    func testSystemScrubStaysOnTheSameRecording() throws {
        let item = try load()
        for seconds in [-1, 120, Double.infinity, Double.nan] {
            XCTAssertNil(SystemTransport.seek(seconds).command(shown: item, fresh: item))
        }
        let seek = SystemTransport.seek(67.875)
        XCTAssertNil(seek.command(shown: item, fresh: try load(["duration":121])))
        let command = try XCTUnwrap(seek.command(shown: item, fresh: item))
        guard case .seconds(let target) = command.value else { return XCTFail("Missing position") }
        XCTAssertEqual(target, 67.875)
    }

    func testMotionCoverBleedsThroughSafeAreasAndLeavesRoomForControls() {
        let phone = CoverBounds(width: 393, height: 852, wide: false)
        XCTAssertEqual(phone.width, 393)
        XCTAssertEqual(phone.height, 596.4, accuracy: 0.01)
        let landscape = CoverBounds(width: 852, height: 393, wide: true)
        XCTAssertEqual(landscape.width, 553.8, accuracy: 0.01)
        XCTAssertEqual(landscape.height, 393)
        let tablet = CoverBounds(width: 1024, height: 1366, wide: false)
        XCTAssertLessThanOrEqual(tablet.height, 1366)
        XCTAssertEqual(tablet.width, 1024)
    }

    func testLockScreenSelectsVariantsBySystemSupport() throws {
        let item = try load(["motionURL":"https://mvod.itunes.apple.com/art/tall.m3u8",
                             "motionSquareURL":"https://mvod.itunes.apple.com/art/square.m3u8"])
        let tall = try XCTUnwrap(item.animatedCover)
        let square = try XCTUnwrap(item.squareCover)
        let tallRequest = ArtworkPlaylist.Request(source: tall, shapes: [.tall])
        let squareRequest = ArtworkPlaylist.Request(source: square, shapes: [.square])
        func plan(_ supported: Set<ArtworkPlaylist.Shape>) -> [ArtworkPlaylist.Request] {
            ArtworkPlaylist.lockScreenRequests(primary: tall, square: square, supported: supported)
        }
        XCTAssertEqual(plan([.square]), [squareRequest])
        XCTAssertEqual(plan([.tall]), [tallRequest])
        XCTAssertEqual(plan([.square, .tall]), [squareRequest, tallRequest])
        XCTAssertTrue(plan([]).isEmpty)
    }

    func testLockScreenDeduplicatesSquareOnlyAndHandlesLegacyVideos() throws {
        let url = try XCTUnwrap(ArtworkPlaylist.url("https://mvod.itunes.apple.com/art/album.m3u8"))
        let both: Set<ArtworkPlaylist.Shape> = [.tall, .square]
        let squareRequest = ArtworkPlaylist.Request(source: url, shapes: [.square])
        XCTAssertEqual(ArtworkPlaylist.lockScreenRequests(primary: url, square: url, supported: both), [squareRequest])
        XCTAssertEqual(ArtworkPlaylist.lockScreenRequests(primary: nil, square: url, supported: both), [squareRequest])
        XCTAssertTrue(ArtworkPlaylist.lockScreenRequests(primary: url, square: url, supported: [.tall]).isEmpty)
        XCTAssertTrue(ArtworkPlaylist.lockScreenRequests(primary: nil, square: nil, supported: both).isEmpty)
        XCTAssertEqual(ArtworkPlaylist.lockScreenRequests(primary: url, square: nil, supported: both),
                       [ArtworkPlaylist.Request(source: url, shapes: both)])
        XCTAssertEqual(ArtworkPlaylist.lockScreenRequests(primary: url, square: nil, supported: [.square]), [squareRequest])
    }

    func testLockVideoSelectsOnlyExactSupportedShape() throws {
        let base = try XCTUnwrap(URL(string: "https://mvod.itunes.apple.com/art/master.m3u8"))
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=664x886,CODECS="avc1.64001f"
        off-by-two.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=486x648,CODECS="avc1.64001f"
        tall.m3u8
        #EXT-X-STREAM-INF:RESOLUTION=720x960,AUDIO="audio"
        mixed.m3u8
        #EXT-X-STREAM-INF:RESOLUTION=720x720
        square.m3u8
        """
        XCTAssertEqual(ArtworkPlaylist.select(master, base: base, tall: true, square: false)?.lastPathComponent, "tall.m3u8")
        XCTAssertEqual(ArtworkPlaylist.select(master, base: base, tall: false, square: true)?.lastPathComponent, "square.m3u8")
        XCTAssertNil(ArtworkPlaylist.select(master, base: base, tall: false, square: false))
    }

    func testLockVideoRequiresSingleClearAppleFile() throws {
        let base = try XCTUnwrap(URL(string: "https://mvod.itunes.apple.com/art/variant.m3u8"))
        let body = """
        #EXTM3U
        #EXT-X-MAP:URI="cover.mp4",BYTERANGE="899@0"
        #EXT-X-BYTERANGE:1000@899
        cover.mp4
        #EXT-X-BYTERANGE:900@1899
        cover.mp4
        #EXT-X-ENDLIST
        """
        func select(_ s: String) -> URL? {
            ArtworkPlaylist.select(s, base: base, tall: true, square: false)
        }
        XCTAssertEqual(select(body)?.absoluteString, "https://mvod.itunes.apple.com/art/cover.mp4")
        XCTAssertNil(select(body + "\n#EXT-X-KEY:METHOD=AES-128"))
        XCTAssertNil(select(body + "\ndifferent.mp4"))
        XCTAssertNil(select(body.replacingOccurrences(of: "cover.mp4", with: "//fake.test/file.mp4")))
        XCTAssertNil(select(body.replacingOccurrences(of: "cover.mp4", with: "file:///tmp/cover.mp4")))
    }

    func testMotionArtworkIsConfinedToAppleVideoURLs() throws {
        let valid = "https://video-ssl.itunes.apple.com/path/master.m3u8"
        XCTAssertEqual(try load(["motionURL":valid]).animatedCover?.absoluteString, valid)
        XCTAssertNil(try load(["motionURL":valid]).squareCover)
        XCTAssertEqual(try load(["motionSquareURL":valid]).squareCover?.absoluteString, valid)
        for bad in ["http://a.mzstatic.com/c.mp4","https://a.mzstatic.com/c.m4a",
                    "https://a.mzstatic.com.evil.test/c.mp4","https://user@a.mzstatic.com/c.mov"] {
            XCTAssertNil(try load(["motionURL":bad]).animatedCover)
            XCTAssertNil(try load(["motionSquareURL":bad]).squareCover)
        }
    }

    func testDifferentSongNeedsQueueTicketAndStableOrder() throws {
        let song = try XCTUnwrap(SongTransfer(MusicObservation(storeID: "222", duration: 210, position: 142, index: 0)))
        let patch: [String:Any] = ["tickets":["continueNext":"x"], "desktopSongID":"123"]
        let pc = try load(patch)
        XCTAssertEqual(pc.transferAction(song), "continueNext")
        XCTAssertFalse(try load().permits("continueNext", from: pc))
        XCTAssertNil(try load().transferAction(song))
        XCTAssertNil(try load(patch.merging(["queuePending": true]) { _, new in new }).transferAction(song))
        XCTAssertFalse(try load(patch.merging(["queueVersion":"new"]) { _, new in new }).permits("continueNext", from: pc))
        XCTAssertNil(try load(patch.merging(["desktopSongID":"222"]) { _, new in new }).transferAction(song))
    }

    func testHandoffChecksDesktopSession() throws {
        let patch: [String:Any] = ["tickets":["handoff":"x"], "queueVersion":"a", "desktopSongID":"123"]
        let first = try load(patch)
        XCTAssertTrue(first.permits("handoff", from: first))
        let match = try XCTUnwrap(SongTransfer(MusicObservation(storeID: "123", duration: 120, position: 20, index: 0)))
        XCTAssertTrue(first.accepts(match))
        XCTAssertFalse(try load(patch.merging(["state": "playing"]) { _, new in new }).accepts(match))
        XCTAssertFalse(try load(patch.merging(["desktopSongID": "567"]) { _, new in new }).accepts(match))
        XCTAssertFalse(try load(patch.merging(["duration": 20.3]) { _, new in new }).accepts(match))
        for key in ["context", "queueVersion", "desktopSongID"] {
            var changed = patch
            changed[key] = "changed"
            XCTAssertFalse(try load(changed).permits("handoff", from: first))
        }
        XCTAssertFalse(try load().permits("handoff", from: first))
    }

    func testPhoneObservation() {
        let reading = MusicObservation(storeID: "12345", duration: 220, position: 97.8, index: 0)
        XCTAssertEqual(reading.catalogue, "12345")
        XCTAssertEqual(reading.position, 97.8)
        XCTAssertEqual(reading.row, 1)
        for bad in ["", "0", "000", "l.123", "-3", "１２３", String(repeating: "8", count: 21)] {
            let result = MusicObservation(storeID: bad, duration: .infinity, position: .nan, index: NSNotFound)
            XCTAssertNil(result.catalogue)
            XCTAssertNil(result.position)
            XCTAssertNil(result.duration)
            XCTAssertNil(result.row)
        }
        XCTAssertNil(MusicObservation(storeID: nil, duration: 4, position: 5, index: -1).position)
        XCTAssertEqual(MusicObservation(storeID: nil, duration: nil, position: 0, index: nil).position, 0)
    }

    func testPhoneClockUsesOnlyFreshMeasurements() {
        var check = MusicObservation.ClockCheck()
        XCTAssertEqual(check.read(key: "a", position: 3, now: 0), "Checking…")
        XCTAssertEqual(check.read(key: "a", position: 5, now: 2), "Advancing")
        XCTAssertEqual(check.read(key: "b", position: 5, now: 3), "Checking…")
        XCTAssertEqual(check.read(key: "b", position: 5, now: 6), "Still")
        XCTAssertEqual(check.read(key: "b", position: 80, now: 7), "Position changed")
        XCTAssertEqual(check.read(key: nil, position: nil, now: 8), "Unavailable")
    }

    func testSoundChange() throws {
        let sample = SoundState(ticket: claim, values: ["listening": "game", "listeningAvailable": "on",
                                                       "duration": "2", "crossfade": "off", "output": "off"])
        let change = try XCTUnwrap(sample.change(.listening, to: "antifatigue"))
        let body = try JSONEncoder().encode(change)
        XCTAssertLessThanOrEqual(body.count, 192)
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: body),
                       ["ticket": claim, "field": "listening", "value": "antifatigue"])
        XCTAssertNil(sample.change(.listening, to: "game"))
        XCTAssertNil(sample.change(.listening, to: "other"))
        XCTAssertNil(sample.change(.automix, to: "on"))
        XCTAssertNil(sample.change(.duration, to: "31"))
        XCTAssertNil(sample.change(.output, to: "auto"))
        XCTAssertNotNil(sample.change(.duration, to: "30"))
        XCTAssertNotNil(sample.change(.crossfade, to: "on"))
        let locked = SoundState(ticket: claim, values: ["listening": "game", "listeningAvailable": "off"])
        XCTAssertNil(locked.change(.listening, to: "off"))
    }

    func testQRAndClaim() throws {
        let code = try XCTUnwrap(Pairing(origin + "/#" + claim))
        XCTAssertEqual(code.origin.absoluteString, origin)
        let request = code.request("claim", body: Data("claim=\(code.claim)".utf8))
        XCTAssertEqual(request.url?.absoluteString, origin + "/claim")
        XCTAssertEqual(request.httpBody?.count, 70)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), origin)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        for bad in ["http://desktop.example.ts.net:51040", "https://desktop.example.ts.net.evil:51040",
                    "https://user@desktop.example.ts.net:51040", "https://localhost:51040",
                    "https://desktop.example.ts.net:99999", origin + "/x", origin + "?other"] {
            XCTAssertNil(Pairing(bad + "/#" + claim))
        }
        XCTAssertNil(Pairing(origin + "/#" + claim + "\n"))
    }

    func testRememberedPC() throws {
        let token = String(repeating: "b", count: 64)
        let qr = try XCTUnwrap(Pairing(origin + "/#save=" + claim))
        let saved = try XCTUnwrap(SavedPC(qr, token: token))
        XCTAssertFalse(String(decoding: saved.data, as: UTF8.self).contains(claim))
        let restored = try XCTUnwrap(SavedPC(data: saved.data))
        let request = restored.request("state")
        XCTAssertEqual(request.url?.absoluteString, origin + "/state")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(SavedPC(try XCTUnwrap(Pairing(origin + "/#" + claim)), token: token))
        XCTAssertNil(SavedPC(qr, token: token + "\n"))
        XCTAssertNil(SavedPC(data: Data(("http://localhost:80\n" + token).utf8)))
        XCTAssertNil(SavedPC(data: Data((origin + "/x\n" + token).utf8)))
        XCTAssertNil(SavedPC(data: Data((origin + "\n" + token + "\n").utf8)))
    }

    func testCookieAndEvent() {
        let cookie = "__Host-sc0=" + claim
        XCTAssertEqual(Pairing.sessionCookie(cookie + "; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=600"), cookie)
        XCTAssertNil(Pairing.sessionCookie(cookie + "; Path=/"))
        XCTAssertNil(EventHint.parse(": keepalive"))
        XCTAssertEqual(EventHint.parse(#"data: {"id":4,"online":true}"#)?.id, 4)
    }

    func load(_ patch: [String: Any] = [:]) throws -> Snapshot {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "snapshot", withExtension: "json"))
        let data = try Data(contentsOf: file)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        for (key, value) in patch { object[key] = value }
        return try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testClockCompensatesSampleAgeAndRejectsForeignTicks() throws {
        var clock = PlaybackClock()
        let playing = try load(["state":"playing","time":10.0])
        clock.snapshot(playing, now: 100, roundTrip: 0.28, workMS: 240, sampleMS: 370, event: true, reset: true)
        XCTAssertEqual(try XCTUnwrap(clock.position(at: 100, duration: nil)), 10.39, accuracy: 0.001)
        clock.tick(ClockPoint(context: "other", time: 90, ageMS: 3, rate: 1), now: 100)
        XCTAssertEqual(try XCTUnwrap(clock.position(at: 100.6, duration: nil)), 10.99, accuracy: 0.001)
        clock.snapshot(playing, now: 100.6, roundTrip: 0.04, workMS: 10, sampleMS: 3, event: false, reset: false)
        XCTAssertEqual(try XCTUnwrap(clock.position(at: 100.6, duration: nil)), 10.99, accuracy: 0.001)
        clock.tick(ClockPoint(context: "track-A", time: 40, ageMS: 5, rate: 1), now: 101)
        XCTAssertEqual(try XCTUnwrap(clock.position(at: 101, duration: nil)), 40.02, accuracy: 0.001)
        clock.snapshot(try load(), now: 103, roundTrip: 1, workMS: 500, sampleMS: 500, event: false, reset: false)
        XCTAssertEqual(clock.position(at: 106, duration: nil), 3)
        XCTAssertFalse(clock.locked(106))
    }

    func testLateClockTicksNeverJumpOrReverseTheSyllableSweep() throws {
        let playing = try load(["state":"playing","time":10.0])
        for drift in [-0.19, 0.19] {
            var clock = PlaybackClock()
            clock.snapshot(playing, now: 100, roundTrip: 0, workMS: 0, sampleMS: 0, event: true, reset: true)
            clock.tick(ClockPoint(context: "track-A", time: 11 + drift, ageMS: 0, rate: 1), now: 101)
            var last = try XCTUnwrap(clock.position(at: 101, duration: nil))
            XCTAssertEqual(last, 11, accuracy: 0.0001)
            for i in 1...120 {
                let time = try XCTUnwrap(clock.position(at: 101 + Double(i) / 120, duration: nil))
                XCTAssertGreaterThan(time - last, 0.005)
                XCTAssertLessThan(time - last, 0.012)
                last = time
            }
            XCTAssertEqual(last, 12 + drift, accuracy: 0.0001)
            clock.tick(ClockPoint(context: "track-A", time: 40, ageMS: 0, rate: 1), now: 102)
            XCTAssertEqual(try XCTUnwrap(clock.position(at: 102, duration: nil)), 40, accuracy: 0.0001)
        }
    }

    func testWordsStayOnThePlaybackClock() throws {
        let json = ": sync {\"context\":\"\(String(repeating: "a", count: 48))\",\"time\":6,\"ageMS\":10,\"rate\":1}"
        XCTAssertNotNil(ClockPoint.parse(json))
        XCTAssertNil(ClockPoint.parse(json.replacingOccurrences(of: "10,", with: "999,")))
        XCTAssertNil(ClockPoint.parse(": level 11"))
        XCTAssertEqual(PlaybackClock.lyricTime(1, offsetMS: 200, rate: 1.25), 1.25)
        XCTAssertEqual(PlaybackClock.lyricTime(1, offsetMS: -250, rate: 1), 0.75)
        let word = Lyrics.Word(start: 0.9, end: 1.5, index: 0, until: 1)
        let lyrics = Lyrics(timed: true, wordLines: 1, spanLines: 0, lines: [.init(text: "a", start: 1, words: [word])])
        XCTAssertEqual(lyrics.current(at: 0.9), 0)
        XCTAssertNil(lyrics.current(at: 0.89))
    }

    func testAtmosPlaybackAndAvailabilityAreDistinct() throws {
        XCTAssertNil(try load().atmosLabel)
        XCTAssertEqual(try load(["atmosAvailable": true]).atmosLabel, "Dolby Atmos available")
        XCTAssertEqual(try load(["atmosAvailable": true, "dolbyAtmos": true]).atmosLabel, "Dolby Atmos")
        XCTAssertNil(try load(["state": "stopped", "dolbyAtmos": true]).atmosLabel)
        XCTAssertEqual(try load(["lyricsPending": true]).lyricsPending, true)
    }

    func testQualityButtonFollowsPlaybackAndKeepsAtmosPriority() throws {
        for code in ["256", "64"] {
            let song = try load(["state": "playing", "audioFlavor": code])
            XCTAssertEqual(song.qualityLabel, "AAC · \(code) kbps")
            XCTAssertEqual(song.qualityLabel, StreamDetails(flavor: code, route: nil).quality)
            XCTAssertEqual(try load(["state": "paused", "audioFlavor": code]).qualityLabel, song.qualityLabel)
            XCTAssertEqual(try load(["atmosAvailable": true, "audioFlavor": code]).qualityLabel, "Dolby Atmos available")
            XCTAssertNil(try load(["state": "stopped", "audioFlavor": code]).qualityLabel)
        }
        for code in ["atmos", "bin_64", "bin_256"] {
            XCTAssertEqual(try load(["dolbyAtmos": true, "audioFlavor": code]).qualityLabel, "Dolby Atmos")
        }
        XCTAssertNil(try load().qualityLabel)
        XCTAssertNil(try load(["audioFlavor": "unknown"]).qualityLabel)
    }

    func testAudioDetailsFollowTheActualStream() throws {
        for (code, rate) in [("bin_256", "256"), ("bin_64", "64")] {
            let state = try load(["audioFlavor": code, "dolbyAtmos": true])
            let details = StreamDetails(flavor: state.audioFlavor, route: "standard")
            XCTAssertEqual(details.mode, "Binaural")
            XCTAssertEqual(details.quality, "AAC · \(rate) kbps")
            let stereo = StreamDetails(flavor: rate, route: "binaural")
            XCTAssertEqual(stereo.mode, "Stereo")
            XCTAssertEqual(stereo.quality, details.quality)
        }
        XCTAssertEqual(StreamDetails(flavor: "atmos", route: "standard").mode, "Standard")
        XCTAssertEqual(StreamDetails(flavor: "atmos", route: "passthrough").mode, "Passthrough")
        XCTAssertEqual(StreamDetails(flavor: "atmos", route: nil).mode, "Multichannel")
        XCTAssertEqual(StreamDetails(flavor: "atmos", route: nil).quality, "Dolby Atmos")
        XCTAssertNil(try load().audioFlavor)
        XCTAssertEqual(StreamDetails(flavor: nil, route: "standard").mode, "Unknown")
        XCTAssertEqual(StreamDetails(flavor: "unknown", route: nil).quality, "Unavailable")
        XCTAssertEqual(StreamDetails.output(["sampleRate": "48000", "channels": "2"]), "48 kHz · 2 ch")
        XCTAssertNil(StreamDetails.output(["sampleRate": "bad", "channels": "0"]))
    }

    func testLyricIndexMatchesFullScanThroughSeeksOverlapsAndGaps() {
        var lines = [Lyrics.Line]()
        for i in 0..<240 {
            let start = Double(i / 2) + (i.isMultiple(of: 5) ? 0.75 : 0)
            let end = start + Double(1 + i % 6) * 0.25
            let word = Lyrics.Word(start: start, end: end, index: 0, until: 1)
            lines.append(.init(text: "x", start: start, words: i.isMultiple(of: 11) ? nil : [word]))
        }
        let lyrics = Lyrics(timed: true, wordLines: 218, spanLines: 0, lines: lines)
        for tick in stride(from: 976, through: -2, by: -1) {
            let time = Double(tick) / 8
            var expected = IndexSet()
            var started: Int?
            var finished: Int?
            var latest = -Double.infinity
            for (i, line) in lines.enumerated() {
                guard let start = line.start, start <= time else { continue }
                started = i
                guard let end = line.end else { continue }
                if time < end { expected.insert(i) }
                else if end > latest { latest = end; finished = i }
            }
            if let started, lines[started].end == nil { expected.insert(started) }
            if expected.isEmpty, let finished { expected.insert(finished) }
            XCTAssertEqual(lyrics.activeLines(at: time), expected, "at \(time)")
        }
    }

    func testLeadKeepsFocusThroughShorterBackingVocals() {
        let lyrics = Lyrics(timed: true, wordLines: 2, spanLines: 0, lines: [
            .init(text: "one two", start: 1, words: [
                .init(start: 1, end: 2, index: 0, until: 3),
                .init(start: 3, end: 4, index: 4, until: 7)
            ]),
            .init(text: "(echo)", start: 1.5, words: [
                .init(start: 1.5, end: 3.5, index: 1, until: 5)
            ]),
            .init(text: "next", start: 5, words: nil)
        ])
        XCTAssertEqual(lyrics.activeLines(at: 1.49), [0])
        XCTAssertEqual(lyrics.activeLines(at: 1.5), [0, 1])
        XCTAssertEqual(lyrics.current(at: 1.5), 0)
        XCTAssertEqual(lyrics.current(at: 2.5), 0)
        XCTAssertEqual(lyrics.activeLines(at: 3.5), [0])
        XCTAssertEqual(lyrics.current(at: 4.5), 0)
        XCTAssertEqual(lyrics.activeLines(at: 5), [2])
        XCTAssertEqual(lyrics.activeLines(at: 3.25), [0, 1])
    }

    func testSimultaneousVoicesFinishIndependently() {
        let lyrics = Lyrics(timed: true, wordLines: 2, spanLines: 0, lines: [
            .init(text: "lead", start: 1, words: [.init(start: 1, end: 2, index: 0, until: 4)]),
            .init(text: "echo", start: nil, words: [.init(start: 1, end: 3, index: 0, until: 4)])
        ])
        XCTAssertTrue(lyrics.activeLines(at: nil).isEmpty)
        XCTAssertTrue(lyrics.activeLines(at: 0.99).isEmpty)
        XCTAssertEqual(lyrics.activeLines(at: 1), [0, 1])
        XCTAssertEqual(lyrics.current(at: 1), 0)
        XCTAssertEqual(lyrics.activeLines(at: 2), [1])
        XCTAssertEqual(lyrics.current(at: 3), 1)
    }

    func testInlineBackingWordsUseTheirOwnOffsetsAndTimes() throws {
        let data = Data(#"""
        {"text":"one two (hi)","start":1.2,"words":[
            {"start":1,"end":2,"index":0,"until":3},
            {"start":1,"end":1.5,"index":9,"until":11},
            {"start":2,"end":3,"index":4,"until":7}
        ]}
        """#.utf8)
        let line = try JSONDecoder().decode(Lyrics.Line.self, from: data)
        XCTAssertEqual(line.spans.map { String(line.text[$0.range]) }, ["one", "two", "hi"])
        XCTAssertEqual(line.spans.map { $0.word.start }, [1, 2, 1])
        XCTAssertEqual(line.spans.map { $0.word.end }, [2, 3, 1.5])
        XCTAssertEqual(line.seekTarget(duration: 10), 1)
        XCTAssertEqual(line.end, 3)
    }

    func testInvalidBackingRangesDoNotDisableValidWords() {
        let line = Lyrics.Line(text: "a 🎶 b", start: 1, words: [
            .init(start: 1, end: 2, index: 0, until: 1),
            .init(start: 1, end: 5, index: 0, until: 1),
            .init(start: 1, end: 5, index: 2, until: 3),
            .init(start: 2, end: 3, index: 5, until: 6)
        ])
        XCTAssertEqual(line.spans.map { String(line.text[$0.range]) }, ["a", "b"])
        XCTAssertEqual(line.end, 3)
    }

    func testReconciliationAndClock() throws {
        let old = try load()
        XCTAssertEqual(old.position(after: 9), 3)
        XCTAssertEqual(try load(["state":"playing","rate":1.5]).position(after: 40), 18)
        var delta = try load(["assets":NSNull()])
        delta.merge(old)
        XCTAssertEqual(delta.assets?.lyrics?.current(at: 3), 0)
        XCTAssertTrue(delta.permits("jump", from: old))
        var changed = try load(["revision":"rev-B","assets":NSNull()])
        changed.merge(old)
        XCTAssertNil(changed.assets)
        XCTAssertFalse(changed.permits("jump", from: old))
        XCTAssertFalse(try load(["context":"other"]).permits("next", from: old))
        XCTAssertFalse(try load(["volume":0.21]).permits("volume", from: old))
        XCTAssertFalse(try load(["state":"playing"]).permits("play", from: old))
    }

    func testLateCoversDoNotRetargetQueueTaps() throws {
        let before = try load()
        let coverChanged = try load(["revision":"new-cover"])
        XCTAssertTrue(coverChanged.permits("jump", from: before))
        XCTAssertFalse(try load(["queueVersion":"changed-order"]).permits("jump", from: before))
        XCTAssertFalse(try load(["queuePending":true]).permits("move", from: before))
        XCTAssertNil(Assets.decodeImage("https://example.invalid/image.jpg"))
        XCTAssertNil(Assets.decodeImage("data:text/html;base64,YQ=="))
        XCTAssertEqual(Assets.decodeImage("data:image/jpeg;base64,YQ=="), Data([97]))
    }

    func testSkipPreviewNeverChangesPlayback() throws {
        let original = try load()
        XCTAssertEqual(original.preview(for: "next", value: nil)?.title, "Two")
        XCTAssertEqual(original.preview(for: "jump", value: .number(2))?.title, "Three")
        XCTAssertNil(original.preview(for: "previous", value: nil))
        XCTAssertNil(original.preview(for: "jump", value: .number(20)))
        XCTAssertNil(try load(["shuffle":true]).preview(for: "next", value: nil))
        XCTAssertNil(try load(["queuePending":true]).preview(for: "next", value: nil))
        XCTAssertEqual(original.title, "<b>sample</b>")
        XCTAssertEqual(original.assets?.queue?.position, 0)
    }

    func testUpcomingOnly() throws {
        let old = try load()
        let page = try XCTUnwrap(old.assets?.queue)
        XCTAssertTrue(page.canMove(1, to: 2, in: old))
        XCTAssertFalse(page.canMove(1, to: 0, in: old))
        XCTAssertFalse(page.canMove(2, to: 3, in: old))
        XCTAssertFalse(page.canMove(1, to: 2, in: try load(["moveBlocked":true])))
        let busy = QueuePage(offset: 0, position: 0, total: 3, mode: "busy", items: page.items)
        XCTAssertFalse(busy.canMove(1, to: 2, in: old))
    }

    func testOnlyExplicitIntervalsAndUnicodeOffsets() throws {
        let line = Lyrics.Line(text: "🎶 go", start: 0, words: [.init(start: 1, end: 1.5, index: 3, until: 5)])
        XCTAssertNil(line.highlight(at: 0.9))
        let range = try XCTUnwrap(line.highlight(at: 1))
        XCTAssertEqual(String(line.text[range]), "go")
        XCTAssertNil(line.highlight(at: 1.5))
        XCTAssertNil(try load().assets?.lyrics?.lines.first?.highlight(at: 3))
    }

    func testMeterFramesStaySeparateFromPlaybackHints() {
        XCTAssertEqual(MusicEnvelope.parse(": level 0"), 0)
        XCTAssertEqual(MusicEnvelope.parse(": level 255"), 255)
        XCTAssertNil(EventHint.parse(": level 10"))
        for invalid in [": level 256", ": level -1", ": level +1", ": level 1.5", "data: 40", ": level 0000"] {
            XCTAssertNil(MusicEnvelope.parse(invalid))
        }
    }

    func testWaveformShowsOnlyRecentCiderSamples() {
        let meter = MusicEnvelope()
        XCTAssertEqual(meter.waveform(at: 2), Array(repeating: 0, count: 7))
        meter.accept(255, at: 2)
        let loud = meter.waveform(at: 2)
        XCTAssertEqual(loud.last, 1)
        meter.accept(0, at: 2.03)
        let after = meter.waveform(at: 2.04)
        XCTAssertEqual(after[5], 1)
        XCTAssertEqual(after[6], 0)
        XCTAssertLessThan(meter.waveform(at: 2.36)[5], 0.04)
        XCTAssertEqual(meter.waveform(at: 2.7).max(), 0)
        meter.accept(34, at: 2.71)
        XCTAssertGreaterThan(meter.waveform(at: 2.71)[6], 0)
        XCTAssertEqual(meter.waveform(at: 2.71)[4], 0)
        meter.reset()
        XCTAssertEqual(meter.waveform(at: 2.72).max(), 0)
    }

    func testPulseNeedsRealEnergyAndDecays() {
        let meter = MusicEnvelope()
        for n in 0...10 { meter.accept(0, at: Double(n) / 30) }
        XCTAssertEqual(meter.phase, 0)
        XCTAssertEqual(meter.strength(at: 0.34), 0)
        for n in 11...90 { meter.accept(45, at: Double(n) / 30) }
        let steady = meter.strength(at: 3)
        meter.accept(220, at: 3.04)
        XCTAssertGreaterThan(meter.strength(at: 3.04), steady + 0.3)
        let phase = meter.phase
        for n in 1...25 { meter.accept(0, at: 3.04 + Double(n) / 30) }
        XCTAssertEqual(meter.phase, phase)
        XCTAssertLessThan(meter.strength(at: 3.88), 0.01)
        meter.accept(180, at: 4)
        XCTAssertEqual(meter.strength(at: 4.6), 0)
        XCTAssertFalse(meter.fresh(at: 4.6))
        meter.reset()
        XCTAssertEqual(meter.strength(at: 4), 0)
    }

    func testWireCommands() throws {
        let command = Command(action: "move", ticket: claim, value: .move(1, 2))
        let data = try JSONEncoder().encode(command)
        XCTAssertLessThanOrEqual(data.count, 192)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        XCTAssertEqual(json["value"] as? [String:Int], ["from":1,"to":2])
        XCTAssertNotNil(Reply(result: "uncertain").message)
    }
}
