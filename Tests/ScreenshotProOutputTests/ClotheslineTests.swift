import ScreenshotProCore
import XCTest
@testable import ScreenshotProOutput

final class ClotheslineTests: XCTestCase {
    private func entry(mode: CaptureMode = .window, title: String?, app: String?) -> HistoryEntry {
        HistoryEntry(id: UUID(), fileName: "a.png", date: Date(), mode: mode, title: title, appName: app,
                     scale: 2, pixelWidth: 800, pixelHeight: 600)
    }

    func testCaptionOnlyForRealTitles() {
        XCTAssertEqual(Clothesline.caption(for: entry(title: "Inbox - Mail", app: "Mail")), "Inbox - Mail")
        XCTAssertNil(Clothesline.caption(for: entry(mode: .region, title: "Safari", app: "Safari")))
        // A window whose title is its app's name still gets it written on.
        XCTAssertEqual(Clothesline.caption(for: entry(mode: .window, title: "System Information", app: "System Information")),
                       "System Information")
        XCTAssertNil(Clothesline.caption(for: entry(title: "  ", app: "Mail")))
        XCTAssertNil(Clothesline.caption(for: entry(title: nil, app: nil)))
    }

    func testSizesGrow() {
        let small = ClotheslineMetrics.forSize(.small)
        let medium = ClotheslineMetrics.forSize(.medium)
        let large = ClotheslineMetrics.forSize(.large)
        XCTAssertLessThan(small.panelHeight, medium.panelHeight)
        XCTAssertLessThan(medium.panelHeight, large.panelHeight)
        XCTAssertLessThan(small.slot, medium.slot)
        XCTAssertLessThan(medium.slot, large.slot)
    }

    func testPictureFitsItsBox() {
        let m = ClotheslineMetrics.forSize(.medium)
        for (w, h) in [(3000, 1000), (1000, 3000), (800, 600), (0, 0), (1, 5000)] {
            let size = m.pictureSize(pixelWidth: w, pixelHeight: h)
            XCTAssertLessThanOrEqual(size.width, m.picture.width, "\(w)x\(h)")
            XCTAssertLessThanOrEqual(size.height, m.picture.height, "\(w)x\(h)")
            XCTAssertGreaterThan(size.width, 0)
            XCTAssertGreaterThan(size.height, 0)
        }
        let wide = m.pictureSize(pixelWidth: 3000, pixelHeight: 1000)
        XCTAssertEqual(wide.width, m.picture.width)
    }

    func testRopeSagsInTheMiddle() {
        let top: CGFloat = 100
        XCTAssertEqual(ClotheslineMetrics.ropeY(at: 0, left: 0, right: 200, top: top, sag: 10), top, accuracy: 0.001)
        XCTAssertEqual(ClotheslineMetrics.ropeY(at: 200, left: 0, right: 200, top: top, sag: 10), top, accuracy: 0.001)
        XCTAssertEqual(ClotheslineMetrics.ropeY(at: 100, left: 0, right: 200, top: top, sag: 10), 90, accuracy: 0.001)
        // Past the pulleys it stays level.
        XCTAssertEqual(ClotheslineMetrics.ropeY(at: -50, left: 0, right: 200, top: top, sag: 10), top, accuracy: 0.001)
    }

    func testSwayIsStablePerPrintAndVariesBetweenPrints() {
        let id = UUID()
        XCTAssertEqual(ClotheslineSway(seed: id), ClotheslineSway(seed: id))
        var a = ClotheslineSway(seed: id), b = ClotheslineSway(seed: id)
        XCTAssertEqual((0..<5).map { _ in a.nextKick() }, (0..<5).map { _ in b.nextKick() })

        let sways = (0..<40).map { _ in ClotheslineSway(seed: UUID()) }
        XCTAssertGreaterThan(Set(sways.map(\.stiffness)).count, 35, "periods differ between prints")
        XCTAssertGreaterThan(Set(sways.map(\.delay)).count, 35, "start delays differ between prints")
        for s in sways {
            XCTAssert((-0.045...0.045).contains(s.restAngle))
            XCTAssert((0.7...1.35).contains(s.stiffness))
            XCTAssert((0.9...2.0).contains(s.damping))
            XCTAssert((0.65...1.35).contains(s.coupling))
            XCTAssert((0...0.28).contains(s.delay))
        }
        var kicks = sways[0]
        let values = (0..<200).map { _ in kicks.nextKick() }
        XCTAssert(values.allSatisfy { (0.6...1.6).contains(abs($0)) })
        XCTAssert(values.contains { $0 > 0 } && values.contains { $0 < 0 }, "kicks go both ways")
    }

    func testFewPrintsHangCentered() {
        let layout = ClotheslineLayout(widths: [200, 120, 260], width: 1440, margin: 30, gap: 30)
        let leftGap = layout.left(0)
        let rightGap = 1440 - layout.right(2)
        XCTAssertEqual(leftGap, rightGap, accuracy: 0.001)
        XCTAssertEqual(layout.maxOffset, 0)
        XCTAssertEqual(layout.paged(from: 0, pages: 1), 0)
    }

    func testManyPrintsRunOffTheEdgeWithOneCutInHalf() {
        // Mixed widths, including narrow tall shots: one print must straddle the right edge.
        for widths: [CGFloat] in [
            Array(repeating: 292, count: 10),
            [292, 292, 292, 292, 177, 292, 292, 253, 292, 292],
            [120, 292, 177, 292, 150, 292, 292, 292],
        ] {
            let layout = ClotheslineLayout(widths: widths, width: 1440, margin: 38, gap: 38)
            XCTAssertEqual(layout.left(0), 38, accuracy: 0.001, "\(widths)")
            let cut = layout.centers.indices.first { layout.left($0) < 1440 && layout.right($0) > 1440 }
            XCTAssertNotNil(cut, "a print straddles the edge for \(widths)")
            if let cut {
                let showing = (1440 - layout.left(cut)) / widths[cut]
                XCTAssert((0.25...0.6).contains(showing), "\(Int(showing * 100))% of print \(cut) shows for \(widths)")
            }
        }
    }

    func testPagingStopsOnAPrintAndAtTheEnds() {
        let widths: [CGFloat] = Array(repeating: 292, count: 12)
        let layout = ClotheslineLayout(widths: widths, width: 1440, margin: 38, gap: 38)
        let next = layout.paged(from: 0, pages: 1)
        XCTAssertGreaterThan(next, 0)
        // A page lands with a print's left edge at the margin.
        XCTAssert(layout.centers.indices.contains { abs(layout.left($0) - next - 38) < 0.5 })
        XCTAssertEqual(layout.paged(from: next, pages: -1), 0, accuracy: 0.5)
        XCTAssertEqual(layout.paged(from: 0, pages: -1), 0)
        XCTAssertEqual(layout.paged(from: layout.maxOffset, pages: 1), layout.maxOffset)
        XCTAssertEqual(layout.paged(from: 0, pages: 50), layout.maxOffset)
        XCTAssertEqual(layout.right(11) - layout.maxOffset, 1440 - 38, accuracy: 0.001)
    }
}
