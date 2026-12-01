import AppKit
import ScreenshotProCore

/// The card's "..." menu, plus Save as and Share, which need AppKit.
@MainActor
enum ResultMenu {
    static func show(for item: ResultItem, cards: ResultCards) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.add("Copy", "doc.on.doc") { item.copy() }
        menu.add("Edit", "pencil") { ResultCards.editHandler?(item.currentCapture()) }
        menu.add("Save As…", "square.and.arrow.down") { saveAs(item) }
        menu.add("Share…", "square.and.arrow.up") { share(item) }
        if let url = item.savedURL {
            menu.add("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        menu.addItem(.separator())
        menu.add("Crop and Resize…", "crop") { CropWindowController.open(for: item) }

        let downscale = NSMenu()
        for percent in stride(from: 90, through: 10, by: -10) {
            downscale.add("\(percent)%", nil, checked: abs(item.recipe.downscale * 100 - Double(percent)) < 0.5) {
                item.setDownscale(Double(percent) / 100)
            }
        }
        downscale.addItem(.separator())
        downscale.add("Original size", nil, checked: item.recipe.downscale >= 0.999) { item.setDownscale(1) }
        menu.addSubmenu("Downscale", "minus", downscale)

        let compression = NSMenu()
        for level in OptimizationLevel.allCases {
            compression.add(level.displayName, nil, checked: item.recipe.level == level && item.recipe.quality == nil) {
                item.setLevel(level)
            }
        }
        menu.addSubmenu("Compression", "slider.horizontal.3", compression)

        let fit = NSMenu()
        let now = item.bytes ?? 0
        for bytes in SliderSnap.sizeStops {
            fit.add(ByteText.string(bytes), nil, enabled: bytes < now) { item.fit(under: bytes) }
        }
        menu.addSubmenu("Fit Under", "scope", fit)

        let convert = NSMenu()
        for format in ResultRenderer.formats {
            convert.add(format.displayName, nil, checked: item.format == format) { item.setFormat(format) }
        }
        menu.addSubmenu("Convert To", "arrow.triangle.2.circlepath", convert)
        menu.addItem(.separator())
        menu.add(item.restoreLabel, item.restoreSymbol) { item.restoreOrOptimize() }
        menu.add("Dismiss", "xmark") { cards.dismiss(item) }

        let location = NSEvent.mouseLocation
        menu.popUp(positioning: nil, at: location, in: nil)
    }

    /// Every other destination, for the card's More button.
    static func destinations(for item: ResultItem, cards: ResultCards) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let onCard: Set<String> = [DestinationID.file, DestinationID.ocr, DestinationID.editor]
        for destination in DestinationRegistry.shared.available where !onCard.contains(destination.id) {
            let title = destination.id == DestinationID.clipboard ? "Copy" : destination.displayName
            let entry = ClosureMenuItem(title, symbol: destination.symbolName) {
                switch destination.id {
                case DestinationID.clipboard: item.copy()
                case DestinationID.saveAs: saveAs(item)
                case DestinationID.share: share(item)
                default:
                    let capture = item.currentCapture()
                    Task { await ResultCards.destinationHandler?(capture, destination.id) }
                }
            }
            if let icon = DestinationIcons.image(for: destination.id, side: 18) { entry.image = icon }
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let more = ClosureMenuItem("More Actions", symbol: "ellipsis") { show(for: item, cards: cards) }
        menu.addItem(more)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func saveAs(_ item: ResultItem) {
        guard let source = item.fileForDrag() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.fileName
        panel.allowedContentTypes = [item.format.utType]
        panel.directoryURL = SettingsStore.shared.settings.outputFolderURL
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: source, to: url)
            item.showFlash("Saved")
        } catch {
            item.showFlash("Could not save")
        }
    }

    static func share(_ item: ResultItem) {
        guard let url = item.fileForDrag(), let view = ResultCards.shared.window?.contentView,
              let window = view.window else { return }
        let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = view.convert(point, from: nil)
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: CGRect(x: local.x - 1, y: local.y - 1, width: 2, height: 2), of: view, preferredEdge: .minY)
    }
}

/// A menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String?, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

private extension NSMenu {
    func add(_ title: String, _ symbol: String?, checked: Bool = false, enabled: Bool = true,
             _ handler: @escaping () -> Void) {
        let item = ClosureMenuItem(title, symbol: symbol, handler: handler)
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        addItem(item)
    }

    func addSubmenu(_ title: String, _ symbol: String, _ submenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = submenu
        addItem(item)
    }
}
