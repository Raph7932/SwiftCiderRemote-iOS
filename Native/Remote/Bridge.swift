import Foundation
import Security
import UIKit

enum PCKeychain {
    // Separate storage namespace, unrelated to the PC URL and credentials.
    private static let scopeKey = "playlistCoverScope"

    static func coverScope() -> UUID {
        if let raw = UserDefaults.standard.string(forKey: scopeKey), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: scopeKey)
        return id
    }

    private static func discardCovers() {
        guard let raw = UserDefaults.standard.string(forKey: scopeKey), let id = UUID(uuidString: raw) else { return }
        UserDefaults.standard.removeObject(forKey: scopeKey)
        Task {
            await LibraryPageCache.shared.clear(id)
            await LibraryCoverCache.shared.clear(id)
        }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.swiftcider.remote.pc",
         kSecAttrAccount as String: "primary"]
    }

    static func load() throws -> SavedPC? {
        var item = query
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data,
              let pc = SavedPC(data: bytes) else { throw LinkError.storage }
        return pc
    }

    static func save(_ pc: SavedPC) throws {
        var item = query
        item[kSecValueData as String] = pc.data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess,
              try load()?.data == pc.data else { throw LinkError.storage }
        discardCovers()
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LinkError.storage }
        discardCovers()
    }
}

enum LinkError: Error { case denied, invalid, storage }

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class Bridge {
    private let pairing: Pairing
    private let session: URLSession
    private var cookie: String?

    private(set) var saved: SavedPC?
    private var coverScope: UUID?

    init(_ pairing: Pairing, saved: SavedPC? = nil) {
        self.pairing = pairing
        self.saved = saved
        if saved != nil { coverScope = PCKeychain.coverScope() }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 620
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    func close() {
        cookie = nil
        coverJob?.cancel()
        session.invalidateAndCancel()
    }

    private func checked(_ response: URLResponse, type: String) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw LinkError.invalid }
        if http.statusCode == 403 { throw LinkError.denied }
        guard http.statusCode == 200, http.mimeType == type else { throw LinkError.invalid }
        return http
    }

    func claim() async throws {
        let data = Data("claim=\(pairing.claim)".utf8)
        var request = pairing.request("claim", body: data)
        if pairing.remember { request.setValue("1", forHTTPHeaderField: "X-Swift-Cider-Pair") }
        let (_, response) = try await session.data(for: request)
        let http = try checked(response, type: "text/html")
        try Task.checkCancellation()
        if pairing.remember {
            guard let token = http.value(forHTTPHeaderField: "X-Swift-Cider-Device"),
                  let pc = SavedPC(pairing, token: token) else { throw LinkError.invalid }
            try PCKeychain.save(pc)
            saved = pc
            coverScope = PCKeychain.coverScope()
            return
        }
        guard let value = Pairing.sessionCookie(http.value(forHTTPHeaderField: "Set-Cookie")) else {
            throw LinkError.invalid
        }
        cookie = value
    }

    private func authenticated(_ path: String, body: Data? = nil) -> URLRequest {
        saved?.request(path, body: body) ?? pairing.request(path, cookie: cookie, body: body)
    }

    private func read<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        _ = try checked(response, type: "application/json")
        guard data.count <= 4_000_000 else { throw LinkError.invalid }
        return try JSONDecoder().decode(T.self, from: data)
    }

    struct TimedRead {
        let value: Snapshot
        let workMS, sampleMS: Double?
        let event: Bool
    }

    func snapshot(previous: Snapshot?, offset: Int?, event: Int, retryLyrics: String? = nil) async throws -> TimedRead {
        var request = authenticated("state")
        if let retryLyrics, retryLyrics == previous?.context {
            request.setValue(retryLyrics, forHTTPHeaderField: "X-Retry-Lyrics")
        }
        request.setValue(previous?.revision ?? "none", forHTTPHeaderField: "X-Media-Revision")
        request.setValue(offset.map { String($0) } ?? "current", forHTTPHeaderField: "X-Queue-Offset")
        request.setValue(String(event), forHTTPHeaderField: "X-Event-Id")
        let (data, response) = try await session.data(for: request)
        let http = try checked(response, type: "application/json")
        guard data.count <= 4_000_000 else { throw LinkError.invalid }
        var fresh = try JSONDecoder().decode(Snapshot.self, from: data)
        fresh.merge(previous)
        func milliseconds(_ field: String) -> Double? {
            guard let text = http.value(forHTTPHeaderField: field), let value = Double(text), value.isFinite else { return nil }
            return value
        }
        return TimedRead(value: fresh, workMS: milliseconds("X-Cider-Work-Ms"),
                         sampleMS: milliseconds("X-Cider-Sample-Ms"),
                         event: http.value(forHTTPHeaderField: "X-Cider-Clock") == "event")
    }

    // A new title can arrive before its asynchronous artwork download.
    // Ask for the changed revision while this transaction owns the tickets.
    func playerSnapshot(previous: Snapshot?, offset: Int?, event: Int, waitForCover: Bool, retryLyrics: String? = nil) async throws -> TimedRead {
        var read = try await snapshot(previous: previous, offset: offset, event: event, retryLyrics: retryLyrics)
        if waitForCover {
            for ms in [120, 240, 480, 720] {
                let item = read.value
                guard item.state != .stopped,
                      item.context == nil || (item.currentCover != nil && item.assets?.artwork == nil) else { break }
                try await Task.sleep(for: .milliseconds(ms))
                read = try await snapshot(previous: item, offset: offset, event: event)
            }
        }
        return read
    }

    private func coverRequest(_ ids: [String]) throws -> URLRequest {
        guard !ids.isEmpty, ids.count <= 12, ids.allSatisfy({
            $0.utf8.count == 48 && $0.allSatisfy(\.isHexDigit)
        }) else { throw LinkError.invalid }
        var request = authenticated("covers")
        request.setValue(ids.joined(separator: ","), forHTTPHeaderField: "X-Cover-IDs")
        return request
    }

    // The PC accepts one cover request at a time. Finish a started page
    // even when scrolling cancels the caller. Drop obsolete waiting pages.
    private var coverJob: Task<Void, Error>?

    private func withCoverSlot(_ work: @escaping @MainActor () async throws -> Void) async throws {
        while let job = coverJob {
            _ = await job.result
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        let job = Task { @MainActor in
            defer { self.coverJob = nil }
            try await work()
        }
        coverJob = job
        try await job.value
    }

    func thumbnails(_ ids: [String]) async throws -> [String:Data] {
        let request = try coverRequest(ids)
        var pictures = [String:Data]()
        try await withCoverSlot {
            let result: [String:String] = try await self.read(request)
            pictures = result.filter { ids.contains($0.key) }.compactMapValues { Assets.decodeImage($0) }
        }
        return pictures
    }

    // Disk hits bypass the network slot, even when an earlier page is still downloading.
    func cachedLibraryCovers(_ rows: [LibraryItem]) async -> [String:UIImage] {
        guard let coverScope, rows.contains(where: \.storesCover) else { return [:] }
        let bytes = await LibraryCoverCache.shared.images(for: rows, scope: coverScope)
        guard !bytes.isEmpty, !Task.isCancelled else { return [:] }
        let decoded = await Task.detached(priority: .userInitiated) {
            bytes.compactMapValues { CoverArt.thumbnail($0) }
        }.value
        var images = [String:UIImage]()
        for row in rows {
            guard let image = decoded[row.coverCacheKey] else { continue }
            remember(image, for: row.coverCacheKey)
            images[row.id] = image
        }
        return images
    }

    func libraryCovers(_ rows: [LibraryItem], receive: @escaping @MainActor ([String:UIImage]) -> Void) async throws {
        try await withCoverSlot {
            // The previous request may have filled the cache while we waited.
            var cached = [String:UIImage]()
            let batch = LibraryCoverBatch(rows.filter { row in
                guard let image = self.libraryImages.object(forKey: row.coverCacheKey as NSString) else { return true }
                cached[row.id] = image
                return false
            })
            if !cached.isEmpty { receive(cached) }
            guard !batch.ids.isEmpty else { return }
            var request = try self.coverRequest(batch.ids)
            request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
            let (stream, response) = try await self.session.bytes(for: request)
            let progressive = response.mimeType == "application/x-ndjson"
            _ = try self.checked(response, type: progressive ? "application/x-ndjson" : "application/json")
            try await Self.decodeCovers(stream, ids: batch.ids, progressive: progressive) { id, image, data in
                guard let matches = batch.rowsByID[id], let row = matches.first else { return }
                self.remember(image, for: row.coverCacheKey)
                var updates = [String:UIImage]()
                for match in matches { updates[match.id] = image }
                receive(updates)
                if let scope = self.coverScope, matches.contains(where: \.storesCover) {
                    await LibraryCoverCache.shared.store(data, for: matches, scope: scope)
                }
            }
        }
    }

    // Older helpers return one compact JSON object. Newer ones send a
    // single object per line so a slow CDN response cannot hide fast covers.
    private nonisolated static func decodeCovers(_ stream: URLSession.AsyncBytes, ids: [String],
                                                progressive: Bool,
                                                receive: @MainActor (String, UIImage, Data) async -> Void) async throws {
        var remaining = Set(ids)
        var budget = 4_000_000
        for try await line in stream.lines {
            try Task.checkCancellation()
            budget -= line.utf8.count
            guard budget >= 0 else { throw LinkError.invalid }
            let images = try JSONDecoder().decode([String:String].self, from: Data(line.utf8))
            guard !progressive || images.count == 1 else { throw LinkError.invalid }
            for (id, encoded) in images {
                guard remaining.remove(id) != nil else { throw LinkError.invalid }
                if let data = Assets.decodeImage(encoded), let image = CoverArt.thumbnail(data) {
                    await receive(id, image, data)
                }
            }
        }
    }

    // Limited to this paired connection. Coalesce warm-up and visible requests.
    private var pages: [LibraryQuery: (time: TimeInterval, page: LibraryPage)] = [:]
    private var pendingPages: [LibraryQuery: (id: UUID, refresh: Bool, task: Task<LibraryPage, Error>)] = [:]
    let libraryImages: NSCache<NSString, UIImage> = {
        let images = NSCache<NSString, UIImage>()
        images.countLimit = 160
        images.totalCostLimit = 32 * 1024 * 1024
        return images
    }()

    private func remember(_ image: UIImage, for key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        libraryImages.setObject(image, forKey: key as NSString, cost: cost)
    }

    func preview(_ query: LibraryQuery) async -> LibraryPage? {
        guard let coverScope else { return nil }
        return await LibraryPageCache.shared.read(query, scope: coverScope)
    }

    func library(_ query: LibraryQuery, refresh: Bool = false) async throws -> LibraryPage {
        if let job = pendingPages[query], !refresh || job.refresh { return try await job.task.value }
        if !refresh {
            if let hit = pages[query], ProcessInfo.processInfo.systemUptime - hit.time < 45 { return hit.page }
        }
        var request = query
        request.refresh = refresh
        let id = UUID()
        let task = Task { try await fetchLibrary(request) }
        pendingPages[query] = (id, refresh, task)
        defer { if pendingPages[query]?.id == id { pendingPages[query] = nil } }
        let page = try await task.value
        if pendingPages[query]?.id == id && page.accepts(query) {
            if pages.count >= 36, let oldest = pages.min(by: { $0.value.time < $1.value.time }) {
                pages.removeValue(forKey: oldest.key)
            }
            pages[query] = (ProcessInfo.processInfo.systemUptime, page)
            if query.snapshotKey != nil, let scope = coverScope {
                Task { await LibraryPageCache.shared.store(page, for: query, scope: scope) }
            }
        }
        return page
    }

    private func fetchLibrary(_ query: LibraryQuery) async throws -> LibraryPage {
        guard saved != nil else { throw LinkError.invalid }
        let body = try JSONEncoder().encode(query)
        guard body.count <= 960 else { throw LinkError.invalid }
        return try await read(authenticated("library", body: body))
    }

    func sound() async throws -> SoundState {
        try await read(authenticated("sound"))
    }

    func setSound(_ change: SoundState.Change) async throws -> Reply {
        let body = try JSONEncoder().encode(change)
        guard body.count <= 192 else { throw LinkError.invalid }
        return try await read(authenticated("sound", body: body))
    }

    func send(_ command: Command) async throws -> Reply {
        let body = try JSONEncoder().encode(command)
        guard body.count <= 192 else { throw LinkError.invalid }
        return try await read(authenticated("command", body: body))
    }

    func watch(wantsBands: Bool, level: (UInt8) -> Void, bands: (BandFrame) -> Void,
               sync: (ClockPoint) -> Void, receive: (EventHint) -> Void) async throws {
        var request = authenticated("events")
        request.setValue("1", forHTTPHeaderField: "X-Cider-Clock")
        request.setValue("1", forHTTPHeaderField: "X-Cider-Meter")
        if wantsBands { request.setValue("1", forHTTPHeaderField: "X-Cider-Bands") }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        _ = try checked(response, type: "text/event-stream")
        for try await line in stream.lines {
            try Task.checkCancellation()
            if let sample = MusicEnvelope.parse(line) { level(sample) }
            else if wantsBands, let frame = BandFrame(line) { bands(frame) }
            else if let point = ClockPoint.parse(line) { sync(point) }
            else if let hint = EventHint.parse(line) { receive(hint) }
        }
    }
}
