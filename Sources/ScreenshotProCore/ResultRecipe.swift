import CoreGraphics
import Foundation

/// What the floating result card does to a capture before it is copied, saved or dragged out.
/// Every change re-renders from the original pixels, so steps never stack up their losses.
public struct ResultRecipe: Equatable, Sendable {
    /// Area to keep, in original pixels with a top-left origin. Nil keeps everything.
    public var crop: CGRect?
    /// Exact pixel size after cropping (a size preset in the crop window). Nil keeps the size.
    public var outputSize: CGSize?
    /// Scale factor applied last, 0.1...1.
    public var downscale: Double
    public var level: OptimizationLevel
    public var format: ImageFormat
    /// Quality for lossy formats when set; otherwise it follows `level`.
    public var quality: Int?

    public init(crop: CGRect? = nil, outputSize: CGSize? = nil, downscale: Double = 1,
                level: OptimizationLevel = .smart, format: ImageFormat = .png, quality: Int? = nil) {
        self.crop = crop
        self.outputSize = outputSize
        self.downscale = downscale
        self.level = level
        self.format = format
        self.quality = quality
    }

    /// The untouched original: full size, plain encoding.
    public static func original(format: ImageFormat = .png) -> ResultRecipe {
        ResultRecipe(level: .off, format: format)
    }

    /// Quality used for lossy formats. `base` is the user's JPEG quality setting.
    public func lossyQuality(base: Int) -> Int {
        if let quality { return min(max(quality, 1), 100) }
        switch level {
        case .off: return base
        case .lossless: return max(base, 92)
        case .smart: return min(base, 80)
        case .maximum: return min(base, 62)
        }
    }
}

/// One rendered version of a result.
public struct RenderedResult: @unchecked Sendable {
    public var data: Data
    public var image: CGImage
    /// Pixels per point of `image`, written as DPI.
    public var scale: CGFloat
    public var recipe: ResultRecipe

    public var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }
}

/// Renders recipes. Pure and thread-safe: call it off the main thread.
public enum ResultRenderer {
    /// Formats the result card can convert between (the ones ImageIO can write that suit screenshots).
    public static let formats: [ImageFormat] = [.jpg, .avif, .heic, .png]

    /// The pixels a recipe produces, and their scale.
    public static func pixels(_ original: CGImage, scale: CGFloat, recipe: ResultRecipe) -> (CGImage, CGFloat) {
        var image = original
        var scale = scale
        if let crop = recipe.crop {
            let bounds = CGRect(x: 0, y: 0, width: original.width, height: original.height)
            let rect = crop.integral.intersection(bounds)
            if rect.width >= 1, rect.height >= 1, rect != bounds, let cropped = original.cropping(to: rect) {
                image = cropped
            }
        }
        if let size = recipe.outputSize, size.width >= 1, size.height >= 1,
           Int(size.width) != image.width || Int(size.height) != image.height {
            image = resampled(image, to: size) ?? image
            scale = 1
        }
        let factor = min(max(recipe.downscale, 0.05), 1)
        if factor < 0.999 {
            let size = scaledSize(CGSize(width: image.width, height: image.height), by: factor)
            image = resampled(image, to: size) ?? image
            scale = max(scale * factor, 1)
        }
        return (image, scale)
    }

    /// Pixel size a recipe produces, without rendering.
    public static func pixelSize(of original: CGImage, recipe: ResultRecipe) -> CGSize {
        var size = CGSize(width: original.width, height: original.height)
        if let crop = recipe.crop {
            let rect = crop.integral.intersection(CGRect(origin: .zero, size: size))
            if rect.width >= 1, rect.height >= 1 { size = rect.size }
        }
        if let out = recipe.outputSize, out.width >= 1, out.height >= 1 { size = out }
        let factor = min(max(recipe.downscale, 0.05), 1)
        return factor < 0.999 ? scaledSize(size, by: factor) : size
    }

    public static func scaledSize(_ size: CGSize, by factor: Double) -> CGSize {
        CGSize(width: max(1, (size.width * factor).rounded()), height: max(1, (size.height * factor).rounded()))
    }

    /// Renders and encodes a recipe.
    public static func render(_ original: CGImage, scale: CGFloat, recipe: ResultRecipe,
                              baseQuality: Int) throws -> RenderedResult {
        let (image, outScale) = pixels(original, scale: scale, recipe: recipe)
        let data = try ImageEncoder.data(for: image, format: recipe.format,
                                         quality: recipe.lossyQuality(base: baseQuality),
                                         scale: outScale, optimization: recipe.level)
        return RenderedResult(data: data, image: image, scale: outScale, recipe: recipe)
    }

    /// Finds a version of `recipe` that fits in `target` bytes: stronger compression first, then
    /// smaller pixels. Returns the best attempt even when nothing fits (the smallest one).
    /// `isCancelled` is polled between attempts.
    public static func fit(_ original: CGImage, scale: CGFloat, recipe: ResultRecipe, under target: Int,
                           baseQuality: Int, isCancelled: () -> Bool = { false }) throws -> RenderedResult {
        var best: RenderedResult?
        func consider(_ r: RenderedResult) -> Bool {
            if best == nil || r.data.count < best!.data.count { best = r }
            return r.data.count <= target
        }

        // 1. Compression only, at the current size.
        var compression: [ResultRecipe] = []
        if recipe.format.supportsQuality {
            let start = recipe.lossyQuality(base: baseQuality)
            for q in [start, 72, 58, 45] where q <= start {
                var r = recipe
                r.quality = q
                if !compression.contains(r) { compression.append(r) }
            }
        } else {
            for level in [recipe.level, .smart, .maximum] where level.rank >= recipe.level.rank {
                var r = recipe
                r.level = level
                if !compression.contains(r) { compression.append(r) }
            }
        }
        for (i, r) in compression.enumerated() {
            if isCancelled() { break }
            // Far over the target: skip the gentler steps in between and go straight to the strongest.
            if i > 0, i < compression.count - 1, let current = best, current.data.count > target * 2 { continue }
            if consider(try render(original, scale: scale, recipe: r, baseQuality: baseQuality)) { return best! }
        }

        // 2. Strongest compression, fewer pixels.
        var r = compression.last ?? recipe
        for _ in 0..<6 {
            guard !isCancelled(), let current = best else { break }
            let ratio = Double(target) / Double(max(current.data.count, 1))
            let step = max(0.25, min(0.95, ratio.squareRoot() * 0.92))
            r.downscale = max(0.05, r.downscale * step)
            if consider(try render(original, scale: scale, recipe: r, baseQuality: baseQuality)) { return best! }
            if r.downscale <= 0.05 { break }
        }
        guard let best else { return try render(original, scale: scale, recipe: recipe, baseQuality: baseQuality) }
        return best
    }

    /// High quality resample to an exact pixel size.
    public static func resampled(_ image: CGImage, to size: CGSize) -> CGImage? {
        let w = max(1, Int(size.width.rounded())), h = max(1, Int(size.height.rounded()))
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

extension OptimizationLevel {
    /// Order from weakest to strongest.
    public var rank: Int {
        switch self {
        case .off: return 0
        case .lossless: return 1
        case .smart: return 2
        case .maximum: return 3
        }
    }
}

/// Magnetic stops for the result card's sliders.
public enum SliderSnap {
    /// `value` pulled onto the nearest stop within `distance`, otherwise unchanged.
    public static func snap(_ value: Double, to stops: [Double], within distance: Double) -> Double {
        guard let nearest = stops.min(by: { abs($0 - value) < abs($1 - value) }),
              abs(nearest - value) <= distance else { return value }
        return nearest
    }

    /// Downscale factors the slider sticks to.
    public static let downscaleStops: [Double] = [1, 0.75, 0.5, 0.25, 0.1]

    /// "Fit under" sizes, in bytes.
    public static let sizeStops: [Int] = [100_000, 250_000, 500_000, 1_000_000, 2_000_000, 5_000_000,
                                          8_000_000, 10_000_000, 25_000_000]

    /// Range of the "fit under" slider for a file of `bytes`: from just under it down to the
    /// smallest sensible target.
    public static func fitRange(for bytes: Int) -> ClosedRange<Double> {
        let upper = Double(bytes) * 0.97
        let lower = min(upper, max(30_000, Double(bytes) / 200))
        return lower...upper
    }

    /// Slider position 0...1 (0 = the smallest target) to bytes, on a log scale.
    public static func bytes(at position: Double, range: ClosedRange<Double>) -> Int {
        let lo = log(range.lowerBound), hi = log(range.upperBound)
        return Int(exp(lo + (hi - lo) * min(max(position, 0), 1)))
    }

    public static func position(of bytes: Double, range: ClosedRange<Double>) -> Double {
        let lo = log(range.lowerBound), hi = log(range.upperBound)
        guard hi > lo else { return 1 }
        return min(max((log(bytes) - lo) / (hi - lo), 0), 1)
    }
}

/// Byte counts as the cards show them: "353 KB", "1.2 MB".
public enum ByteText {
    public static func string(_ bytes: Int) -> String {
        if bytes < 1000 { return "\(bytes) B" }
        if bytes < 1_000_000 { return "\(Int((Double(bytes) / 1000).rounded())) KB" }
        let mb = Double(bytes) / 1_000_000
        return mb < 10 ? String(format: "%.1f MB", mb) : "\(Int(mb.rounded())) MB"
    }
}
