import AVFoundation
import MediaPlayer
import UIKit

// Retain one local file per published variant for its lifetime in Now Playing.
final class LockArtwork {
    @MainActor static var supportedShapes: Set<ArtworkPlaylist.Shape> {
        let keys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
        var shapes: Set<ArtworkPlaylist.Shape> = []
        if keys.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) { shapes.insert(.square) }
        if keys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) { shapes.insert(.tall) }
        return shapes
    }

    let shape: ArtworkPlaylist.Shape
    var key: String {
        switch shape {
        case .square: MPNowPlayingInfoProperty1x1AnimatedArtwork
        case .tall: MPNowPlayingInfoProperty3x4AnimatedArtwork
        }
    }
    let value: MPMediaItemAnimatedArtwork
    private let file: URL

    private init(file: URL, preview: UIImage, shape: ArtworkPlaylist.Shape) {
        self.file = file
        self.shape = shape
        value = MPMediaItemAnimatedArtwork(
            artworkID: UUID().uuidString,
            previewImageRequestHandler: { _, complete in complete(preview) },
            videoAssetFileURLRequestHandler: { _, complete in complete(file) }
        )
    }

    deinit { try? FileManager.default.removeItem(at: file) }

    enum Failure: Error {
        case playlist, download, format, unsupported
    }

    static func load(_ request: ArtworkPlaylist.Request) async throws -> LockArtwork {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 18
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        func fetch(_ url: URL, limit: Int) async throws -> Data {
            try Task.checkCancellation()
            guard ArtworkPlaylist.url(url.absoluteString) == url else { throw Failure.playlist }
            let (bytes, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  !bytes.isEmpty, bytes.count <= limit else { throw Failure.download }
            return bytes
        }

        var url = request.source
        let tall = request.shapes.contains(.tall)
        let square = request.shapes.contains(.square)
        for _ in 0..<2 where url.pathExtension.lowercased() == "m3u8" {
            let data = try await fetch(url, limit: 256_000)
            guard let text = String(data: data, encoding: .utf8),
                  let next = ArtworkPlaylist.select(text, base: url, tall: tall, square: square) else {
                throw Failure.playlist
            }
            url = next
        }
        let ext = url.pathExtension.lowercased()
        guard ["mp4","mov"].contains(ext) else { throw Failure.playlist }
        let data = try await fetch(url, limit: 20_000_000)
        try Task.checkCancellation()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sc-art-\(UUID().uuidString).\(ext)")
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: file) } }
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable),
              try await asset.load(.hasProtectedContent) == false,
              try await asset.loadTracks(withMediaType: .audio).isEmpty,
              try await asset.loadTracks(withMediaType: .video).count == 1 else { throw Failure.format }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let frame = try await generator.image(at: .zero).image
        guard let shape = ArtworkPlaylist.shape(width: frame.width, height: frame.height),
              request.shapes.contains(shape) else { throw Failure.unsupported }
        try Task.checkCancellation()
        keep = true
        return LockArtwork(file: file, preview: UIImage(cgImage: frame), shape: shape)
    }
}
