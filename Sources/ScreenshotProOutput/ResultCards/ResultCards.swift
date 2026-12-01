import AppKit
import ScreenshotProCore
import SwiftUI

/// The floating result cards in a corner of the screen: one per recent capture, newest nearest
/// the corner. Each card shows the size saved and, on hover, quick actions.
@MainActor
public final class ResultCards: ObservableObject {
    public static let shared = ResultCards()

    /// Opens a capture in the editor (set by the app, since the editor module sits above this one).
    public static var editHandler: ((Capture) -> Void)?
    /// Sends a capture to a destination by id (Copy Text, the More menu), with the app's usual
    /// progress HUD, notifications and error alerts.
    public static var destinationHandler: ((Capture, String) async -> Void)?

    /// Where rendered versions live while their card is up.
    nonisolated static var workDirectory: URL {
        TemporaryFiles.directory.appendingPathComponent("Results", isDirectory: true)
    }

    static let cardSize = CGSize(width: 228, height: 180)
    static let spacing: CGFloat = 8
    static let footerHeight: CGFloat = 26
    /// Room around the stack for the cards' shadows.
    static let inset: CGFloat = 18
    static let maxCards = 5

    @Published private(set) var items: [ResultItem] = []
    /// The card under the pointer, which never auto-hides and takes swipes.
    @Published var hovered: UUID? {
        didSet {
            guard hovered != oldValue else { return }
            if let id = hovered {
                ResultHoverKeys.shared.start(
                    onAction: { [weak self] action in
                        guard let self, let item = self.items.first(where: { $0.id == id }) else { return }
                        self.perform(action, on: item)
                    },
                    onEscape: { [weak self] in
                        guard let self, let item = self.items.first(where: { $0.id == id }) else { return }
                        self.dismiss(item)
                    })
            } else {
                ResultHoverKeys.shared.stop()
            }
        }
    }
    /// Cards with a slider or rename in progress, which never auto-hide either.
    @Published var busyCards: Set<UUID> = []

    /// Pins a card's hover state, slider and button name, for the preview tour.
    public struct Preview: Equatable {
        public var hover = true
        public var slider: String?
        public var hint: String?
        public init(hover: Bool = true, slider: String? = nil, hint: String? = nil) {
            self.hover = hover
            self.slider = slider
            self.hint = hint
        }
    }
    @Published public var preview: [UUID: Preview] = [:]
    /// Cards stay out of screenshots, so a quick second capture never contains the first's card.
    /// The preview tour turns this on to photograph them.
    public var visibleInCaptures = false
    public var itemIDs: [UUID] { items.map(\.id) }

    private var panel: ResultPanel?
    private var deadlines: [UUID: Date] = [:]
    private var timer: Timer?
    private var corner: ScreenCorner = .bottomRight

    private init() {}

    // MARK: Showing

    /// Shows a card for a capture that was just taken. Returns it so the destinations that run
    /// next can report back (saved file, clipboard).
    @discardableResult
    public func show(_ capture: Capture, savedURL: URL?, onClipboard: Bool) -> ResultItem? {
        let settings = SettingsStore.shared.settings
        guard settings.showResultCards else { return nil }
        let item = ResultItem(capture: capture, savedURL: savedURL, onClipboard: onClipboard, settings: settings)
        if items.isEmpty { corner = settings.resultCardCorner }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
            items.append(item)
            while items.count > Self.maxCards { drop(items[0]) }
        }
        touch(item)
        layoutPanel(showing: true)
        startTimer()
        return item
    }

    /// Runs a card button (or its key).
    func perform(_ action: ResultAction, on item: ResultItem) {
        touch(item)
        switch action {
        case .save: item.save()
        case .copyText:
            let capture = item.currentCapture()
            Task { await Self.destinationHandler?(capture, DestinationID.ocr) }
        case .edit: Self.editHandler?(item.currentCapture())
        case .more: ResultMenu.destinations(for: item, cards: self)
        case .copy: item.copy()
        case .saveAs: ResultMenu.saveAs(item)
        case .share: ResultMenu.share(item)
        case .showInFinder:
            if let url = item.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .crop: CropWindowController.open(for: item)
        case .restore: item.restoreOrOptimize()
        case .downscale:
            // From the keyboard: a step down each press (the button opens the slider instead).
            let f = item.recipe.downscale
            item.setDownscale(max(0.1, f > 0.5 ? f - 0.25 : f - 0.1))
        case .compression, .fitUnder:
            break // sliders, opened by the card itself
        }
    }

    public func dismiss(_ item: ResultItem) {
        withAnimation(.snappy(duration: 0.22, extraBounce: 0.08)) { drop(item) }
        if items.isEmpty {
            // Let the last card slide away before the panel goes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.items.isEmpty else { return }
                self.panel?.orderOut(nil)
                self.timer?.invalidate()
                self.timer = nil
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.layoutPanel(showing: false) }
        }
    }

    public func clearAll() {
        for item in items { dismiss(item) }
    }

    /// Every card's current file on the clipboard at once.
    func copyAll() {
        let urls = items.compactMap { $0.fileForDrag() }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    private func drop(_ item: ResultItem) {
        items.removeAll { $0.id == item.id }
        deadlines[item.id] = nil
        busyCards.remove(item.id)
        if hovered == item.id { hovered = nil }
        let folder = Self.workDirectory.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    var stackCorner: ScreenCorner { corner }

    // MARK: Auto-hide

    /// Restarts a card's auto-hide countdown.
    func touch(_ item: ResultItem) {
        let seconds = SettingsStore.shared.settings.resultCardHideAfterSeconds
        deadlines[item.id] = seconds > 0 ? Date().addingTimeInterval(TimeInterval(seconds)) : nil
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = Date()
        for item in items {
            if hovered == item.id || busyCards.contains(item.id) || item.isBusy {
                touch(item)
                continue
            }
            if let deadline = deadlines[item.id], deadline < now { dismiss(item) }
        }
    }

    // MARK: Panel

    private func layoutPanel(showing: Bool) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = (panel.isVisible ? panel.screen : screen)?.visibleFrame ?? screen?.visibleFrame else { return }
        let n = CGFloat(items.count)
        let width = Self.cardSize.width + Self.inset * 2
        let height = n * Self.cardSize.height + max(n - 1, 0) * Self.spacing
            + (items.count > 1 ? Self.footerHeight + Self.spacing : 0) + Self.inset * 2
        let margin: CGFloat = 6
        let x = corner.isLeft ? visible.minX + margin : visible.maxX - width - margin
        let y = corner.isTop ? visible.maxY - height - margin : visible.minY + margin
        panel.setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
        if showing, !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> ResultPanel {
        let panel = ResultPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.sharingType = visibleInCaptures ? .readOnly : .none
        let host = ResultHostingView(rootView: ResultStackView(cards: self))
        host.cards = self
        panel.contentView = host
        return panel
    }

    /// Lets the rename field take typing.
    func makeKey() {
        panel?.makeKey()
    }

    /// A sideways swipe throws the hovered card off toward the screen edge.
    fileprivate func swipe(deltaX: CGFloat) {
        guard let id = hovered, let item = items.first(where: { $0.id == id }), !busyCards.contains(id) else { return }
        let towardEdge = corner.isLeft ? deltaX > 3 : deltaX < -3
        if towardEdge { dismiss(item) }
    }

    /// The window holding the cards (for tests and previews).
    public var window: NSWindow? { panel }

    /// Preview tour helpers: convert a card or open its crop window.
    public func previewFormat(_ id: UUID, _ format: ImageFormat) {
        items.first { $0.id == id }?.setFormat(format)
    }

    public func previewCrop(_ id: UUID) -> NSWindow? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        CropWindowController.open(for: item)
        return CropWindowController.windows.first
    }
}

/// The cards' window: never activates the app, takes key only for renaming.
final class ResultPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI stack and turns trackpad swipes into dismissals.
final class ResultHostingView: NSHostingView<ResultStackView> {
    weak var cards: ResultCards?
    private var swipeConsumed = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began { swipeConsumed = false }
        if !swipeConsumed, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), abs(event.scrollingDeltaX) > 3 {
            swipeConsumed = true
            MainActor.assumeIsolated { cards?.swipe(deltaX: event.scrollingDeltaX) }
            return
        }
        super.scrollWheel(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
