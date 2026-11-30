import AppKit
import ScreenshotProCore

/// "Copy to Clipboard": a single PNG on the general pasteboard, tagged with its dpi so it pastes
/// at true size. PNG only, the same as the macOS screenshot tool: an extra uncompressed TIFF
/// (tens of MB for a Retina capture) stops Universal Clipboard handing the image to an iPhone.
/// With `clipboardOptimization` on, the clipboard gets a promise of the PNG rather than the
/// bytes: copying is instant, the optimizer starts right away in the background, and the first
/// app that pastes (or a clipboard manager, or Universal Clipboard) receives the optimized PNG,
/// waiting only for whatever encoding is left. Only one image ever reaches the clipboard.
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

    /// Replaces the contents of `pasteboard` with `image` as a PNG whose dpi matches `scale`.
    public static func copy(_ image: CGImage, scale: CGFloat, to pasteboard: NSPasteboard) throws {
        let level = SettingsStore.shared.settings.clipboardOptimization
        guard level != .off else {
            let png = try ImageEncoder.data(for: image, format: .png, scale: scale)
            pasteboard.clearContents()
            guard pasteboard.setData(png, forType: .png) else {
                throw ScreenshotProError.writeFailed("the clipboard refused the image")
            }
            return
        }
        let provider = PromisedPNG(image: image, scale: scale, level: level)
        let item = NSPasteboardItem()
        guard item.setDataProvider(provider, forTypes: [.png]) else {
            throw ScreenshotProError.writeFailed("the clipboard refused the image")
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            throw ScreenshotProError.writeFailed("the clipboard refused the image")
        }
        PromisedPNG.live.insert(provider)
    }
}

/// Encodes the optimized PNG on a background queue as soon as it is created, and hands it to
/// the clipboard when asked, blocking only until the encoding finishes. When the app quits,
/// AppKit collects every unfulfilled promise first, so the image outlives Screenshot Pro.
final class PromisedPNG: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    /// Promises still on a clipboard; the pasteboard does not keep its providers alive.
    @MainActor static var live = Set<PromisedPNG>()

    private let done = DispatchGroup()
    private let lock = NSLock()
    private var data: Data?

    init(image: CGImage, scale: CGFloat, level: OptimizationLevel) {
        super.init()
        let box = UncheckedImage(image)
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let encoded = (try? ImageEncoder.encode(box.image, format: .png, scale: scale, optimization: level))?.data
                ?? (try? ImageEncoder.data(for: box.image, format: .png, scale: scale))
            lock.withLock { data = encoded }
            done.leave()
        }
    }

    /// The PNG, waiting for the encoder if it is still running.
    func waitForData() -> Data? {
        done.wait()
        return lock.withLock { data }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        if let png = waitForData() { item.setData(png, forType: type) }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        MainActor.assumeIsolated { _ = Self.live.remove(self) }
    }
}
