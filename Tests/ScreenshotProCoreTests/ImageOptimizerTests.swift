import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import ScreenshotProCore

final class ImageOptimizerTests: XCTestCase {
    /// A UI-like test image: flat panels, a gradient strip and antialiased-looking edges.
    private func makeImage(width: Int = 240, height: Int = 160, alpha: Bool = false,
                           gradient: Bool = true) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !alpha {
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: alpha ? 0.6 : 1))
        ctx.fill(CGRect(x: 20, y: 20, width: 80, height: 40))
        ctx.setStrokeColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: CGRect(x: 120, y: 30, width: 90, height: 70))
        if gradient {
            for x in 0..<width {
                let t = CGFloat(x) / CGFloat(width)
                ctx.setFillColor(CGColor(srgbRed: t, green: 0.5 * t + 0.2, blue: 1 - t, alpha: 1))
                ctx.fill(CGRect(x: x, y: height - 30, width: 1, height: 30))
            }
        }
        return ctx.makeImage()!
    }

    private func decodePixels(_ data: Data) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try XCTUnwrap(Bitmap(image)).pixels
    }

    func testLosslessKeepsEveryPixel() throws {
        for alpha in [false, true] {
            let image = makeImage(alpha: alpha)
            let encoded = try ImageEncoder.encode(image, format: .png, scale: 2, optimization: .lossless)
            XCTAssertLessThanOrEqual(encoded.data.count, try XCTUnwrap(encoded.baselineBytes))
            XCTAssertEqual(try decodePixels(encoded.data), try XCTUnwrap(Bitmap(image)).pixels,
                           "lossless changed pixels (alpha: \(alpha))")
        }
    }

    func testFewColorsUseAnExactPalette() throws {
        let image = makeImage(gradient: false)
        let encoded = try ImageEncoder.encode(image, format: .png, optimization: .smart)
        XCTAssertEqual(try decodePixels(encoded.data), try XCTUnwrap(Bitmap(image)).pixels)
        // Color type 3 (indexed) in IHDR.
        XCTAssertEqual(encoded.data[25], 3)
    }

    func testSmartStaysCloseToTheOriginal() throws {
        let image = makeImage(width: 400, height: 300)
        let encoded = try ImageEncoder.encode(image, format: .png, optimization: .smart)
        let original = try XCTUnwrap(Bitmap(image)).pixels
        let result = try decodePixels(encoded.data)
        var squared = 0.0
        for i in original.indices { let d = Double(original[i]) - Double(result[i]); squared += d * d }
        let mse = squared / Double(original.count)
        let psnr = mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
        XCTAssertGreaterThan(psnr, 34)
    }

    func testDPIIsWritten() throws {
        let encoded = try ImageEncoder.encode(makeImage(), format: .png, scale: 2, optimization: .lossless)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((props[kCGImagePropertyDPIWidth] as? Double) ?? 0, 144, accuracy: 0.5)
    }

    func testDownscaleHalvesRetina() {
        let (image, scale) = ImageEncoder.downscaledToStandard(makeImage(width: 200, height: 100), scale: 2)
        XCTAssertEqual(image.width, 100)
        XCTAssertEqual(image.height, 50)
        XCTAssertEqual(scale, 1)
    }

    /// Opt-in report on real files: SSPRO_OPTIMIZER_SAMPLES=/folder swift test -c release
    /// --filter testReportOnSamples. Writes the results next to the report in the temp folder.
    func testReportOnSamples() throws {
        guard let folder = ProcessInfo.processInfo.environment["SSPRO_OPTIMIZER_SAMPLES"] else {
            throw XCTSkip("set SSPRO_OPTIMIZER_SAMPLES to a folder of PNGs")
        }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SSPRO_OPTIMIZER_OUT"]
            ?? NSTemporaryDirectory())
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".png") }.sorted()
        for (n, name) in files.enumerated() {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            guard let image = ImageEncoder.load(url) else { continue }
            var line = "\(image.width)x\(image.height) \(name.prefix(40))"
            for level in OptimizationLevel.allCases {
                let start = Date()
                let encoded = try ImageEncoder.encode(image, format: .png, scale: 2, optimization: level)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                line += String(format: " | %@ %dKB %dms", level.rawValue, encoded.data.count / 1024, ms)
                try encoded.data.write(to: out.appendingPathComponent("\(n)-\(level.rawValue).png"))
            }
            print(line)
        }
    }
}
