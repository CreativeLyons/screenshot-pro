import AppKit
import ScreenshotProCore

/// What a history thumbnail can do, shared by the side filmstrip and the clothesline: open it in
/// the capture window, copy it, run a destination on it, and its right-click menu. `flash` shows
/// a short message over the thumbnail.
@MainActor
enum HistoryItemActions {
    /// Brings the screenshot back up in the capture window, as right after the capture.
    static func open(_ entry: HistoryEntry, flash: @escaping (String) -> Void) {
        guard let capture = CaptureHistory.shared.capture(for: entry) else { return flash("File is missing") }
        Task { @MainActor in
            if let handler = HistoryStrip.openHandler {
                await handler(capture)
            } else if let choice = await DestinationPicker.pick(for: capture, from: DestinationRegistry.shared.available) {
                run(choice.destination, entry, flash: flash)
            }
        }
    }

    static func copy(_ entry: HistoryEntry, flash: @escaping (String) -> Void) {
        guard let capture = CaptureHistory.shared.capture(for: entry) else { return flash("File is missing") }
        do {
            try ClipboardDestination.copy(capture, to: .general)
            flash("Copied")
        } catch {
            flash("Copy failed")
        }
    }

    static func run(_ destination: CaptureDestination, _ entry: HistoryEntry, flash: @escaping (String) -> Void) {
        guard let capture = CaptureHistory.shared.capture(for: entry) else { return flash("File is missing") }
        if destination.id == DestinationID.ocr { flash("Reading text...") }
        Task { @MainActor in
            let result: ExportResult?
            if let handler = HistoryStrip.exportHandler {
                result = await handler(capture, destination)
            } else {
                result = try? await destination.export(capture, context: ExportContext())
            }
            if case .exported(_, let message) = result, !destination.isEditor {
                flash(message)
            }
        }
    }

    /// Copy, every other destination, Show in Finder and Remove from History.
    static func menu(for entry: HistoryEntry, delegate: NSMenuDelegate?, flash: @escaping (String) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = delegate
        menu.addItem(MenuAction(title: "Copy", symbol: "doc.on.clipboard") { copy(entry, flash: flash) }.item)
        let skip: Set<String> = [DestinationID.clipboard]
        for destination in DestinationRegistry.shared.available where !skip.contains(destination.id) {
            menu.addItem(MenuAction(title: destination.displayName, symbol: destination.symbolName) {
                run(destination, entry, flash: flash)
            }.item)
        }
        menu.addItem(.separator())
        let url = CaptureHistory.shared.fileURL(for: entry)
        menu.addItem(MenuAction(title: "Show in Finder", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }.item)
        menu.addItem(MenuAction(title: "Remove from History", symbol: "trash") {
            CaptureHistory.shared.remove(entry.id)
        }.item)
        return menu
    }
}
