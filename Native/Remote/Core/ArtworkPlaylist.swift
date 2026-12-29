import Foundation

// Only accept Apple's editorial video hosts, including for relative playlist
// entries. Select one self-contained video, never stitch or decrypt segments.
enum ArtworkPlaylist {
    enum Shape: String, Sendable { case tall = "3:4", square = "1:1" }

    struct Request: Hashable, Sendable {
        let source: URL
        let shapes: Set<Shape>
    }

    // motionURL is portrait-first. With a square-only album both helper fields
    // point at the same video. Older helpers supplied just one untyped URL.
    static func lockScreenRequests(primary: URL?, square: URL?, supported: Set<Shape>) -> [Request] {
        guard !supported.isEmpty else { return [] }
        guard let square else {
            guard let primary else { return [] }
            return [Request(source: primary, shapes: supported)]
        }
        var requests: [Request] = []
        if supported.contains(.square) {
            requests.append(Request(source: square, shapes: [.square]))
        }
        if let primary, primary != square, supported.contains(.tall) {
            requests.append(Request(source: primary, shapes: [.tall]))
        }
        return requests
    }

    static func url(_ raw: String, base: URL? = nil) -> URL? {
        guard raw.utf8.count <= 4096, !raw.contains("\\"),
              let link = URL(string: raw, relativeTo: base)?.absoluteURL,
              link.scheme == "https", let host = link.host?.lowercased(),
              link.user == nil, link.password == nil, link.port == nil, link.fragment == nil,
              [".itunes.apple.com", ".music.apple.com", ".mzstatic.com"].contains(where: { host.hasSuffix($0) }),
              ["m3u8", "mp4", "mov"].contains(link.pathExtension.lowercased()) else { return nil }
        return link
    }

    static func shape(width: Int, height: Int) -> Shape? {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { return nil }
        if width == height { return .square }
        if width * 4 == height * 3 { return .tall }
        return nil
    }

    static func select(_ text: String, base: URL, tall: Bool, square: Bool) -> URL? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.first == "#EXTM3U", text.utf8.count < 256_000,
              !text.contains("#EXT-X-KEY:"), !text.contains("#EXT-X-SESSION-KEY:") else { return nil }
        if lines.contains("#EXT-X-ENDLIST") {
            guard let map = lines.first(where: { $0.hasPrefix("#EXT-X-MAP:") }),
                  let raw = map.components(separatedBy: "URI=\"").dropFirst().first?.split(separator: "\"").first,
                  let file = url(String(raw), base: base), file.pathExtension.lowercased() == "mp4" else { return nil }
            let segments = lines.filter { !$0.hasPrefix("#") }
            guard !segments.isEmpty, segments.allSatisfy({ url($0, base: base) == file }) else { return nil }
            return file
        }

        var best: (Int, URL)?
        for (line, path) in zip(lines, lines.dropFirst()) {
            guard line.hasPrefix("#EXT-X-STREAM-INF:"), !line.contains("AUDIO="),
                  !line.contains("mp4a"), !path.hasPrefix("#"),
                  let size = line.components(separatedBy: "RESOLUTION=").dropFirst().first?.split(separator: ",").first,
                  let link = url(path, base: base) else { continue }
            let parts = size.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]),
                  let format = shape(width: w, height: h), format == .tall ? tall : square else { continue }
            let score = abs(w - 720) + (line.contains("avc1") ? 0 : 25)
            if score < (best?.0 ?? Int.max) { best = (score, link) }
        }
        return best?.1
    }
}
