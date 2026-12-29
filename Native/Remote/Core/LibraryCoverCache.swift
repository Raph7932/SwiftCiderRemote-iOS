import Foundation
import CryptoKit

extension LibraryItem {
    var storesCover: Bool {
        guard cover != nil else { return false }
        return kind == .playlists || kind == .albums || slot != nil ||
            (kind == .songs && section == HomeShelf.tracks.rawValue)
    }

    // Keep the existing saved-playlist identity across the upgrade.
    // Other renditions share artwork by image key, never by song title.
    var diskImageID: String? {
        guard storesCover else { return nil }
        let identity: String
        if kind == .playlists, let playlistKey, !playlistKey.isEmpty, let modified, modified.isFinite {
            identity = "saved:\(playlistKey):\(modified.bitPattern):\(count ?? -1):\(tint ?? "")"
        } else if let imageKey {
            identity = "art:\(imageKey)"
        } else {
            return nil
        }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// Only compressed, successfully decoded library thumbnails enter this
// purgeable folder. All filesystem work is isolated from the UI actor.
actor LibraryCoverCache {
    // Retain the directory used in build 45.
    static let shared = LibraryCoverCache(root: URL.cachesDirectory.appendingPathComponent("PlaylistCovers-v1"))
    private let root: URL
    private let limit: Int
    private let files = FileManager.default
    private let lifetime: TimeInterval = 7 * 24 * 60 * 60
    private let maxImage = 200_000
    private var usage = [UUID:Int]()

    init(root: URL, limit: Int = 32 * 1024 * 1024) {
        self.root = root
        self.limit = limit
    }

    private func folder(_ scope: UUID) -> URL {
        root.appendingPathComponent(scope.uuidString, isDirectory: true)
    }

    func clear(_ scope: UUID) {
        usage[scope] = nil
        try? files.removeItem(at: folder(scope))
    }

    func images(for rows: [LibraryItem], scope: UUID, now: Date = Date()) -> [String:Data] {
        var found = [String:Data]()
        for row in rows {
            guard !Task.isCancelled else { break }
            guard found[row.coverCacheKey] == nil, let id = row.diskImageID else { continue }
            let path = folder(scope).appendingPathComponent(id)
            guard let info = try? path.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let date = info.contentModificationDate, let size = info.fileSize else { continue }
            guard (1...maxImage).contains(size), now.timeIntervalSince(date) < lifetime else {
                try? files.removeItem(at: path)
                continue
            }
            found[row.coverCacheKey] = try? Data(contentsOf: path)
        }
        return found
    }

    func store(_ data: Data, for rows: [LibraryItem], scope: UUID) {
        guard !Task.isCancelled, !data.isEmpty, data.count <= min(maxImage, limit) else { return }
        let ids = Set(rows.compactMap(\.diskImageID))
        guard !ids.isEmpty else { return }
        let dir = folder(scope)
        do {
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            options.insert(.completeFileProtection)
            #endif
            for id in ids { try data.write(to: dir.appendingPathComponent(id), options: options) }
            // Count rewrites conservatively and measure only at startup or near the cap.
            let estimate = (usage[scope] ?? limit) + ids.count * data.count
            if estimate > limit { usage[scope] = try trim(dir) }
            else { usage[scope] = estimate }
        } catch {
            usage[scope] = nil
            // Cache misses and low disk space must never block live artwork.
        }
    }

    private func trim(_ dir: URL) throws -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))
        var total = 0
        var entries = [(url: URL, bytes: Int, date: Date)]()
        for url in urls {
            guard let info = try? url.resourceValues(forKeys: keys), let size = info.fileSize else { continue }
            total += size
            entries.append((url, size, info.contentModificationDate ?? .distantPast))
        }
        guard total > limit else { return total }
        // Leave room for another screen of covers before scanning again.
        let target = limit - limit / 8
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= target || total == entry.bytes && total <= limit { break }
            try files.removeItem(at: entry.url)
            total -= entry.bytes
        }
        return total
    }
}
