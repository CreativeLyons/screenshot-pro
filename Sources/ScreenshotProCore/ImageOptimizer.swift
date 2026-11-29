import CoreGraphics
import Foundation
import zlib

/// How hard to squeeze an image before it reaches the clipboard or a file. The same ideas as
/// image optimizers such as Clop (palette quantization like pngquant, filter and deflate tuning
/// like oxipng), written in Swift on top of the system zlib, so nothing extra ships with the app.
public enum OptimizationLevel: String, Codable, CaseIterable, Sendable {
    /// Plain ImageIO output.
    case off
    /// Smaller files with every pixel unchanged.
    case lossless
    /// Up to 256 colors when the result still looks the same, else lossless.
    case smart
    /// Up to 256 colors with a lower quality floor.
    case maximum

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .lossless: return "Lossless"
        case .smart: return "Smart"
        case .maximum: return "Maximum"
        }
    }

    public var summary: String {
        switch self {
        case .off: return "Standard PNG, no extra work."
        case .lossless: return "Every pixel kept exactly, a little smaller."
        case .smart: return "Often half the size or less. Falls back to lossless when the change would show."
        case .maximum: return "Smallest files. Gradients and photos may show slight banding."
        }
    }

    /// Lowest PSNR (dB) a palette version may have before it is rejected; nil for no palette.
    var minimumPSNR: Double? {
        switch self {
        case .off, .lossless: return nil
        case .smart: return 38
        case .maximum: return 31
        }
    }
}

/// The encoded bytes, and the size plain ImageIO would have produced when it was measured.
public struct EncodedImage: Sendable {
    public var data: Data
    public var baselineBytes: Int?

    /// Percent saved against plain ImageIO, when known and positive.
    public var savedPercent: Int? {
        guard let base = baselineBytes, base > 0, data.count < base else { return nil }
        let saved = Int((Double(base - data.count) / Double(base) * 100).rounded())
        return saved > 0 ? saved : nil
    }
}

/// Writes PNGs smaller than ImageIO does. Never returns a file larger than `baseline`.
public enum PNGOptimizer {
    /// Optimizes `image`; `baseline` is the ImageIO PNG to beat. Returns nil when the image is
    /// not 8-bit RGB(A) or nothing smaller was found.
    public static func optimize(_ image: CGImage, level: OptimizationLevel, scale: CGFloat,
                                baseline: Data) -> Data? {
        guard level != .off, image.bitsPerComponent <= 8,
              let bitmap = Bitmap(image) else { return nil }
        let meta = Metadata(image: image, scale: scale)
        var best = baseline

        let unique = bitmap.uniqueColors(limit: 256)
        let lossless: Data?
        if let unique {
            lossless = encodeExactPalette(bitmap, colors: unique, meta: meta)
        } else {
            lossless = encodeTruecolor(bitmap, meta: meta)
        }
        if let lossless, lossless.count < best.count { best = lossless }

        if unique == nil, let minimum = level.minimumPSNR,
           let lossy = Quantizer.quantize(bitmap, maxColors: 256),
           lossy.psnr >= minimum {
            let data = encodePalette(width: bitmap.width, height: bitmap.height, indices: lossy.indices,
                                     palette: lossy.palette, meta: meta)
            // Worth a palette only when it saves a real amount over lossless.
            if Double(data.count) < Double(best.count) * 0.9 { best = data }
        }
        return best.count < baseline.count ? best : nil
    }

    // MARK: Encoding

    static func encodeTruecolor(_ bitmap: Bitmap, meta: Metadata) -> Data? {
        let channels = bitmap.isOpaque ? 3 : 4
        let w = bitmap.width, h = bitmap.height
        let rowBytes = w * channels
        var raw = [UInt8](repeating: 0, count: rowBytes * h)
        bitmap.pixels.withUnsafeBufferPointer { src in
            raw.withUnsafeMutableBufferPointer { dst in
                if channels == 4 {
                    _ = dst.initialize(from: src)
                } else {
                    var o = 0
                    for i in stride(from: 0, to: src.count, by: 4) {
                        dst[o] = src[i]; dst[o + 1] = src[i + 1]; dst[o + 2] = src[i + 2]
                        o += 3
                    }
                }
            }
        }
        let filtered = Filters.adaptive(raw, rowBytes: rowBytes, height: h, bpp: channels)
        guard let idat = Deflate.compress(filtered) else { return nil }
        var png = PNGWriter(width: w, height: h, bitDepth: 8, colorType: channels == 4 ? 6 : 2, meta: meta)
        png.idat(idat)
        return png.finish()
    }

    /// Lossless palette for images with 256 colors or fewer.
    static func encodeExactPalette(_ bitmap: Bitmap, colors: [UInt32], meta: Metadata) -> Data? {
        // Transparent entries first so tRNS stays short.
        let sorted = colors.sorted { ($0 & 0xFF) < ($1 & 0xFF) }
        var lookup = [UInt32: UInt8](minimumCapacity: sorted.count)
        for (i, c) in sorted.enumerated() { lookup[c] = UInt8(i) }
        let count = bitmap.width * bitmap.height
        var indices = [UInt8](repeating: 0, count: count)
        bitmap.pixels.withUnsafeBufferPointer { p in
            var last: UInt32 = 0xFFFF_FFFF, lastIndex: UInt8 = 0
            for i in 0..<count {
                let c = Bitmap.key(p, i * 4)
                if c != last { last = c; lastIndex = lookup[c] ?? 0 }
                indices[i] = lastIndex
            }
        }
        let palette = sorted.map { c in
            [UInt8(c >> 24), UInt8((c >> 16) & 0xFF), UInt8((c >> 8) & 0xFF), UInt8(c & 0xFF)]
        }
        return encodePalette(width: bitmap.width, height: bitmap.height, indices: indices,
                             palette: palette, meta: meta)
    }

    /// An indexed PNG at the smallest bit depth that fits. `palette` entries are RGBA, sorted
    /// with any translucent entries first.
    static func encodePalette(width: Int, height: Int, indices: [UInt8], palette: [[UInt8]],
                              meta: Metadata) -> Data {
        let n = palette.count
        let depth = n <= 2 ? 1 : n <= 4 ? 2 : n <= 16 ? 4 : 8
        let perByte = 8 / depth
        let rowBytes = (width + perByte - 1) / perByte
        var raw = [UInt8](repeating: 0, count: (rowBytes + 1) * height)
        indices.withUnsafeBufferPointer { src in
            raw.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let base = y * (rowBytes + 1) + 1 // filter byte 0 (none) first
                    let row = y * width
                    if depth == 8 {
                        for x in 0..<width { dst[base + x] = src[row + x] }
                    } else {
                        for x in 0..<width {
                            let shift = 8 - depth * (x % perByte + 1)
                            dst[base + x / perByte] |= src[row + x] << UInt8(shift)
                        }
                    }
                }
            }
        }
        var png = PNGWriter(width: width, height: height, bitDepth: depth, colorType: 3, meta: meta)
        png.chunk("PLTE", palette.flatMap { $0.prefix(3) })
        let alphas = palette.map { $0[3] }
        if let lastTranslucent = alphas.lastIndex(where: { $0 < 255 }) {
            png.chunk("tRNS", Array(alphas[...lastTranslucent]))
        }
        png.idat(Deflate.compress(raw) ?? [])
        return png.finish()
    }
}

// MARK: - Pixels

/// 8-bit straight (not premultiplied) RGBA pixels in the image's own color space.
struct Bitmap {
    let width: Int
    let height: Int
    var pixels: [UInt8]
    let isOpaque: Bool

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        guard width > 0, height > 0, width * height < 200_000_000 else { return nil }
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var opaque = true
        buffer.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                let a = p[i + 3]
                if a == 255 { continue }
                opaque = false
                if a == 0 { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; continue }
                let a32 = UInt32(a)
                for c in 0..<3 {
                    p[i + c] = UInt8(min(255, (UInt32(p[i + c]) * 255 + a32 / 2) / a32))
                }
            }
        }
        pixels = buffer
        isOpaque = opaque
    }

    @inline(__always)
    static func key(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> UInt32 {
        UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3])
    }

    /// Every distinct RGBA color, or nil once there are more than `limit`.
    func uniqueColors(limit: Int) -> [UInt32]? {
        var seen = Set<UInt32>(minimumCapacity: limit * 2)
        return pixels.withUnsafeBufferPointer { p -> [UInt32]? in
            var last: UInt32 = 0xFFFF_FFFF
            for i in stride(from: 0, to: p.count, by: 4) {
                let c = Bitmap.key(p, i)
                if c == last { continue }
                last = c
                if seen.insert(c).inserted, seen.count > limit { return nil }
            }
            return Array(seen)
        }
    }
}

// MARK: - Quantizer (median cut + k-means + edge-aware dithering)

enum Quantizer {
    struct Result {
        var indices: [UInt8]
        var palette: [[UInt8]]
        var psnr: Double
    }

    /// Perceptual channel weights (green matters most, blue least).
    static let weights = SIMD4<Float>(0.6, 1.0, 0.45, 0.9)

    static func quantize(_ bitmap: Bitmap, maxColors: Int) -> Result? {
        let points = histogram(bitmap)
        guard points.colors.count > 1 else { return nil }
        var palette = medianCut(points, maxColors: maxColors)
        refine(&palette, points: points, iterations: 4)
        return remap(bitmap, palette: palette)
    }

    struct Points {
        var colors: [SIMD4<Float>] = []
        var weights: [Float] = []
    }

    /// Buckets pixels by their top bits and returns each bucket's mean color and pixel count.
    static func histogram(_ bitmap: Bitmap) -> Points {
        let size = 1 << 18
        var sums = [UInt64](repeating: 0, count: size * 4)
        var counts = [UInt32](repeating: 0, count: size)
        let opaque = bitmap.isOpaque
        bitmap.pixels.withUnsafeBufferPointer { p in
            sums.withUnsafeMutableBufferPointer { s in
                counts.withUnsafeMutableBufferPointer { n in
                    for i in stride(from: 0, to: p.count, by: 4) {
                        let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2]), a = Int(p[i + 3])
                        let k = opaque ? (r >> 2) << 12 | (g >> 2) << 6 | (b >> 2)
                            : (r >> 3) << 13 | (g >> 3) << 8 | (b >> 3) << 3 | (a >> 5)
                        n[k] &+= 1
                        s[k * 4] &+= UInt64(r); s[k * 4 + 1] &+= UInt64(g)
                        s[k * 4 + 2] &+= UInt64(b); s[k * 4 + 3] &+= UInt64(a)
                    }
                }
            }
        }
        var points = Points()
        for k in 0..<size where counts[k] > 0 {
            let n = Float(counts[k])
            let mean = SIMD4<Float>(Float(sums[k * 4]), Float(sums[k * 4 + 1]),
                                    Float(sums[k * 4 + 2]), Float(sums[k * 4 + 3])) / n
            points.colors.append(mean * weights)
            points.weights.append(n)
        }
        return points
    }

    /// Splits the box with the largest weighted error at its weighted median until there are
    /// `maxColors` boxes. Colors are in weighted space.
    static func medianCut(_ points: Points, maxColors: Int) -> [SIMD4<Float>] {
        struct Box { var range: Range<Int>; var mean: SIMD4<Float>; var error: Float; var axis: Int }
        var order = Array(points.colors.indices)

        func makeBox(_ range: Range<Int>) -> Box {
            var sum = SIMD4<Float>(repeating: 0), total: Float = 0
            for i in range { let j = order[i]; sum += points.colors[j] * points.weights[j]; total += points.weights[j] }
            let mean = sum / max(total, 1)
            var variance = SIMD4<Float>(repeating: 0)
            for i in range {
                let j = order[i]; let d = points.colors[j] - mean
                variance += d * d * points.weights[j]
            }
            var axis = 0
            for c in 1..<4 where variance[c] > variance[axis] { axis = c }
            let error = range.count > 1 ? variance.sum() : 0
            return Box(range: range, mean: mean, error: error, axis: axis)
        }

        var boxes = [makeBox(0..<order.count)]
        while boxes.count < maxColors {
            guard let pick = boxes.indices.max(by: { boxes[$0].error < boxes[$1].error }),
                  boxes[pick].error > 0 else { break }
            let box = boxes[pick]
            let axis = box.axis
            order[box.range].sort { points.colors[$0][axis] < points.colors[$1][axis] }
            var half: Float = 0
            for i in box.range { half += points.weights[order[i]] }
            half /= 2
            var acc: Float = 0, split = box.range.lowerBound + 1
            for i in box.range {
                acc += points.weights[order[i]]
                if acc >= half { split = i + 1; break }
            }
            split = min(max(split, box.range.lowerBound + 1), box.range.upperBound - 1)
            boxes[pick] = makeBox(box.range.lowerBound..<split)
            boxes.append(makeBox(split..<box.range.upperBound))
        }
        return boxes.map(\.mean)
    }

    /// A few rounds of weighted k-means over the histogram points.
    static func refine(_ palette: inout [SIMD4<Float>], points: Points, iterations: Int) {
        for _ in 0..<iterations {
            var sums = [SIMD4<Float>](repeating: .zero, count: palette.count)
            var totals = [Float](repeating: 0, count: palette.count)
            for (j, c) in points.colors.enumerated() {
                let i = nearest(c, in: palette)
                sums[i] += c * points.weights[j]
                totals[i] += points.weights[j]
            }
            for i in palette.indices where totals[i] > 0 { palette[i] = sums[i] / totals[i] }
        }
    }

    @inline(__always)
    static func nearest(_ c: SIMD4<Float>, in palette: [SIMD4<Float>]) -> Int {
        var best = 0, bestDistance = Float.greatestFiniteMagnitude
        for i in palette.indices {
            let d = palette[i] - c
            let dist = (d * d).sum()
            if dist < bestDistance { bestDistance = dist; best = i }
        }
        return best
    }

    /// Maps every pixel to the palette with Floyd-Steinberg dithering that switches off at edges
    /// (text and UI lines stay crisp), and measures the result's PSNR against the original.
    static func remap(_ bitmap: Bitmap, palette weighted: [SIMD4<Float>]) -> Result {
        let w = bitmap.width, h = bitmap.height
        // Real colors, rounded, with translucent entries first.
        var real = weighted.map { c -> SIMD4<Float> in
            let v = (c / weights).rounded(.toNearestOrAwayFromZero)
            return v.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
        }
        if bitmap.isOpaque { for i in real.indices { real[i][3] = 255 } }
        real.sort { $0[3] < $1[3] }
        let search = real.map { $0 * weights }

        var indices = [UInt8](repeating: 0, count: w * h)
        var errCurrent = [SIMD4<Float>](repeating: .zero, count: w + 2)
        var errNext = [SIMD4<Float>](repeating: .zero, count: w + 2)
        // Direct-mapped cache of color -> palette index; screenshots repeat colors a lot.
        let cacheSize = 1 << 16
        var cacheKeys = [UInt32](repeating: 0xFFFF_FFFF, count: cacheSize)
        var cacheValues = [UInt8](repeating: 0, count: cacheSize)
        var squaredError: Double = 0
        let maxError: Float = 24

        bitmap.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                for x in 0..<w {
                    let o = (y * w + x) * 4
                    let original = SIMD4<Float>(Float(p[o]), Float(p[o + 1]), Float(p[o + 2]), Float(p[o + 3]))
                    // Edge test against the right and lower neighbors.
                    var edge: Float = 0
                    if x + 1 < w {
                        let n = o + 4
                        edge = max(edge, Float(max(absDiff(p[o], p[n]), absDiff(p[o + 1], p[n + 1]),
                                                   absDiff(p[o + 2], p[n + 2]), absDiff(p[o + 3], p[n + 3]))))
                    }
                    if y + 1 < h {
                        let n = o + w * 4
                        edge = max(edge, Float(max(absDiff(p[o], p[n]), absDiff(p[o + 1], p[n + 1]),
                                                   absDiff(p[o + 2], p[n + 2]), absDiff(p[o + 3], p[n + 3]))))
                    }
                    let strength: Float = edge > 20 ? 0 : 0.8
                    var target = original + errCurrent[x + 1] * strength
                    target = target.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
                    let t = target.rounded(.toNearestOrAwayFromZero)
                    let key = UInt32(t[0]) << 24 | UInt32(t[1]) << 16 | UInt32(t[2]) << 8 | UInt32(t[3])
                    let slot = Int((key &* 2_654_435_761) >> 16)
                    let index: Int
                    if cacheKeys[slot] == key {
                        index = Int(cacheValues[slot])
                    } else {
                        index = nearest(t * weights, in: search)
                        cacheKeys[slot] = key
                        cacheValues[slot] = UInt8(index)
                    }
                    indices[y * w + x] = UInt8(index)
                    let chosen = real[index]
                    let diff = original - chosen
                    squaredError += Double((diff * diff).sum())
                    if original[3] > 0 {
                        let e = (target - chosen).clamped(lowerBound: SIMD4(repeating: -maxError),
                                                          upperBound: SIMD4(repeating: maxError))
                        errCurrent[x + 2] += e * (7.0 / 16)
                        errNext[x] += e * (3.0 / 16)
                        errNext[x + 1] += e * (5.0 / 16)
                        errNext[x + 2] += e * (1.0 / 16)
                    }
                }
                swap(&errCurrent, &errNext)
                for i in errNext.indices { errNext[i] = .zero }
            }
        }
        let mse = squaredError / Double(w * h * (bitmap.isOpaque ? 3 : 4))
        let psnr = mse <= 0 ? 99 : 10 * log10(255 * 255 / mse)

        // Drop unused entries so the palette (and bit depth) is as small as possible.
        var used = [Bool](repeating: false, count: real.count)
        for i in indices { used[Int(i)] = true }
        var remapTable = [UInt8](repeating: 0, count: real.count)
        var palette: [[UInt8]] = []
        for i in real.indices where used[i] {
            remapTable[i] = UInt8(palette.count)
            let c = real[i]
            palette.append([UInt8(c[0]), UInt8(c[1]), UInt8(c[2]), UInt8(c[3])])
        }
        for i in indices.indices { indices[i] = remapTable[Int(indices[i])] }
        return Result(indices: indices, palette: palette, psnr: psnr)
    }

    @inline(__always)
    static func absDiff(_ a: UInt8, _ b: UInt8) -> UInt8 { a > b ? a - b : b - a }
}

// MARK: - PNG plumbing

struct Metadata {
    /// Pixels per meter for pHYs.
    var pixelsPerMeter: UInt32
    /// nil means sRGB.
    var iccProfile: Data?

    init(image: CGImage, scale: CGFloat) {
        pixelsPerMeter = UInt32((72 * max(scale, 1) / 0.0254).rounded())
        if let space = image.colorSpace, space.model == .rgb,
           space.name != CGColorSpace.sRGB, let icc = space.copyICCData() as Data? {
            iccProfile = icc
        } else {
            iccProfile = nil
        }
    }
}

struct PNGWriter {
    private var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    init(width: Int, height: Int, bitDepth: Int, colorType: UInt8, meta: Metadata) {
        var ihdr = [UInt8]()
        ihdr.append(contentsOf: Self.be(UInt32(width)))
        ihdr.append(contentsOf: Self.be(UInt32(height)))
        ihdr.append(contentsOf: [UInt8(bitDepth), colorType, 0, 0, 0])
        chunk("IHDR", ihdr)
        if let icc = meta.iccProfile, let compressed = Deflate.compress([UInt8](icc)) {
            chunk("iCCP", Array("ICC Profile".utf8) + [0, 0] + compressed)
        } else {
            chunk("sRGB", [0])
        }
        chunk("pHYs", Self.be(meta.pixelsPerMeter) + Self.be(meta.pixelsPerMeter) + [1])
    }

    mutating func idat(_ bytes: [UInt8]) { chunk("IDAT", bytes) }

    mutating func chunk(_ type: String, _ body: [UInt8]) {
        let typeBytes = Array(type.utf8)
        data.append(contentsOf: Self.be(UInt32(body.count)))
        data.append(contentsOf: typeBytes)
        data.append(contentsOf: body)
        var crc = crc32(0, typeBytes, uInt(typeBytes.count))
        crc = body.withUnsafeBufferPointer { crc32(crc, $0.baseAddress, uInt(body.count)) }
        data.append(contentsOf: Self.be(UInt32(crc)))
    }

    mutating func finish() -> Data {
        chunk("IEND", [])
        return data
    }

    static func be(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
}

enum Deflate {
    /// zlib stream at the highest compression level.
    static func compress(_ input: [UInt8]) -> [UInt8]? {
        var size = compressBound(uLong(input.count))
        var out = [UInt8](repeating: 0, count: Int(size))
        let status = input.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compress2(dst.baseAddress, &size, src.baseAddress, uLong(input.count), 9)
            }
        }
        guard status == Z_OK else { return nil }
        out.removeSubrange(Int(size)...)
        return out
    }
}

enum Filters {
    /// Per-row PNG filtering, picking the filter with the smallest sum of absolute values
    /// (the heuristic libpng and oxipng use). Returns rows each prefixed with a filter byte.
    static func adaptive(_ raw: [UInt8], rowBytes: Int, height: Int, bpp: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: (rowBytes + 1) * height)
        var candidate = [[UInt8]](repeating: [UInt8](repeating: 0, count: rowBytes), count: 5)
        let zero = [UInt8](repeating: 0, count: rowBytes)
        raw.withUnsafeBufferPointer { src in
            zero.withUnsafeBufferPointer { zp in
                for y in 0..<height {
                    let row = UnsafeBufferPointer(rebasing: src[(y * rowBytes)..<((y + 1) * rowBytes)])
                    let prev = y > 0
                        ? UnsafeBufferPointer(rebasing: src[((y - 1) * rowBytes)..<(y * rowBytes)]) : zp
                    var bestFilter = 0, bestScore = Int.max
                    for f in 0..<5 {
                        var score = 0
                        candidate[f].withUnsafeMutableBufferPointer { c in
                            for i in 0..<rowBytes {
                                let a = i >= bpp ? Int(row[i - bpp]) : 0
                                let b = Int(prev[i])
                                let cc = i >= bpp ? Int(prev[i - bpp]) : 0
                                let x = Int(row[i])
                                let predicted: Int
                                switch f {
                                case 0: predicted = 0
                                case 1: predicted = a
                                case 2: predicted = b
                                case 3: predicted = (a + b) >> 1
                                default:
                                    let p = a + b - cc
                                    let pa = abs(p - a), pb = abs(p - b), pc = abs(p - cc)
                                    predicted = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : cc)
                                }
                                let v = UInt8(truncatingIfNeeded: x - predicted)
                                c[i] = v
                                score += v < 128 ? Int(v) : 256 - Int(v)
                            }
                        }
                        if score < bestScore { bestScore = score; bestFilter = f }
                    }
                    let base = y * (rowBytes + 1)
                    out[base] = UInt8(bestFilter)
                    out.withUnsafeMutableBufferPointer { o in
                        candidate[bestFilter].withUnsafeBufferPointer { c in
                            for i in 0..<rowBytes { o[base + 1 + i] = c[i] }
                        }
                    }
                }
            }
        }
        return out
    }
}
