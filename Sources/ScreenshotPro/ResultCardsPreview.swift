import AppKit
import ScreenshotProCapture
import ScreenshotProCore
import ScreenshotProOutput

/// Preview tour for the result cards: with SCREENSHOTPRO_RESULTS_PREVIEW=/some/dir the app shows
/// cards for SCREENSHOTPRO_RESULTS_IMAGE (any image file), photographs them in each state with
/// a real screen capture (blur and shadows included), writes PNGs into the directory and quits.
/// It never touches the clipboard, the history or saved files.
@MainActor
enum ResultCardsPreview {
    static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOTPRO_RESULTS_PREVIEW"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func start(in directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            await run(in: directory)
            exit(0)
        }
    }

    private static func run(in directory: URL) async {
        let log = directory.appendingPathComponent("report.txt")
        var lines: [String] = []
        func note(_ s: String) {
            lines.append(s)
            try? lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        }
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOTPRO_RESULTS_IMAGE"],
              let image = ImageEncoder.load(URL(fileURLWithPath: path)) else {
            note("set SCREENSHOTPRO_RESULTS_IMAGE to an image file")
            return
        }
        let cards = ResultCards.shared
        cards.visibleInCaptures = true
        let details = CaptureDetails(mode: .region, title: "Preview", scale: 2)
        // A second, cropped capture so the stack and its footer show.
        let crop = image.cropping(to: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2)) ?? image
        cards.show(Capture(image: crop, details: details), savedURL: nil, onClipboard: false)
        // Marked as copied for the badge only: the tour never changes this card, so the
        // clipboard is never written.
        cards.show(Capture(image: image, details: details), savedURL: nil, onClipboard: true)
        try? await Task.sleep(for: .milliseconds(250))
        await shoot("00-compressing", directory, note)
        try? await Task.sleep(for: .seconds(3))
        await shoot("01-rest", directory, note)

        guard let newest = cards.itemIDs.last, let older = cards.itemIDs.first else { return }
        let states: [(String, ResultCards.Preview)] = [
            ("02-hover", .init(hint: "Save  S")),
            ("03-downscale", .init(slider: "downscale")),
            ("04-compression", .init(slider: "compression")),
            ("05-fit-under", .init(slider: "fitUnder")),
        ]
        for (name, state) in states {
            cards.preview[newest] = state
            try? await Task.sleep(for: .milliseconds(700))
            await shoot(name, directory, note)
        }
        cards.preview[newest] = .init(hover: false)
        cards.previewFormat(older, .jpg)
        try? await Task.sleep(for: .seconds(2))
        await shoot("06-jpeg", directory, note)

        if let crop = cards.previewCrop(older) {
            try? await Task.sleep(for: .seconds(1))
            await shoot("07-crop", directory, note, window: crop)
        }
        note("done")
    }

    private static func shoot(_ name: String, _ directory: URL, _ note: (String) -> Void,
                              window: NSWindow? = nil) async {
        guard let window = window ?? ResultCards.shared.window else { note("\(name): no window"); return }
        let frame = window.frame
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let quartz = CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
        do {
            guard let capture = try await CaptureService.shared.capture(.lastRegion,
                                                                        options: CaptureOptions(lastRegion: quartz)) else {
                note("\(name): cancelled")
                return
            }
            let url = directory.appendingPathComponent("\(name).png")
            try ImageEncoder.write(capture.image, to: url, format: .png)
            note("\(name): \(capture.image.width)x\(capture.image.height)")
        } catch {
            note("\(name): \(error.localizedDescription)")
        }
    }
}
