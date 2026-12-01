import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import ScreenshotProCore

final class ResultRendererTests: XCTestCase {
    /// Noisy enough that compression and size targets have work to do.
    private func makeImage(width: Int = 600, height: Int = 400) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var seed: UInt64 = 42
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = CGFloat(seed >> 56) / 255
                ctx.setFillColor(CGColor(srgbRed: CGFloat(x) / CGFloat(width), green: n, blue: CGFloat(y) / CGFloat(height), alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return ctx.makeImage()!
    }

    private func decodedSize(_ data: Data) throws -> CGSize {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return CGSize(width: image.width, height: image.height)
    }

    func testCropThenDownscale() throws {
        let recipe = ResultRecipe(crop: CGRect(x: 100, y: 50, width: 300, height: 200), downscale: 0.5, level: .off)
        let result = try ResultRenderer.render(makeImage(), scale: 2, recipe: recipe, baseQuality: 85)
        XCTAssertEqual(result.pixelSize, CGSize(width: 150, height: 100))
        XCTAssertEqual(try decodedSize(result.data), CGSize(width: 150, height: 100))
        XCTAssertEqual(result.scale, 1)
        XCTAssertEqual(ResultRenderer.pixelSize(of: makeImage(), recipe: recipe), result.pixelSize)
    }

    func testOutputSizeResamples() throws {
        let recipe = ResultRecipe(crop: CGRect(x: 0, y: 0, width: 400, height: 210),
                                  outputSize: CGSize(width: 200, height: 105), level: .off)
        let result = try ResultRenderer.render(makeImage(), scale: 2, recipe: recipe, baseQuality: 85)
        XCTAssertEqual(try decodedSize(result.data), CGSize(width: 200, height: 105))
    }

    func testFormatsEncode() throws {
        let image = makeImage(width: 120, height: 80)
        for format in ResultRenderer.formats {
            let result = try ResultRenderer.render(image, scale: 1, recipe: ResultRecipe(format: format), baseQuality: 85)
            XCTAssertEqual(try decodedSize(result.data), CGSize(width: 120, height: 80), "\(format)")
        }
    }

    func testFitUnderReachesTarget() throws {
        let image = makeImage()
        let plain = try ResultRenderer.render(image, scale: 1, recipe: .original(), baseQuality: 85)
        let target = plain.data.count / 6
        let fitted = try ResultRenderer.fit(image, scale: 1, recipe: ResultRecipe(level: .off), under: target, baseQuality: 85)
        XCTAssertLessThanOrEqual(fitted.data.count, target)
        XCTAssertLessThan(fitted.recipe.downscale, 1, "a noisy PNG needs fewer pixels to fit")
    }

    func testFitUnderLossyLowersQualityFirst() throws {
        let image = makeImage()
        let start = try ResultRenderer.render(image, scale: 1, recipe: ResultRecipe(level: .off, format: .jpg), baseQuality: 92)
        let fitted = try ResultRenderer.fit(image, scale: 1, recipe: ResultRecipe(level: .off, format: .jpg),
                                            under: Int(Double(start.data.count) * 0.8), baseQuality: 92)
        XCTAssertLessThanOrEqual(fitted.data.count, Int(Double(start.data.count) * 0.8))
        XCTAssertEqual(fitted.recipe.downscale, 1, "quality alone should be enough for a 20% cut")
    }

    func testLossyQualityFollowsLevel() {
        XCTAssertEqual(ResultRecipe(level: .off).lossyQuality(base: 85), 85)
        XCTAssertEqual(ResultRecipe(level: .smart).lossyQuality(base: 85), 80)
        XCTAssertEqual(ResultRecipe(level: .maximum).lossyQuality(base: 85), 62)
        XCTAssertEqual(ResultRecipe(level: .maximum, quality: 40).lossyQuality(base: 85), 40)
    }

    func testSliderSnapAndLogScale() {
        XCTAssertEqual(SliderSnap.snap(0.52, to: SliderSnap.downscaleStops, within: 0.04), 0.5)
        XCTAssertEqual(SliderSnap.snap(0.6, to: SliderSnap.downscaleStops, within: 0.04), 0.6)
        let range = SliderSnap.fitRange(for: 2_000_000)
        XCTAssertEqual(SliderSnap.bytes(at: 1, range: range), Int(range.upperBound), accuracy: 2)
        let p = SliderSnap.position(of: 500_000, range: range)
        XCTAssertEqual(SliderSnap.bytes(at: p, range: range), 500_000, accuracy: 2)
    }

    func testByteText() {
        XCTAssertEqual(ByteText.string(999), "999 B")
        XCTAssertEqual(ByteText.string(352_600), "353 KB")
        XCTAssertEqual(ByteText.string(1_303_000), "1.3 MB")
        XCTAssertEqual(ByteText.string(25_000_000), "25 MB")
    }

    func testSettingsDecodeResultCardFields() throws {
        var s = ScreenshotProSettings()
        s.resultCardCorner = .topLeft
        s.resultCardButtons = [.share, .crop]
        let decoded = try JSONDecoder().decode(ScreenshotProSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.resultCardCorner, .topLeft)
        XCTAssertEqual(decoded.resultCardButtons, [.share, .crop])
        XCTAssertTrue(decoded.showResultCards)
    }

    func testCopylessCardLayoutGetsCopyBack() throws {
        let json = #"{"resultCardButtons":["save","copyText","edit","more","downscale","compression","fitUnder","crop"]}"#
        let decoded = try JSONDecoder().decode(ScreenshotProSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.resultCardButtons.first, .copy)
        XCTAssertEqual(decoded.resultCardButtons, ResultAction.defaultButtons)
    }
}
