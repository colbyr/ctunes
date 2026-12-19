import SwiftUI
import UIKit

extension UIImage {
    /// What every pixel scores before its vividness is added: lower lets a
    /// smaller vivid patch beat a larger dull area, higher leans toward
    /// whatever covers the most of the sleeve.
    nonisolated static let tintBaseWeight = 0.02


    /// The most common color once the image is shrunk to a thumbnail,
    /// weighted toward saturated pixels so a colorful sleeve's color wins
    /// over its white border, and skipping near-black and near-white unless
    /// nothing else is left. Nil for an image that can't be drawn.
    nonisolated func dominantTint() -> ArtworkTint? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = cgImage,
              let context = CGContext(
                  data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        // 4 bits per channel: 4096 bins, coarse enough that a gradient
        // sky lands in one bin rather than a hundred. Each bin keeps its
        // saturation-weighted score and a plain sum for the mean color.
        struct Bin {
            var score = 0.0
            var count = 0.0
            var sum = (0.0, 0.0, 0.0)
        }
        var bins: [Int: Bin] = [:]
        var extremes: [Int: Bin] = [:]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[offset]) / 255
            let g = Double(pixels[offset + 1]) / 255
            let b = Double(pixels[offset + 2]) / 255
            let high = max(r, g, b)
            let low = min(r, g, b)
            // Chroma rather than HSV saturation: a near-black red has full
            // saturation but reads as dark, not vivid. Squared so a small
            // vivid patch outscores a wide dull one (chroma 0.8 counts ~11×
            // chroma 0.2 per pixel, where saturation alone gave ~2.7×).
            let chroma = high - low
            let key = (Int(r * 15) << 8) | (Int(g * 15) << 4) | Int(b * 15)
            let extreme = high < 0.12 || low > 0.9
            var bin = (extreme ? extremes : bins)[key, default: Bin()]
            bin.score += Self.tintBaseWeight + chroma * chroma
            bin.count += 1
            bin.sum = (bin.sum.0 + r, bin.sum.1 + g, bin.sum.2 + b)
            if extreme { extremes[key] = bin } else { bins[key] = bin }
        }
        let candidates = bins.isEmpty ? extremes : bins
        guard let best = candidates.values.max(by: { $0.score < $1.score }), best.count > 0 else { return nil }
        return ArtworkTint(red: best.sum.0 / best.count, green: best.sum.1 / best.count, blue: best.sum.2 / best.count)
    }
}

extension UIImage {
    /// How many colors a side `colorMap()` reads off the art. Four, not
    /// eight: at eight a sleeve's shapes came through, and stretched to
    /// the height of a phone they were streaks (a figure in the middle of
    /// the cover, a grey column down the screen).
    nonisolated static let mapSide = 4

    /// The art as a grid of `mapSide` by `mapSide` colors, row by row from
    /// the top left: each cell's mean, leaning to its vivid pixels so a
    /// cell of red lettering on grey comes out red and not mud. Nil for an
    /// image that can't be drawn.
    nonisolated func colorMap() -> [ArtworkTint]? {
        let cells = Self.mapSide, block = 8, side = cells * block
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = cgImage,
              let context = CGContext(
                  data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var sums = [(r: Double, g: Double, b: Double, weight: Double)](repeating: (0, 0, 0, 0), count: cells * cells)
        for y in 0..<side {
            for x in 0..<side {
                let offset = (y * side + x) * 4
                let r = Double(pixels[offset]) / 255
                let g = Double(pixels[offset + 1]) / 255
                let b = Double(pixels[offset + 2]) / 255
                let chroma = max(r, g, b) - min(r, g, b)
                let weight = 0.15 + chroma * chroma
                let cell = (y / block) * cells + x / block
                sums[cell] = (sums[cell].r + r * weight, sums[cell].g + g * weight, sums[cell].b + b * weight, sums[cell].weight + weight)
            }
        }
        return sums.map { ArtworkTint(red: $0.r / $0.weight, green: $0.g / $0.weight, blue: $0.b / $0.weight) }
    }
}

/// The parchment gradient washed at the top with the art's color, fading
/// to the plain ground by the foot, with the same color handed down as
/// the page's accent. Fades between tints as the art changes.
///
/// `mapped` washes it with the whole sleeve instead, out of focus: its
/// `colorMap()` as a mesh gradient, so a cover that is blue above and
/// orange below gives a ground that is too. The map is kept on disk as
/// the one color is, which shows in its place for a cover never loaded
/// and is still the accent.
struct ArtworkGround: ViewModifier {
    let url: URL?
    var mapped = false
    /// The wash belongs to the top of a scrolling page and leaves with
    /// it: behind Now Playing's art it is the sleeve's own light, and
    /// still there behind the tenth row of Up Next it was just a color.
    /// Followed here, in a state of the ground's own, so a scroll
    /// redraws the wash and not the page.
    var scrollsAway = false
    @State private var scrolled: CGFloat = 0
    @State private var tint: ArtworkTint?
    @State private var map: [ArtworkTint]?

    private static let fade = LinearGradient(
        stops: [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.6), location: 0.5),
            .init(color: .clear, location: 1),
        ],
        startPoint: .top, endPoint: .bottom
    )
    private static let meshPoints: [SIMD2<Float>] = {
        let last = Float(UIImage.mapSide - 1)
        return (0..<UIImage.mapSide).flatMap { y in (0..<UIImage.mapSide).map { x in SIMD2(Float(x) / last, Float(y) / last) } }
    }()

    func body(content: Content) -> some View {
        // A known tint is read straight from the cache so the first frame
        // is already the cover's color; the state only carries one that
        // had to be computed, or the last one while the next is.
        let shown = url.flatMap { ImageLoader.shared.cachedTint(for: $0) } ?? tint
        let shownMap = mapped ? url.flatMap { ImageLoader.shared.cachedMap(for: $0) } ?? map : nil
        content
            .environment(\.artworkAccent, shown?.accent)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Pulled down past the top it stays put.
                scrollsAway ? max(0, geometry.contentOffset.y + geometry.contentInsets.top) : 0
            } action: { _, offset in
                scrolled = offset
            }
            .background {
                ZStack {
                    ParchmentBackground()
                    Group {
                    if let shownMap, shownMap.count == Self.meshPoints.count {
                        MeshGradient(
                            width: UIImage.mapSide, height: UIImage.mapSide,
                            points: Self.meshPoints, colors: shownMap.map(\.mapWash)
                        )
                        .mask(Self.fade)
                        .ignoresSafeArea()
                        .transition(.opacity)
                    } else if let shown {
                        LinearGradient(
                            stops: [
                                .init(color: shown.wash, location: 0),
                                .init(color: shown.wash.opacity(0.6), location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        .ignoresSafeArea()
                        .transition(.opacity)
                    }
                    }
                    .offset(y: -scrolled)
                }
                .animation(.easeInOut(duration: 0.6), value: shown)
                .animation(.easeInOut(duration: 0.6), value: shownMap)
            }
            .task(id: url) {
                guard let url else { tint = nil; map = nil; return }
                // Keep the old wash while the next one is computed: a track
                // change within an album shouldn't blink to white.
                if ImageLoader.shared.cachedTint(for: url) == nil {
                    let next = await ImageLoader.shared.tint(for: url)
                    if !Task.isCancelled { tint = next }
                }
                if mapped, ImageLoader.shared.cachedMap(for: url) == nil {
                    let next = await ImageLoader.shared.map(for: url)
                    if !Task.isCancelled { map = next }
                }
            }
    }
}
