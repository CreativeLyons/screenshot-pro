import AppKit
import ScreenshotProCore
import Vision

/// "Copy Text (OCR)": recognizes text with Vision and copies the lines to the clipboard.
@MainActor
public final class OCRDestination: CaptureDestination {
    public let id = DestinationID.ocr
    public let displayName = "Copy Text (OCR)"
    public let symbolName = "text.viewfinder"
    public let priority = 70
    /// The result message when nothing was recognized (the clipboard is left alone).
    public static let noTextMessage = "No text found"

    public init() {}

    public func export(_ capture: Capture, context: ExportContext) async throws -> ExportResult {
        let lines = try await Self.recognizeLines(in: capture.image)
        guard let text = Self.joined(lines) else {
            return .exported(url: nil, message: Self.noTextMessage)
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return .exported(url: nil, message: Self.message(lineCount: text.components(separatedBy: "\n").count))
    }

    /// How long recognition may run before it is cancelled and reported as timed out. A cold
    /// model load (first use after a new build or a macOS update) was measured at 27-60 s.
    public nonisolated static let timeoutSeconds: TimeInterval = 90

    /// Thrown when Vision does not answer within `timeoutSeconds`.
    public struct TimedOut: LocalizedError {
        public var errorDescription: String? { "Reading the text took too long and was stopped." }
    }

    /// The recognized text lines in Vision's reading order (accurate level, language correction).
    ///
    /// Vision compiles its text model the first time a given app binary uses it (and again after
    /// a macOS update), which takes up to about a minute; later calls take a fraction of a second.
    /// `warmUp()` pays that cost at launch, and the timeout makes sure the "Reading text..." HUD
    /// can never stay up for good.
    public nonisolated static func recognizeLines(in image: CGImage,
                                                  timeout: TimeInterval = timeoutSeconds) async throws -> [String] {
        try await perform(.accurate, on: image, timeout: timeout)
    }

    /// Runs one accurate recognition on a small rendered word in the background, so the model is
    /// loaded before the first real "Copy Text". Errors and timeouts are ignored.
    public nonisolated static func warmUp() {
        guard let image = sampleTextImage() else { return }
        Task.detached(priority: .utility) {
            _ = try? await perform(.accurate, on: image, timeout: 300)
        }
    }

    nonisolated static func sampleTextImage() -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 240, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 64))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Warm up", attributes: [
            .font: NSFont.systemFont(ofSize: 36, weight: .bold), .foregroundColor: NSColor.black,
        ]))
        ctx.textPosition = CGPoint(x: 12, y: 18)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    /// One Vision text request on a background queue, cancelled and thrown as `TimedOut` when it
    /// runs past `timeout`.
    nonisolated static func perform(_ level: VNRequestTextRecognitionLevel, on image: CGImage,
                                     timeout: TimeInterval) async throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = level == .accurate
        if level == .accurate { request.automaticallyDetectsLanguage = true }
        let once = ResumeOnce()

        return try await withCheckedThrowingContinuation { continuation in
            let finish: @Sendable (Result<[String], Error>) -> Void = { result in
                if once.claim() { continuation.resume(with: result) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                request.cancel()
                finish(.failure(TimedOut()))
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    finish(.success(lines))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    /// Lets exactly one of the racing completions (result or timeout) resume the continuation.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    /// Trims the lines, drops empty ones and joins them with newlines; nil when nothing is left.
    static func joined(_ lines: [String]) -> String? {
        let kept = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }

    static func message(lineCount: Int) -> String {
        lineCount == 1 ? "Copied 1 line of text" : "Copied \(lineCount) lines of text"
    }
}
