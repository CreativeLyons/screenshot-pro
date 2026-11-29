import AppKit
import ScreenshotProCore

/// "Copy to Clipboard": a single PNG on the general pasteboard, tagged with its dpi so it pastes
/// at true size. PNG only, the same as the macOS screenshot tool: an extra uncompressed TIFF
/// (tens of MB for a Retina capture) stops Universal Clipboard handing the image to an iPhone.
/// The plain PNG goes on the clipboard at once; an optimized one replaces it in the background
/// (see `clipboardOptimization`), unless something else was copied in the meantime.
@MainActor
public final class ClipboardDestination: CaptureDestination {
    public let id = DestinationID.clipboard
    public let displayName = "Copy to Clipboard"
    public let symbolName = "doc.on.clipboard"
    public let priority = 30

    public init() {}

    public func export(_ capture: Capture, context: ExportContext) async throws -> ExportResult {
        try Self.copy(capture, to: .general)
        return .exported(url: nil, message: "Copied to the clipboard")
    }

    /// Replaces the contents of `pasteboard` with the capture as PNG.
    public static func copy(_ capture: Capture, to pasteboard: NSPasteboard) throws {
        try copy(capture.image, scale: capture.details.scale, to: pasteboard)
    }

    /// Replaces the contents of `pasteboard` with `image` as a PNG whose dpi matches `scale`,
    /// then starts the background optimization.
    public static func copy(_ image: CGImage, scale: CGFloat, to pasteboard: NSPasteboard) throws {
        let png = try ImageEncoder.data(for: image, format: .png, scale: scale)
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else {
            throw ScreenshotProError.writeFailed("the clipboard refused the image")
        }
        optimizeInBackground(image, scale: scale, on: pasteboard,
                             level: SettingsStore.shared.settings.clipboardOptimization)
    }

    private static var pendingOptimization: Task<Void, Never>?

    /// Encodes an optimized PNG off the main thread and swaps it in when the clipboard still
    /// holds the copy made just now. A newer copy cancels the older one.
    static func optimizeInBackground(_ image: CGImage, scale: CGFloat, on pasteboard: NSPasteboard,
                                     level: OptimizationLevel) {
        pendingOptimization?.cancel()
        guard level != .off else { return }
        let changeCount = pasteboard.changeCount
        let box = UncheckedImage(image)
        pendingOptimization = Task {
            let encoded = await Task.detached(priority: .utility) {
                try? ImageEncoder.encode(box.image, format: .png, scale: scale, optimization: level)
            }.value
            guard !Task.isCancelled, let encoded, encoded.savedPercent != nil,
                  pasteboard.changeCount == changeCount else { return }
            pasteboard.clearContents()
            pasteboard.setData(encoded.data, forType: .png)
        }
    }
}
