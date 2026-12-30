import SwiftUI
import ImageIO
import CoreImage

// The bridge supplies only the image bytes. Sampling never needs a second request.
struct CoverArt: @unchecked Sendable {
    let image: UIImage
    let palette: [Color]
    let wash: UIImage?
    let edge: Color?
    let id = UUID()

    static func thumbnail(_ data: Data) -> UIImage? {
        raster(data, size: 320).map { UIImage(cgImage: $0) }
    }

    private static func raster(_ data: Data, size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return raster
    }

    static func decode(_ data: Data) -> CoverArt? {
        guard let raster = raster(data, size: 768) else { return nil }
        let colors = sample(raster)
        return CoverArt(image: UIImage(cgImage: raster), palette: colors.palette, wash: backdrop(raster), edge: colors.edge)
    }

    static func collection(_ image: UIImage) -> CoverArt? {
        guard let raster = image.cgImage else { return nil }
        let colors = sample(raster)
        return CoverArt(image: image, palette: colors.palette, wash: backdrop(raster), edge: colors.edge)
    }

    // One small, edge-extended blur per decoded album. Never run a full-size
    // blur of the animated mesh on every frame of an interactive transition.
    private static let renderer = CIContext(options: [.cacheIntermediates: false])
    private static func backdrop(_ raster: CGImage) -> UIImage? {
        backdrop(CIImage(cgImage: raster))
    }

    static func backdrop(_ source: CIImage) -> UIImage? {
        guard source.extent.width > 0, source.extent.height > 0 else { return nil }
        let scale = 80 / max(1, source.extent.width)
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 9)
        return renderer.createCGImage(blurred, from: small.extent).map { UIImage(cgImage: $0) }
    }

    private static func sample(_ image: CGImage) -> (palette: [Color], edge: Color?) {
        typealias RGB = SIMD3<Double>
        let side = 36
        var buffer = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return ([], nil) }
        let pixels = stride(from: 0, to: buffer.count, by: 4).map { i in
            RGB(Double(buffer[i]), Double(buffer[i + 1]), Double(buffer[i + 2])) / 255
        }
        func distance(_ a: RGB, _ b: RGB) -> Double {
            let d = a - b
            return (d * d).sum()
        }
        // Seed by colour distance, then keep the dominant shades and a vivid accent.
        var centres = [pixels.reduce(RGB.zero, +) / Double(pixels.count)]
        for _ in 1..<5 {
            let scores = pixels.map { pixel in centres.map { distance(pixel, $0) }.min() ?? 0 }
            let index = scores.indices.max { scores[$0] < scores[$1] } ?? 0
            centres.append(pixels[index])
        }
        var weights = [Int]()
        for _ in 0..<5 {
            var sums = [RGB](repeating: .zero, count: 5)
            weights = [Int](repeating: 0, count: 5)
            for pixel in pixels {
                let i = centres.indices.min { distance(centres[$0], pixel) < distance(centres[$1], pixel) } ?? 0
                sums[i] += pixel
                weights[i] += 1
            }
            for i in centres.indices where weights[i] > 0 { centres[i] = sums[i] / Double(weights[i]) }
        }
        let order = centres.indices.sorted { weights[$0] > weights[$1] }
        let accent = order.filter { weights[$0] > 12 }.max {
            centres[$0].max() - centres[$0].min() < centres[$1].max() - centres[$1].min()
        } ?? order[0]
        func shade(_ i: Int, _ strength: Double) -> Color {
            let raw = centres[i]
            let grey = RGB(repeating: raw.sum() / 3)
            let rich = raw + (raw - grey) * 0.24
            let rgb = rich * min(1.45, strength / max(0.15, rich.max()))
            return Color(red: max(0.035, rgb.x), green: max(0.035, rgb.y), blue: max(0.04, rgb.z))
        }
        let a = order[0], b = order[1], c = order[2]
        // A subject in the centre often has a different hue from the space
        // around it. Continue the most common border colour under the player.
        var border = [Int](repeating: 0, count: centres.count)
        for (index, pixel) in pixels.enumerated() {
            let x = index % side, y = index / side
            guard min(x, side - 1 - x, y, side - 1 - y) < 4 else { continue }
            let nearest = centres.indices.min { distance(centres[$0], pixel) < distance(centres[$1], pixel) } ?? a
            border[nearest] += 1
        }
        let rim = centres[border.indices.max { border[$0] < border[$1] } ?? a]
        let tint = rim * min(1.12, 0.68 / max(0.01, rim.max()))
        let edge = Color(red: tint.x, green: tint.y, blue: tint.z)
        return ([shade(a,0.58), shade(b,0.72), shade(accent,0.88), shade(a,0.55),
                shade(accent,0.86), shade(a,0.74), shade(c,0.70), shade(b,0.72),
                shade(b,0.64), shade(accent,0.65), shade(a,0.44), shade(accent,0.69),
                shade(a,0.33), shade(c,0.36), shade(b,0.48), shade(a,0.36)], edge)
    }
}

struct ArtworkMesh: View {
    let cover: CoverArt?
    let meter: MusicEnvelope
    let playing: Bool
    let visible: Bool
    let shade: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private var moving: Bool { visible && playing && !reduce && !opaque && cover != nil }

    var body: some View {
        ZStack {
            Color(white: 0.075)
            if let cover, cover.palette.count == 16, !opaque {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { _ in
                    let now = ProcessInfo.processInfo.systemUptime
                    let strength = moving ? meter.strength(at: now) : 0
                    field(cover.palette, reduce ? 0 : meter.phase, strength)
                        .id(cover.id)
                        .transition(.opacity)
                }
                LinearGradient(colors: [.black.opacity(shade), .black.opacity(0.46 + shade * 0.4)],
                               startPoint: .top, endPoint: .bottom)
                if contrast == .increased { Color.black.opacity(0.3) }
            }
        }
        .animation(reduce ? nil : .easeInOut(duration: 0.95), value: cover?.id)
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    // Move the sampled light across the exposed edges as well as the mesh
    // vertices behind the sleeve. The shadow gives monochrome art motion too.
    private func field(_ palette: [Color], _ t: Double, _ strength: Double) -> some View {
        let x = CGFloat(0.50 + (0.40 + strength * 0.09) * cos(t * 0.77))
        let y = CGFloat(0.40 + (0.29 + strength * 0.07) * sin(t * 0.84))
        let edge = CGFloat(0.50 + 0.48 * sin(t * 0.61))
        let swell = CGFloat(0.42 + 0.27 * strength)
        let points = grid(Float(t), Float(strength))
        return GeometryReader { bounds in
            let radius = max(bounds.size.width, bounds.size.height) * swell
            ZStack {
                MeshGradient(width: 4, height: 4, points: points, colors: palette)
                RadialGradient(colors: [palette[2], palette[2].opacity(0.45), palette[2].opacity(0)],
                               center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: radius)
                    .blendMode(.screen).opacity(0.34 + 0.46 * strength)
                RadialGradient(colors: [palette[1], palette[1].opacity(0)],
                               center: UnitPoint(x: 1 - x, y: 0.92 - y), startRadius: 0, endRadius: radius)
                    .opacity(0.62 + 0.26 * strength)
                RadialGradient(colors: [.black.opacity(0.53 - 0.17 * strength), .clear],
                               center: UnitPoint(x: edge, y: 0.48), startRadius: 0, endRadius: radius)
            }
            .compositingGroup()
        }
    }

    private func grid(_ t: Float, _ strength: Float) -> [SIMD2<Float>] {
        let depth: Float = 0.075 + 0.075 * strength
        let a = depth * sin(t * 0.94), b = depth * cos(t * 0.71)
        let c = depth * sin(t * 0.81 + 2), d = depth * cos(t * 1.01)
        return [[0,0], [0.33+c,0], [0.67-a,0], [1,0],
                [0,0.33+d], [0.33+a,0.33+b], [0.67+c,0.33-d], [1,0.33-b],
                [0,0.67-c], [0.33-b,0.67+c], [0.67+d,0.67-a], [1,0.67+a],
                [0,1], [0.33+d,1], [0.67+b,1], [1,1]]
    }
}

struct Sleeve: View {
    let image: UIImage?
    var radius: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack {
            Color(white: 0.16)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note").resizable().scaledToFit()
                    .scaleEffect(0.38)
                    .foregroundStyle(.white.opacity(0.32))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: radius))
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.12), lineWidth: 0.7) }
        .animation(reduce ? nil : .easeInOut(duration: 0.38), value: image.map { ObjectIdentifier($0) })
        .accessibilityHidden(true)
    }
}
