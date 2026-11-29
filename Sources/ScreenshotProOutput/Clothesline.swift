import AppKit
import Carbon.HIToolbox
import Combine
import QuartzCore
import ScreenshotProCore

/// The clothesline: the screenshot history hanging along the top of the screen like prints
/// drying in a darkroom. Pointing at the menu bar icon shows a small tab under it; clicking the
/// tab drops the line out from under the menu bar, and clicking it again (its arrow now points
/// up) tucks the line back in.
///
/// Each screenshot hangs from a wooden peg on a rope that runs over a pulley at each end. Window
/// captures, which have a title, hang as instant-camera prints with the title written in the
/// white strip under the picture; other captures hang as plain prints. The arrows at the ends,
/// the Left and Right keys, or a sideways scroll pull the rope along: it runs over the pulleys
/// and the prints swing as it speeds up and slows down. Newest on the left.
///
/// Every filmstrip action works on a print: click to open, Command-click to copy, Shift-click to
/// pick several, drag into any app, right click for every destination, the x on hover removes it.
@MainActor
public enum Clothesline {
    private static var controller: ClotheslineController?
    private static var shared: ClotheslineController {
        if let controller { return controller }
        let made = ClotheslineController()
        controller = made
        return made
    }
    private static var toggle: ClotheslineToggle?

    /// True while the line is down.
    public static var isOpen: Bool { controller?.isOpen == true }

    /// The line's panel while it is down (for the self-test).
    public static var window: NSWindow? { controller?.isOpen == true ? controller?.panel : nil }

    /// The tab under the menu bar icon while it is showing (for the self-test).
    public static var toggleWindow: NSWindow? { toggle?.panel.isVisible == true ? toggle?.panel : nil }

    /// Shows the clothesline tab under `button` (the menu bar item) while the pointer is on it.
    public static func attachToggle(to button: NSView) {
        let made = ClotheslineToggle(button: button)
        made.onClick = { toggleOpen() }
        toggle = made
    }

    /// Hides the hover tab (the menu bar menu is opening).
    public static func menuWillOpen() {
        toggle?.hideUnlessOpen()
    }

    public static func show() {
        shared.open()
        toggle?.lineChanged(open: true)
    }

    public static func close() {
        controller?.close()
        toggle?.lineChanged(open: false)
    }

    /// The tab and the menu item: drops the line or tucks it away.
    public static func toggleOpen() {
        isOpen ? close() : show()
    }

    /// Pulls the line one page along (positive: toward older screenshots).
    public static func slide(pages: Int) {
        controller?.page(pages)
    }

    /// Clicks the print at `index` (for the self-test).
    public static func clickItem(at index: Int, modifiers: NSEvent.ModifierFlags = []) {
        controller?.clickItem(at: index, modifiers: modifiers)
    }

    /// Drops the line at launch when it was down at quit.
    public static func restore() {
        guard SettingsStore.shared.settings.clotheslineOpen else { return }
        show()
    }

    /// Window captures carry the window's own title: those hang as instant-camera prints with
    /// the title under the picture. Other captures are titled with just the frontmost app's
    /// name, which says little about the picture, so they hang as plain prints unless they got
    /// a title of their own.
    nonisolated static func caption(for entry: HistoryEntry) -> String? {
        guard let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              entry.mode == .window || title != entry.appName else { return nil }
        return title
    }
}

// MARK: - Look

/// The sizes of everything on the line for one Small/Medium/Large setting.
struct ClotheslineMetrics: Equatable {
    /// The largest picture (inside the print's border).
    var picture: CGSize
    var border: CGFloat
    /// The deeper bottom strip of an instant-camera print, where its title is written.
    var captionStrip: CGFloat
    var captionFont: CGFloat
    var peg: CGSize
    var gap: CGFloat
    /// Rope height below the panel's top at the pulleys.
    var ropeTop: CGFloat
    /// How far the rope dips in the middle.
    var sag: CGFloat
    var ropeWidth: CGFloat
    var pulleyRadius: CGFloat
    /// Room at the ends for the arrows and pulleys.
    var endInset: CGFloat
    /// Room under the prints for the hint and the count.
    var footer: CGFloat

    static func forSize(_ size: HistoryStripSize) -> ClotheslineMetrics {
        switch size {
        case .small:
            return ClotheslineMetrics(picture: CGSize(width: 124, height: 82), border: 4, captionStrip: 17, captionFont: 11,
                                      peg: CGSize(width: 7, height: 18), gap: 22, ropeTop: 14, sag: 9, ropeWidth: 1.8,
                                      pulleyRadius: 6, endInset: 40, footer: 18)
        case .medium:
            return ClotheslineMetrics(picture: CGSize(width: 196, height: 128), border: 6, captionStrip: 25, captionFont: 14,
                                      peg: CGSize(width: 9, height: 24), gap: 30, ropeTop: 16, sag: 13, ropeWidth: 2.3,
                                      pulleyRadius: 8, endInset: 48, footer: 22)
        case .large:
            return ClotheslineMetrics(picture: CGSize(width: 276, height: 182), border: 8, captionStrip: 33, captionFont: 17,
                                      peg: CGSize(width: 11, height: 30), gap: 38, ropeTop: 18, sag: 17, ropeWidth: 2.8,
                                      pulleyRadius: 10, endInset: 56, footer: 24)
        }
    }

    /// Distance between neighboring pegs.
    var slot: CGFloat { picture.width + 2 * border + gap }
    /// How far a print's top hangs below the rope (the peg bites into it).
    var printDrop: CGFloat { peg.height * 0.45 }
    /// Room around a print for its swing and shadow.
    var swingMargin: CGFloat { 30 }
    /// The panel's height: rope, deepest sag, the tallest print and the footer.
    var panelHeight: CGFloat {
        ropeTop + sag + printDrop + picture.height + 2 * border + captionStrip + swingMargin + footer
    }

    /// The picture's size for an image of `pixelWidth` x `pixelHeight`, fitted into `picture`.
    func pictureSize(pixelWidth: Int, pixelHeight: Int) -> CGSize {
        guard pixelWidth > 0, pixelHeight > 0 else { return CGSize(width: picture.width, height: picture.height * 0.7) }
        let aspect = CGFloat(pixelHeight) / CGFloat(pixelWidth)
        var w = picture.width
        var h = w * aspect
        if h > picture.height {
            h = picture.height
            w = max(picture.width * 0.3, h / aspect)
        }
        return CGSize(width: w.rounded(), height: max(picture.height * 0.25, h).rounded())
    }

    /// The rope's height (y up, panel coordinates) at `x`, for a rope between `left` and
    /// `right` whose ends sit at `top`, dipping `sag` in the middle (a parabola, close to a
    /// real rope's curve at this slack).
    static func ropeY(at x: CGFloat, left: CGFloat, right: CGFloat, top: CGFloat, sag: CGFloat) -> CGFloat {
        let half = max(1, (right - left) / 2)
        let u = min(1, max(-1, (x - (left + half)) / half))
        return top - sag * (1 - u * u)
    }

    /// How far the panel's top reaches up behind the menu bar: the rope ends up 2 pt below it.
    var menuBarTuck: CGFloat { ropeTop - 2 }

    /// Space kept between the screen edge and a print that is fully on the line.
    var edgeMargin: CGFloat { gap }

    /// A print's width on the line (picture plus border).
    func printWidth(pixelWidth: Int, pixelHeight: Int) -> CGFloat {
        pictureSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight).width + 2 * border
    }
}

/// Where the prints hang along the line. When they all fit they hang centered. When there are
/// more, the line starts at the margin and the gaps flex a little so the screen edge cuts the
/// next print about in half: a print peeking in from the edge says there is more along the line.
struct ClotheslineLayout: Equatable {
    /// Peg positions (print centers) before any pull.
    var centers: [CGFloat]
    var widths: [CGFloat]
    var width: CGFloat
    var margin: CGFloat

    init(widths: [CGFloat], width: CGFloat, margin: CGFloat, gap: CGFloat) {
        self.widths = widths
        self.width = width
        self.margin = margin
        centers = []
        guard !widths.isEmpty else { return }
        let total = widths.reduce(0, +) + gap * CGFloat(widths.count - 1)
        var spacing = gap
        var lead = margin
        if total <= width - 2 * margin {
            lead = (width - total) / 2
        } else {
            // The gap that leaves 40% of print k showing at the right edge, for the k whose
            // gap comes closest to the usual one (kept between half and double).
            var best: CGFloat?
            var before: CGFloat = 0
            for k in 1..<widths.count {
                before += widths[k - 1]
                if margin + before + CGFloat(k) * gap * 0.5 > width { break }
                let candidate = (width - 0.4 * widths[k] - margin - before) / CGFloat(k)
                guard candidate >= gap * 0.5, candidate <= gap * 2 else { continue }
                if best == nil || abs(candidate - gap) < abs(best! - gap) { best = candidate }
            }
            spacing = best ?? gap
        }
        var x = lead
        for w in widths {
            centers.append(x + w / 2)
            x += w + spacing
        }
    }

    func left(_ i: Int) -> CGFloat { centers[i] - widths[i] / 2 }
    func right(_ i: Int) -> CGFloat { centers[i] + widths[i] / 2 }

    /// How far the line can be pulled: the last print just inside the right edge.
    var maxOffset: CGFloat {
        guard let last = centers.indices.last else { return 0 }
        return max(0, right(last) + margin - width)
    }

    /// The pull one page away from `offset`: about a screen along, stopping with a print's left
    /// edge at the margin so a whole print leads the view.
    func paged(from offset: CGFloat, pages: Int) -> CGFloat {
        guard pages != 0, !centers.isEmpty else { return offset }
        let step = (width - 2 * margin) * 0.8
        let stops = centers.indices.map { left($0) - margin }
        var target: CGFloat
        if pages > 0 {
            let goal = offset + step * CGFloat(pages)
            target = stops.filter { $0 > offset + 1 && $0 <= goal }.max() ?? goal
        } else {
            let goal = offset + step * CGFloat(pages)
            target = stops.filter { $0 < offset - 1 && $0 >= goal }.min() ?? goal
        }
        return min(maxOffset, max(0, target))
    }

    /// The prints at least partly on screen at `offset`.
    func onScreen(at offset: CGFloat) -> ClosedRange<Int>? {
        let shown = centers.indices.filter { right($0) - offset > 0 && left($0) - offset < width }
        guard let first = shown.first, let last = shown.last else { return nil }
        return first...last
    }
}

/// Darkroom colors (our own palette): twine, pine pegs, warm print paper and a faint safelight.
enum ClotheslinePalette {
    static let twine = NSColor(srgbRed: 0.86, green: 0.78, blue: 0.62, alpha: 1)
    static let twineDark = NSColor(srgbRed: 0.55, green: 0.47, blue: 0.34, alpha: 1)
    static let peg = NSColor(srgbRed: 0.84, green: 0.67, blue: 0.45, alpha: 1)
    static let pegDark = NSColor(srgbRed: 0.52, green: 0.38, blue: 0.22, alpha: 1)
    static let steel = NSColor(srgbRed: 0.72, green: 0.74, blue: 0.77, alpha: 1)
    static let paper = NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1)
    static let ink = NSColor(srgbRed: 0.20, green: 0.20, blue: 0.24, alpha: 1)
    static let safelight = NSColor(srgbRed: 0.85, green: 0.20, blue: 0.14, alpha: 0.10)
}

/// How one print swings, fixed for that print: drawn from a small generator seeded with its
/// capture id, so every print has its own resting tilt, period, damping, reaction to the pull
/// and start delay, and keeps them across relaunches. Kicks come from the same generator.
struct ClotheslineSway: Equatable {
    /// Resting tilt, radians.
    let restAngle: CGFloat
    /// Scales the swing's stiffness: under 1 swings slower and wider.
    let stiffness: CGFloat
    let damping: CGFloat
    /// How strongly the line's pull swings it.
    let coupling: CGFloat
    /// Seconds before it starts swinging when the line drops.
    let delay: CGFloat
    private var generator: SplitMix64

    init(seed: UUID) {
        let u = seed.uuid
        let bytes = [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15]
        // FNV-1a over the id's bytes gives the generator its starting state.
        var g = SplitMix64(state: bytes.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 })
        restAngle = g.uniform(-0.045, 0.045)
        stiffness = g.uniform(0.7, 1.35)
        damping = g.uniform(0.9, 2.0)
        coupling = g.uniform(0.65, 1.35)
        delay = g.uniform(0, 0.28)
        generator = g
    }

    /// The next kick: a size between 0.6 and 1.6 rad/s, either way.
    mutating func nextKick() -> CGFloat {
        let size = generator.uniform(0.6, 1.6)
        return generator.next() & 1 == 0 ? size : -size
    }
}

/// A tiny deterministic random generator (SplitMix64).
struct SplitMix64: Equatable {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in low..<high.
    mutating func uniform(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        low + (high - low) * CGFloat(Double(next() >> 11) / Double(UInt64(1) << 53))
    }
}

// MARK: - Controller

/// Never key, never main: the line never takes the keyboard from the app being typed in.
final class ClotheslinePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    /// The top tucks behind the menu bar on purpose: AppKit would otherwise push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClotheslineController: NSObject, NSMenuDelegate {
    static let animation: TimeInterval = 0.32

    let panel: ClotheslinePanel
    private(set) var isOpen = false
    private let history = CaptureHistory.shared
    private let store = SettingsStore.shared
    private var line: ClotheslineView?
    private var observer: NSObjectProtocol?
    private var keyMonitor: Any?
    private var settingsWatch: AnyCancellable?
    /// Tucks the line away after a quiet spell (Settings: Close the clothesline after).
    private var idleTimer: Timer?
    /// Pinches reach the active app, not this background panel, so they are watched for here
    /// (ours and other apps') and acted on when the pointer is over the line.
    private var pinchMonitors: [Any] = []
    private var pinch: CGFloat = 0
    private var lastActivity = Date()

    private var size: HistoryStripSize { store.settings.historyStripSize }

    override init() {
        panel = ClotheslinePanel(contentRect: CGRect(x: 0, y: 0, width: 800, height: 200),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.title = "Screenshot Clothesline"
        // Over everything, open and save dialogs included, but under menus.
        panel.level = .modalPanel
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Only the rope, pegs and prints show: each draws its own shadow.
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    /// The screen with the menu bar item, else the main screen.
    private var screen: NSScreen? { ClotheslineToggle.menuBarScreen ?? NSScreen.main ?? NSScreen.screens.first }

    /// Down: along the top of the visible area, under the menu bar.
    private func openFrame() -> CGRect {
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let height = ClotheslineMetrics.forSize(size).panelHeight
        // Edge to edge: the line runs off both sides of the screen. The top tucks behind the
        // menu bar so the rope runs right under it, clear of window buttons below.
        let top = visible.maxY + ClotheslineMetrics.forSize(size).menuBarTuck
        return CGRect(x: visible.minX, y: top - height, width: visible.width, height: height)
    }

    /// Tucked: the same frame raised behind the menu bar.
    private func tuckedFrame() -> CGRect {
        openFrame().offsetBy(dx: 0, dy: ClotheslineMetrics.forSize(size).panelHeight * 0.6)
    }

    private func build() {
        let view = ClotheslineView(metrics: .forSize(size), learning: store.settings.clotheslineLearningMode)
        view.onClose = { Clothesline.close() }
        view.onActivity = { [weak self] in self?.noteActivity() }
        view.menuDelegate = self
        panel.contentView = view
        line = view
        view.reload(history.entries, animated: false)
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        store.update { $0.clotheslineOpen = true }
        build()
        startObserving()
        startPinchMonitors()
        startIdleTimer()
        panel.setFrame(tuckedFrame(), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        line?.drop()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.animation
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.25, 0.4, 1)
            panel.animator().setFrame(openFrame(), display: true)
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        store.update { $0.clotheslineOpen = false }
        stopObserving()
        idleTimer?.invalidate()
        idleTimer = nil
        line?.stopAnimating()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.animation * 0.7
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(tuckedFrame(), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen else { return }
                self.panel.orderOut(nil)
                self.panel.contentView = nil
                self.line = nil
            }
        })
    }

    // MARK: Closing by itself

    private func startIdleTimer() {
        lastActivity = Date()
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
    }

    /// Anything the person does with the line starts the quiet spell over.
    func noteActivity() {
        lastActivity = Date()
    }

    private func checkIdle() {
        let delay = store.settings.clotheslineAutoCloseSeconds
        guard isOpen, delay > 0, let line else { return }
        if line.menuOpen || line.isDragging || pointerIsOnLine() {
            lastActivity = Date()
        } else if Date().timeIntervalSince(lastActivity) >= TimeInterval(delay) {
            Clothesline.close()
        }
    }

    /// The pointer is over a print, the wire, an arrow, or the tab under the menu bar icon.
    private func pointerIsOnLine() -> Bool {
        let mouse = NSEvent.mouseLocation
        if let tab = Clothesline.toggleWindow, tab.frame.insetBy(dx: -4, dy: -4).contains(mouse) { return true }
        guard let line, panel.frame.contains(mouse) else { return false }
        let local = line.convert(panel.convertPoint(fromScreen: mouse), from: nil)
        return line.isOnLine(local)
    }

    func page(_ pages: Int) {
        noteActivity()
        line?.page(pages)
    }

    func clickItem(at index: Int, modifiers: NSEvent.ModifierFlags) {
        line?.clickItem(at: index, modifiers: modifiers)
    }

    private func startObserving() {
        observer = NotificationCenter.default.addObserver(forName: CaptureHistory.didChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.line?.reload(self.history.entries, animated: true)
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let window = event.window
            let code = Int(event.keyCode)
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, window === self.panel else { return false }
                switch code {
                case kVK_Escape: Clothesline.close()
                case kVK_LeftArrow: self.page(-1)
                case kVK_RightArrow: self.page(1)
                default: return false
                }
                return true
            }
            return consumed ? nil : event
        }
        var last = (size, store.settings.clotheslineLearningMode)
        settingsWatch = store.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] s in
                MainActor.assumeIsolated {
                    let now = (s.historyStripSize, s.clotheslineLearningMode)
                    guard let self, self.isOpen, now != last else { return }
                    last = now
                    self.build()
                    self.line?.drop()
                    self.panel.setFrame(self.openFrame(), display: true, animate: true)
                }
            }
    }

    /// Pinches go to the active app, not this background panel, so they are read from a
    /// listen-only event tap (which sees every app's gestures and changes nothing), with event
    /// monitors as the fallback when the tap cannot be made.
    private func startPinchMonitors() {
        if startPinchTap() { return }
        let local = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            let used = MainActor.assumeIsolated { self?.pinched(event) ?? false }
            return used ? nil : event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .magnify) { [weak self] event in
            MainActor.assumeIsolated { _ = self?.pinched(event) }
        }
        pinchMonitors = [local, global].compactMap { $0 }
    }

    private var pinchTap: CFMachPort?
    private var pinchTapSource: CFRunLoopSource?

    private func startPinchTap() -> Bool {
        // 29 is the gesture event type; magnify gestures arrive as it.
        let mask: CGEventMask = (1 << 29) | (1 << 30)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ClotheslineController>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { if let tap = me.pinchTap { CGEvent.tapEnable(tap: tap, enable: true) } }
            } else if let ns = NSEvent(cgEvent: event), ns.type == .magnify {
                MainActor.assumeIsolated { _ = me.pinched(ns) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        pinchTap = tap
        pinchTapSource = source
        return true
    }

    private func stopPinchTap() {
        if let tap = pinchTap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source = pinchTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        pinchTap = nil
        pinchTapSource = nil
    }

    /// Pinch out for bigger prints, in for smaller. Returns true when the pinch was over the line.
    private func pinched(_ event: NSEvent) -> Bool {
        guard isOpen, let line, pointerIsOnLine() else { return false }
        noteActivity()
        if event.phase == .began { pinch = 0 }
        pinch += event.magnification
        if abs(pinch) > 0.18 {
            line.stepSize(pinch > 0 ? 1 : -1)
            pinch = 0
        }
        return true
    }

    private func stopObserving() {
        stopPinchTap()
        pinchMonitors.forEach(NSEvent.removeMonitor)
        pinchMonitors = []
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        observer = nil
        keyMonitor = nil
        settingsWatch = nil
    }

    func menuWillOpen(_ menu: NSMenu) { line?.menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { line?.menuOpen = false }
}

// MARK: - The line

/// The panel's content: the rope over its pulleys, the hanging prints and the arrows, floating
/// on a fully transparent panel (clicks between them reach whatever is underneath). Runs a small spring simulation on the display link while anything moves.
@MainActor
final class ClotheslineView: NSView {
    var onClose: (() -> Void)?
    /// A hover, scroll, slide, pinch or click.
    var onActivity: (() -> Void)?
    /// A print is being dragged out.
    private(set) var isDragging = false
    weak var menuDelegate: NSMenuDelegate?
    var menuOpen = false

    let metrics: ClotheslineMetrics
    private let ropeHost = LayerHostView()
    private let ropeLayer = CAShapeLayer()
    private let twistLayer = CAShapeLayer()
    private var pulleys: [CALayer] = []
    private let prints = PrintContainerView()
    private let leftArrow = NSButton()
    private let rightArrow = NSButton()
    /// Smaller and bigger prints: two small magnifying glasses in the bottom-right corner.
    private let zoomOut = ZoomButton(symbol: "minus.magnifyingglass", label: "Smaller prints")
    private let zoomIn = ZoomButton(symbol: "plus.magnifyingglass", label: "Bigger prints")
    private let countLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "No screenshots on the line yet. Captures you take hang here.")
    /// Hints, counts and how-to tooltips, only when Learning mode is on.
    private let learning: Bool

    private var views: [UUID: HangingPrintView] = [:]
    private var order: [UUID] = []
    private var selected: Set<UUID> = []
    private var entries: [HistoryEntry] = []
    private var lineLayout = ClotheslineLayout(widths: [], width: 0, margin: 0, gap: 0)
    /// The vertical travel of the current trackpad swipe, fingers up positive.
    private var swipeUp: CGFloat = 0
    private var swipeSideways: CGFloat = 0
    /// Pinch travel since the last size step.
    private var pinch: CGFloat = 0

    // The simulation: the rope's pull (offset), its target, and a bounce of the sag.
    private var offset: CGFloat = 0
    private var offsetVelocity: CGFloat = 0
    private var offsetAcceleration: CGFloat = 0
    private var targetOffset: CGFloat = 0
    private var bounce: CGFloat = 0
    private var bounceVelocity: CGFloat = 0
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0

    init(metrics: ClotheslineMetrics, learning: Bool) {
        self.metrics = metrics
        self.learning = learning
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: metrics.panelHeight))
        wantsLayer = true

        ropeHost.frame = bounds
        ropeHost.autoresizingMask = [.width, .height]
        ropeLayer.fillColor = nil
        ropeLayer.strokeColor = ClotheslinePalette.twine.cgColor
        ropeLayer.lineWidth = metrics.ropeWidth
        ropeLayer.lineCap = .round
        ropeLayer.shadowColor = NSColor.black.cgColor
        ropeLayer.shadowOpacity = 0.5
        ropeLayer.shadowRadius = 2.5
        ropeLayer.shadowOffset = CGSize(width: 0, height: -2)
        twistLayer.fillColor = nil
        twistLayer.strokeColor = ClotheslinePalette.twineDark.cgColor
        twistLayer.lineWidth = metrics.ropeWidth * 0.55
        twistLayer.lineDashPattern = [NSNumber(value: Double(metrics.ropeWidth * 1.6)),
                                      NSNumber(value: Double(metrics.ropeWidth * 1.6))]
        ropeHost.layer?.addSublayer(ropeLayer)
        ropeHost.layer?.addSublayer(twistLayer)
        for _ in 0..<2 {
            let pulley = Self.makePulley(radius: metrics.pulleyRadius)
            ropeHost.layer?.addSublayer(pulley)
            pulleys.append(pulley)
        }
        addSubview(ropeHost)

        prints.frame = bounds
        prints.autoresizingMask = [.width, .height]
        prints.wantsLayer = true
        addSubview(prints)

        for (button, symbol, tip, action) in [
            (leftArrow, "chevron.left", "Newer (Left Arrow)", #selector(leftClicked)),
            (rightArrow, "chevron.right", "Older (Right Arrow)", #selector(rightClicked)),
        ] {
            let config = NSImage.SymbolConfiguration(pointSize: metrics.endInset * 0.36, weight: .semibold)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
            button.isBordered = false
            button.contentTintColor = NSColor.white.withAlphaComponent(0.92)
            if learning { button.toolTip = tip }
            button.target = self
            button.action = action
            button.wantsLayer = true
            button.layer?.cornerRadius = metrics.endInset * 0.36
            button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
            button.shadow = {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
                shadow.shadowBlurRadius = 4
                return shadow
            }()
            addSubview(button)
        }

        zoomOut.onClick = { [weak self] in self?.stepSize(-1) }
        zoomIn.onClick = { [weak self] in self?.stepSize(1) }
        let sizeIndex = HistoryStripSize.allCases.firstIndex { ClotheslineMetrics.forSize($0) == metrics } ?? 0
        zoomOut.isAvailable = sizeIndex > 0
        zoomIn.isAvailable = sizeIndex < HistoryStripSize.allCases.count - 1
        addSubview(zoomOut)
        addSubview(zoomIn)

        guard learning else { return }
        for label in [countLabel, hintLabel] {
            label.font = .systemFont(ofSize: metrics.footer * 0.5, weight: .medium)
            label.textColor = NSColor.white.withAlphaComponent(0.85)
            label.shadow = {
                let shadow = NSShadow()
                shadow.shadowColor = .black
                shadow.shadowBlurRadius = 3
                return shadow
            }()
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        countLabel.alignment = .right
        hintLabel.stringValue = "Click for options, \u{2318}-click to copy, Shift-click to pick several, drag into any app. \u{2190} \u{2192} pull the line."
        emptyLabel.font = .systemFont(ofSize: metrics.captionFont, weight: .medium)
        emptyLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        emptyLabel.shadow = hintLabel.shadow
        emptyLabel.alignment = .center
        addSubview(emptyLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// `point` (in this view) is on a print, an arrow, or within a finger's width of the wire.
    func isOnLine(_ point: CGPoint) -> Bool {
        if hitTest(convert(point, to: superview)) != nil { return true }
        guard bounds.contains(point) else { return false }
        return abs(point.y - ropeY(at: point.x)) < 10
    }

    /// Only the prints and arrows take the mouse; the rest of the panel is see-through to clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private static func makePulley(radius r: CGFloat) -> CALayer {
        let wheel = CAShapeLayer()
        wheel.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
        let rim = CGMutablePath()
        rim.addEllipse(in: wheel.bounds.insetBy(dx: 0.75, dy: 0.75))
        wheel.path = rim
        wheel.fillColor = NSColor(white: 0.18, alpha: 1).cgColor
        wheel.strokeColor = ClotheslinePalette.steel.cgColor
        wheel.lineWidth = 1.5
        let spokes = CAShapeLayer()
        spokes.frame = wheel.bounds
        let path = CGMutablePath()
        for i in 0..<3 {
            let a = CGFloat(i) * .pi / 3
            path.move(to: CGPoint(x: r + cos(a) * r * 0.75, y: r + sin(a) * r * 0.75))
            path.addLine(to: CGPoint(x: r - cos(a) * r * 0.75, y: r - sin(a) * r * 0.75))
        }
        spokes.path = path
        spokes.strokeColor = ClotheslinePalette.steel.withAlphaComponent(0.8).cgColor
        spokes.lineWidth = 1
        wheel.addSublayer(spokes)
        let hub = CAShapeLayer()
        hub.path = CGPath(ellipseIn: CGRect(x: r - r * 0.25, y: r - r * 0.25, width: r * 0.5, height: r * 0.5), transform: nil)
        hub.fillColor = ClotheslinePalette.steel.cgColor
        wheel.addSublayer(hub)
        wheel.shadowOpacity = 0.4
        wheel.shadowRadius = 2
        wheel.shadowOffset = CGSize(width: 0, height: -1)
        return wheel
    }

    // MARK: Geometry

    /// The rope's ends, at the tops of the pulleys.
    /// The pulleys sit past the screen edges, out of view: the line just runs off both sides.
    private var ropeLeft: CGFloat { -metrics.slot * 0.6 }
    private var ropeRight: CGFloat { bounds.width + metrics.slot * 0.6 }
    private var ropeTop: CGFloat { bounds.height - metrics.ropeTop }
    private var visibleWidth: CGFloat { bounds.width - 2 * metrics.edgeMargin }

    private func ropeY(at x: CGFloat) -> CGFloat {
        ClotheslineMetrics.ropeY(at: x, left: ropeLeft, right: ropeRight, top: ropeTop, sag: metrics.sag * (1 + bounce))
    }

    private var maxOffset: CGFloat { lineLayout.maxOffset }

    /// Lays the prints out again for the current width and entries.
    private func relayout() {
        let widths = order.map { id in
            entries.first { $0.id == id }.map { metrics.printWidth(pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight) }
                ?? metrics.picture.width
        }
        lineLayout = ClotheslineLayout(widths: widths, width: bounds.width, margin: metrics.edgeMargin, gap: metrics.gap)
    }

    /// Where the peg of the print at `index` sits along the line, before the pull.
    private func slotX(_ index: Int) -> CGFloat {
        lineLayout.centers.indices.contains(index) ? lineLayout.centers[index] : bounds.width + metrics.slot
    }

    override func layout() {
        super.layout()
        let arrow = metrics.endInset * 0.72
        let bandMid = ropeTop - metrics.sag * 0.5 - metrics.printDrop - metrics.picture.height * 0.5
        leftArrow.frame = CGRect(x: metrics.edgeMargin * 0.5, y: bandMid - arrow / 2, width: arrow, height: arrow)
        rightArrow.frame = CGRect(x: bounds.width - metrics.edgeMargin * 0.5 - arrow, y: bandMid - arrow / 2,
                                  width: arrow, height: arrow)
        let zoom = ZoomButton.size
        zoomIn.frame = CGRect(x: bounds.width - metrics.edgeMargin - zoom, y: 4, width: zoom, height: zoom)
        zoomOut.frame = zoomIn.frame.offsetBy(dx: -(zoom + 6), dy: 0)
        let footerY = metrics.footer * 0.2
        let labelHeight = metrics.footer * 0.75
        countLabel.frame = CGRect(x: bounds.width - metrics.edgeMargin - 2 * ZoomButton.size - 172, y: footerY, width: 160, height: labelHeight)
        hintLabel.frame = CGRect(x: metrics.edgeMargin, y: footerY, width: max(0, bounds.width - 2 * metrics.edgeMargin - 170),
                                 height: labelHeight)
        hintLabel.isHidden = metrics.picture.width < 150
        emptyLabel.frame = CGRect(x: metrics.edgeMargin, y: bandMid - 12, width: visibleWidth, height: 24)
        relayout()
        clampTarget()
        updateControls()
        placeEverything()
    }

    // MARK: Content

    func reload(_ newEntries: [HistoryEntry], animated: Bool) {
        entries = newEntries
        let ids = newEntries.map(\.id)
        let gone = Set(views.keys).subtracting(ids)
        for id in gone {
            guard let view = views.removeValue(forKey: id) else { continue }
            if animated {
                view.fallAway()
            } else {
                view.removeFromSuperview()
            }
        }
        selected.formIntersection(ids)
        order = ids
        relayout()
        for (index, entry) in newEntries.enumerated() {
            if views[entry.id] != nil { continue }
            let view = makePrint(for: entry)
            view.x = slotX(index)
            if animated {
                // A new print is pegged on: it drops in from above, swinging, and develops.
                view.drop = metrics.panelHeight * 0.5
                view.kick(strength: 2, delay: 0)
                view.develop()
            }
            views[entry.id] = view
            prints.addSubview(view)
        }
        order = ids
        emptyLabel.isHidden = !ids.isEmpty
        clampTarget()
        updateControls()
        if animated { startAnimating() } else { placeEverything() }
    }

    private func makePrint(for entry: HistoryEntry) -> HangingPrintView {
        let view = HangingPrintView(entry: entry, thumbnail: history.thumbnail(for: entry),
                                    fileURL: history.fileURL(for: entry), metrics: metrics, learning: learning)
        view.isSelected = selected.contains(entry.id)
        view.onClick = { [weak self, weak view] modifiers in
            guard let self, let view else { return }
            self.onActivity?()
            let flash: (String) -> Void = { [weak view] in view?.flash($0) }
            switch HistoryStrip.clickAction(for: modifiers) {
            case .open:
                self.clearSelection()
                HistoryItemActions.open(entry, flash: flash)
            case .copy:
                HistoryItemActions.copy(entry, flash: flash)
            case .toggleSelection:
                if self.selected.remove(entry.id) == nil { self.selected.insert(entry.id) }
                view.isSelected = self.selected.contains(entry.id)
            }
        }
        view.onNudge = { [weak self] in
            self?.onActivity?()
            self?.startAnimating()
        }
        view.onDragging = { [weak self] active in
            self?.isDragging = active
            self?.onActivity?()
        }
        view.dragFiles = { [weak self] in self?.dragFiles(from: entry) ?? [] }
        view.onDelete = { CaptureHistory.shared.remove(entry.id) }
        view.menuProvider = { [weak self, weak view] in
            guard let self else { return nil }
            let menu = HistoryItemActions.menu(for: entry, delegate: self.menuDelegate) { [weak view] in view?.flash($0) }
            menu.addItem(.separator())
            menu.addItem(self.sizeMenuItem())
            return menu
        }
        return view
    }

    private var history: CaptureHistory { CaptureHistory.shared }

    private func clearSelection() {
        selected.removeAll()
        views.values.forEach { $0.isSelected = false }
    }

    private func dragFiles(from entry: HistoryEntry) -> [ImageFileDrag.File] {
        let picked = selected.contains(entry.id) ? entries.filter { selected.contains($0.id) } : [entry]
        return picked.map { ImageFileDrag.File(url: history.fileURL(for: $0), preview: history.thumbnail(for: $0)) }
    }

    func clickItem(at index: Int, modifiers: NSEvent.ModifierFlags) {
        guard order.indices.contains(index) else { return }
        views[order[index]]?.onClick?(modifiers)
    }

    private func updateControls() {
        let n = order.count
        let shown = lineLayout.onScreen(at: targetOffset)
        let first = (shown?.lowerBound ?? 0) + 1, last = (shown?.upperBound ?? -1) + 1
        countLabel.stringValue = n == 0 ? "" : n <= last - first + 1 ? "\(n) on the line" : "\(first)-\(last) of \(n)"
        leftArrow.isEnabled = targetOffset > 0.5
        rightArrow.isEnabled = targetOffset < maxOffset - 0.5
        // Only where there is more to see.
        for arrow in [leftArrow, rightArrow] {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                arrow.animator().alphaValue = arrow.isEnabled ? 1 : 0
            }
        }
    }

    // MARK: Pulling the line

    @objc private func leftClicked() { page(-1) }
    @objc private func rightClicked() { page(1) }

    func page(_ pages: Int) {
        onActivity?()
        targetOffset = lineLayout.paged(from: targetOffset, pages: pages)
        updateControls()
        startAnimating()
    }

    private func clampTarget() {
        targetOffset = min(maxOffset, max(0, targetOffset))
    }

    /// Command-scrolling over the line (or pinching, see the controller) steps through Small,
    /// Medium and Large without taking the keyboard from the app being typed in.
    func stepSize(_ step: Int) {
        onActivity?()
        let all = HistoryStripSize.allCases
        let current = all.firstIndex { ClotheslineMetrics.forSize($0) == metrics } ?? 0
        let next = min(all.count - 1, max(0, current + step))
        guard next != current else { return }
        SettingsStore.shared.update { $0.historyStripSize = all[next] }
    }

    override func scrollWheel(with event: NSEvent) {
        onActivity?()
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        if event.modifierFlags.contains(.command) {
            guard event.momentumPhase == [] else { return }
            let up = event.isDirectionInvertedFromDevice ? -dy : dy
            guard event.hasPreciseScrollingDeltas else {
                // A mouse wheel: one notch, one size.
                if up != 0 { stepSize(up > 0 ? 1 : -1) }
                return
            }
            if event.phase == .began { pinch = 0 }
            pinch += up / 300
            if abs(pinch) > 0.18 {
                stepSize(pinch > 0 ? 1 : -1)
                pinch = 0
            }
            return
        }
        if event.hasPreciseScrollingDeltas {
            // A two-finger swipe up sends the line back up into the menu bar.
            if event.phase == .began { swipeUp = 0; swipeSideways = 0 }
            swipeUp += event.isDirectionInvertedFromDevice ? -dy : dy
            swipeSideways += abs(dx)
            if swipeUp > 40, swipeUp > swipeSideways * 1.5 {
                swipeUp = -.infinity  // once per swipe
                onClose?()
                return
            }
            // Mostly vertical travel is not a pull.
            if abs(dy) > abs(dx) { return }
        }
        var delta = abs(dx) >= abs(dy) ? -dx : -dy
        if !event.hasPreciseScrollingDeltas { delta *= 12 }
        targetOffset = min(maxOffset, max(0, targetOffset + delta))
        updateControls()
        startAnimating()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = menuDelegate
        menu.addItem(sizeMenuItem())
        if !order.isEmpty {
            let clear = NSMenuItem(title: "Clear All", action: nil, keyEquivalent: "")
            let confirm = NSMenu()
            let count = order.count
            confirm.addItem(MenuAction(title: "Remove \(count) Screenshot\(count == 1 ? "" : "s") from History",
                                       symbol: "trash") {
                CaptureHistory.shared.clear()
            }.item)
            clear.submenu = confirm
            menu.addItem(clear)
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction(title: "Tuck the Line Away", symbol: "chevron.up") { [weak self] in
            self?.onClose?()
        }.item)
        return menu
    }

    /// Size: Small, Medium, Large (the same setting as in Settings).
    private func sizeMenuItem() -> NSMenuItem {
        let sizes = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        for size in HistoryStripSize.allCases {
            let item = MenuAction(title: size.displayName, symbol: nil) {
                SettingsStore.shared.update { $0.historyStripSize = size }
            }.item
            item.state = ClotheslineMetrics.forSize(size) == metrics ? .on : .off
            sizeMenu.addItem(item)
        }
        sizes.submenu = sizeMenu
        return sizes
    }

    // MARK: Simulation

    /// The line jolts as it drops: the sag stretches and springs back, the prints swing.
    func drop() {
        bounce = 0.9
        bounceVelocity = 0
        for view in views.values {
            view.kick(strength: 1, delay: view.sway.delay)
        }
        startAnimating()
    }

    func startAnimating() {
        guard link == nil, window != nil else { placeEverything(); return }
        let made = displayLink(target: self, selector: #selector(tick(_:)))
        made.add(to: .main, forMode: .common)
        link = made
        lastTick = 0
    }

    func stopAnimating() {
        link?.invalidate()
        link = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopAnimating() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let elapsed = lastTick == 0 ? 1.0 / 60 : min(1.0 / 20, now - lastTick)
        lastTick = now
        let steps = max(1, Int((elapsed * 240).rounded()))
        let dt = CGFloat(elapsed) / CGFloat(steps)
        var moving = false
        for _ in 0..<steps { moving = step(dt) }
        placeEverything()
        if !moving { stopAnimating() }
    }

    /// One step of the springs. Returns false once everything has come to rest.
    private func step(_ dt: CGFloat) -> Bool {
        // The rope follows its target on a firm, just-damped spring: it glides, no overshoot.
        let kPull: CGFloat = 70, cPull: CGFloat = 2 * sqrt(70)
        offsetAcceleration = kPull * (targetOffset - offset) - cPull * offsetVelocity
        offsetVelocity += offsetAcceleration * dt
        offset += offsetVelocity * dt
        // The sag bounces after the drop.
        let bounceAcceleration = -160 * bounce - 7 * bounceVelocity
        bounceVelocity += bounceAcceleration * dt
        bounce += bounceVelocity * dt

        var moving = abs(targetOffset - offset) > 0.2 || abs(offsetVelocity) > 0.5
            || abs(bounce) > 0.002 || abs(bounceVelocity) > 0.01
        for (index, id) in order.enumerated() {
            guard let view = views[id] else { continue }
            if view.step(dt, slotX: slotX(index), lineAcceleration: offsetAcceleration) { moving = true }
        }
        return moving
    }

    private func placeEverything() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The rope, sampled along its curve.
        let path = CGMutablePath()
        let samples = 48
        for i in 0...samples {
            let x = ropeLeft + (ropeRight - ropeLeft) * CGFloat(i) / CGFloat(samples)
            let point = CGPoint(x: x, y: ropeY(at: x))
            i == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        ropeLayer.path = path
        twistLayer.path = path
        // The twist runs along with the pull, and the pulleys turn.
        twistLayer.lineDashPhase = offset
        let r = metrics.pulleyRadius
        for (i, pulley) in pulleys.enumerated() {
            let x = i == 0 ? ropeLeft : ropeRight
            pulley.position = CGPoint(x: x, y: ropeTop - r + metrics.ropeWidth * 0.5)
            pulley.setAffineTransform(CGAffineTransform(rotationAngle: -offset / r))
        }
        CATransaction.commit()
        for view in views.values {
            let screenX = view.x - offset
            view.place(at: CGPoint(x: screenX, y: ropeY(at: screenX)))
        }
    }
}

/// A small magnifying-glass button: a dark disc with a light rim that reads on any background,
/// turning green under the pointer.
final class ZoomButton: NSView {
    static let size: CGFloat = 28
    var onClick: (() -> Void)?
    /// False at the smallest (or largest) size: it fades further and does nothing.
    var isAvailable = true { didSet { updateLook() } }
    private let icon = NSImageView()
    private var hovering = false { didSet { updateLook() } }

    init(symbol: String, label: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        layer?.cornerRadius = Self.size / 2
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        icon.contentTintColor = .white
        icon.frame = bounds
        icon.autoresizingMask = [.width, .height]
        addSubview(icon)
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
            shadow.shadowBlurRadius = 3
            return shadow
        }()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func updateLook() {
        let lit = hovering && isAvailable
        layer?.backgroundColor = (lit ? HistoryStripController.accent : NSColor.black.withAlphaComponent(0.62)).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        alphaValue = isAvailable ? 1 : 0.35
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard isAvailable, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }
}

/// A plain host for layers we draw ourselves; never takes the mouse.
final class LayerHostView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Holds the prints; clicks at the ends (where the prints fade out) fall through to the arrows.
final class PrintContainerView: NSView {
    var inset: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard local.x >= inset, local.x <= bounds.width - inset else { return nil }
        // Empty space between the prints is not ours: the click goes to what is underneath.
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

// MARK: - A hanging print

/// One screenshot on the line: a print (or an instant-camera print with its title) held by a
/// wooden peg, swinging about the peg. The view itself stays upright for clicks and drags; the
/// print is drawn in a layer that rotates about the peg.
@MainActor
final class HangingPrintView: NSView, NSDraggingSource {
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    var onDelete: (() -> Void)?
    var onNudge: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var dragFiles: (() -> [ImageFileDrag.File])?
    /// True when a drag out starts, false when it ends.
    var onDragging: ((Bool) -> Void)?
    var isHovering = false { didSet { if isHovering != oldValue { updateHighlight() } } }
    var isSelected = false { didSet { if isSelected != oldValue { updateHighlight() } } }

    // The simulation: where the peg sits along the line, how far above the line a print being
    // pegged on still is, and the swing.
    var x: CGFloat = 0
    var xVelocity: CGFloat = 0
    var drop: CGFloat = 0
    var dropVelocity: CGFloat = 0
    var angle: CGFloat
    var angleVelocity: CGFloat = 0
    /// This print's own way of swinging, seeded from its capture id.
    private(set) var sway: ClotheslineSway
    private var restAngle: CGFloat { sway.restAngle }
    /// Heavier prints swing a little slower; each print also has its own period.
    private let swingStiffness: CGFloat
    /// A swing waiting to start (the prints do not all jolt at once).
    private var pendingKick: (velocity: CGFloat, delay: CGFloat)?

    private let entry: HistoryEntry
    private let fileURL: URL
    private let thumbnail: NSImage?
    private let metrics: ClotheslineMetrics
    private let host = LayerHostView()
    private let swing = CALayer()
    private let paper = CALayer()
    private let picture = CALayer()
    private let highlight = CALayer()
    /// A white wash over the picture that brightens it about 10% under the pointer.
    private let brighten = CALayer()
    private let flashLayer = CATextLayer()
    private let checkLayer = CALayer()
    private let deleteButton: NSButton
    /// Where the peg grips the rope, in this view's coordinates.
    private let pivot: CGPoint
    private let printSize: CGSize
    private var downPoint: CGPoint?
    private var dragged = false
    private var flashGeneration = 0

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    init(entry: HistoryEntry, thumbnail: NSImage?, fileURL: URL, metrics: ClotheslineMetrics, learning: Bool) {
        self.entry = entry
        self.fileURL = fileURL
        self.thumbnail = thumbnail
        self.metrics = metrics
        sway = ClotheslineSway(seed: entry.id)
        angle = sway.restAngle
        let symbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove from history")!
        deleteButton = NSButton(image: symbol, target: nil, action: nil)

        let caption = Clothesline.caption(for: entry)
        let pictureSize = metrics.pictureSize(pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight)
        let border = metrics.border
        let bottom = caption == nil ? border : metrics.captionStrip
        printSize = CGSize(width: pictureSize.width + 2 * border, height: pictureSize.height + border + bottom)
        swingStiffness = (30 + 22 * (1 - min(1, printSize.height / (metrics.picture.height + 2 * border + metrics.captionStrip))))
            * sway.stiffness
        let margin = metrics.swingMargin
        let pegAbove = metrics.peg.height * 0.3 + 2
        let size = CGSize(width: printSize.width + 2 * margin, height: pegAbove + metrics.printDrop + printSize.height + margin)
        pivot = CGPoint(x: size.width / 2, y: size.height - pegAbove)
        super.init(frame: CGRect(origin: .zero, size: size))

        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        swing.bounds = bounds
        swing.anchorPoint = CGPoint(x: pivot.x / size.width, y: pivot.y / size.height)
        swing.position = pivot
        host.layer?.addSublayer(swing)

        // The print: paper, picture, and the title on an instant-camera print.
        let printTop = pivot.y - metrics.printDrop
        paper.frame = CGRect(x: margin, y: printTop - printSize.height, width: printSize.width, height: printSize.height)
        paper.backgroundColor = ClotheslinePalette.paper.cgColor
        paper.cornerRadius = caption == nil ? 1 : 2
        // Two shadows: a soft, wide one cast down onto whatever is behind, and a close, darker
        // one where the print almost touches it.
        let cast = CALayer()
        cast.frame = paper.frame
        cast.shadowPath = CGPath(rect: cast.bounds, transform: nil)
        cast.shadowColor = NSColor.black.cgColor
        cast.shadowOpacity = 0.42
        cast.shadowRadius = 16
        cast.shadowOffset = CGSize(width: 0, height: -14)
        swing.addSublayer(cast)
        paper.shadowPath = CGPath(rect: paper.bounds, transform: nil)
        paper.shadowColor = NSColor.black.cgColor
        paper.shadowOpacity = 0.5
        paper.shadowRadius = 3
        paper.shadowOffset = CGSize(width: 0, height: -2)
        swing.addSublayer(paper)

        picture.frame = CGRect(x: border, y: bottom, width: pictureSize.width, height: pictureSize.height)
        picture.contents = thumbnail
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.minificationFilter = .trilinear
        picture.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        picture.borderColor = NSColor.black.withAlphaComponent(0.12).cgColor
        picture.borderWidth = 0.5
        paper.addSublayer(picture)

        if let caption {
            let text = CATextLayer()
            let font = NSFont(name: "Noteworthy-Bold", size: metrics.captionFont)
                ?? NSFont(name: "MarkerFelt-Thin", size: metrics.captionFont)
                ?? .systemFont(ofSize: metrics.captionFont, weight: .medium)
            text.font = font
            text.fontSize = metrics.captionFont
            text.string = caption
            text.foregroundColor = ClotheslinePalette.ink.cgColor
            text.alignmentMode = .center
            text.truncationMode = .end
            text.isWrapped = false
            text.contentsScale = 2
            let lineHeight = metrics.captionFont * 1.45
            text.frame = CGRect(x: border, y: (bottom - lineHeight) / 2 + 1, width: pictureSize.width, height: lineHeight)
            paper.addSublayer(text)
        }

        brighten.frame = picture.bounds
        brighten.backgroundColor = NSColor.white.cgColor
        brighten.opacity = 0
        picture.addSublayer(brighten)

        // The hover and selection ring: a bold green border with a soft green glow around it.
        highlight.frame = paper.bounds.insetBy(dx: -3, dy: -3)
        highlight.cornerRadius = 5
        highlight.borderColor = HistoryStripController.accent.cgColor
        highlight.borderWidth = 0
        highlight.shadowColor = HistoryStripController.accent.cgColor
        highlight.shadowOffset = .zero
        highlight.shadowRadius = 9
        highlight.shadowOpacity = 0
        paper.addSublayer(highlight)

        if let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Selected")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                .applying(.init(paletteColors: [.white, HistoryStripController.accent]))) {
            checkLayer.contents = check
            checkLayer.contentsGravity = .resizeAspect
            checkLayer.frame = CGRect(x: border + 3, y: paper.bounds.height - border - 21, width: 18, height: 18)
            checkLayer.isHidden = true
            paper.addSublayer(checkLayer)
        }

        flashLayer.fontSize = metrics.captionFont * 0.95
        flashLayer.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        flashLayer.foregroundColor = NSColor.white.cgColor
        flashLayer.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        flashLayer.cornerRadius = 6
        flashLayer.alignmentMode = .center
        flashLayer.contentsScale = 2
        flashLayer.opacity = 0
        paper.addSublayer(flashLayer)

        swing.addSublayer(Self.makePeg(metrics.peg, at: pivot))
        swing.setAffineTransform(CGAffineTransform(rotationAngle: angle))

        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.isBordered = false
        deleteButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.7)]))
        deleteButton.toolTip = "Remove from history"
        deleteButton.isHidden = true
        deleteButton.frame = CGRect(x: paper.frame.maxX - 22, y: paper.frame.maxY - 24, width: 20, height: 20)
        addSubview(deleteButton)

        let date = Self.dateFormatter.string(from: entry.date)
        var tip = entry.title ?? entry.mode.displayName
        if let app = entry.appName, app != tip { tip += " (\(app))" }
        toolTip = "\(tip)\n\(date), \(entry.pixelWidth) x \(entry.pixelHeight) px"
            + (learning ? "\nClick for options, \u{2318}-click to copy, Shift-click to pick several" : "")
        setAccessibilityRole(.button)
        setAccessibilityLabel("Screenshot \(date), \(tip)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A wooden peg (our own drawing): two pine jaws, the slit between them and a steel spring.
    private static func makePeg(_ size: CGSize, at pivot: CGPoint) -> CALayer {
        let peg = CALayer()
        peg.bounds = CGRect(origin: .zero, size: size)
        // The rope runs through the peg about a third of the way down.
        peg.anchorPoint = CGPoint(x: 0.5, y: 0.7)
        peg.position = pivot
        let body = CAShapeLayer()
        body.frame = peg.bounds
        body.path = CGPath(roundedRect: peg.bounds, cornerWidth: size.width * 0.35, cornerHeight: size.width * 0.35,
                           transform: nil)
        body.fillColor = ClotheslinePalette.peg.cgColor
        body.strokeColor = ClotheslinePalette.pegDark.cgColor
        body.lineWidth = 0.75
        peg.addSublayer(body)
        let slit = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: size.width / 2, y: 1))
        path.addLine(to: CGPoint(x: size.width / 2, y: size.height * 0.55))
        slit.path = path
        slit.strokeColor = ClotheslinePalette.pegDark.cgColor
        slit.lineWidth = 0.8
        peg.addSublayer(slit)
        let spring = CAShapeLayer()
        let s = size.width * 0.9
        spring.path = CGPath(roundedRect: CGRect(x: (size.width - s) / 2, y: size.height * 0.58, width: s, height: s * 0.55),
                             cornerWidth: s * 0.25, cornerHeight: s * 0.25, transform: nil)
        spring.fillColor = ClotheslinePalette.steel.cgColor
        spring.strokeColor = NSColor(white: 0.35, alpha: 1).cgColor
        spring.lineWidth = 0.5
        peg.addSublayer(spring)
        peg.shadowOpacity = 0.55
        peg.shadowRadius = 2.5
        peg.shadowOffset = CGSize(width: 0, height: -3)
        return peg
    }

    // MARK: Motion

    /// Puts the peg at `ropePoint` (container coordinates) and turns the print to its swing.
    func place(at ropePoint: CGPoint) {
        let origin = CGPoint(x: (ropePoint.x - pivot.x).rounded(), y: (ropePoint.y - pivot.y + drop).rounded())
        if frame.origin != origin { setFrameOrigin(origin) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swing.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
    }

    /// One spring step: the peg slides to its slot, a new print settles onto the rope, and the
    /// print swings like a pendulum driven by how hard the line speeds up or slows down.
    /// Returns true while still moving.
    func step(_ dt: CGFloat, slotX: CGFloat, lineAcceleration: CGFloat) -> Bool {
        let kSlide: CGFloat = 70, cSlide: CGFloat = 2 * sqrt(70)
        let slideAcceleration = kSlide * (slotX - x) - cSlide * xVelocity
        xVelocity += slideAcceleration * dt
        x += xVelocity * dt

        let dropAcceleration = -260 * drop - 18 * dropVelocity
        dropVelocity += dropAcceleration * dt
        drop += dropVelocity * dt
        if drop < 0 {
            // The rope catches it: a little kick into the swing.
            angleVelocity += dropVelocity * 0.002 * (angle >= restAngle ? 1 : -1)
            drop = 0
            dropVelocity = -dropVelocity * 0.25
        }

        // The peg's acceleration on screen: the slide, minus the pull.
        let pegAcceleration = slideAcceleration - lineAcceleration
        // A pendulum lags behind its pivot: the print's bottom swings the other way.
        if let kick = pendingKick {
            let left = kick.delay - dt
            if left <= 0 {
                angleVelocity += kick.velocity
                pendingKick = nil
            } else {
                pendingKick = (kick.velocity, left)
            }
        }
        let angleAcceleration = -swingStiffness * (angle - restAngle) - sway.damping * angleVelocity
            - 0.00022 * sway.coupling * pegAcceleration
        angleVelocity += angleAcceleration * dt
        angle = min(0.6, max(-0.6, angle + angleVelocity * dt))

        return abs(slotX - x) > 0.2 || abs(xVelocity) > 0.5 || drop > 0.2 || abs(dropVelocity) > 1
            || abs(angle - restAngle) > 0.0015 || abs(angleVelocity) > 0.006 || pendingKick != nil
    }

    /// Sets the print swinging: `strength` scales this print's own kick (its size and direction
    /// come from its seeded generator, so each print swings its own way), after `delay` seconds.
    func kick(strength: CGFloat, delay: CGFloat) {
        let velocity = sway.nextKick() * strength
        if delay <= 0 {
            angleVelocity += velocity
        } else {
            pendingKick = (velocity, delay)
        }
    }

    /// The picture fades in on a fresh print, like a print coming up in the developer.
    func develop() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.05
        fade.toValue = 1
        fade.duration = 1.4
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        picture.add(fade, forKey: "develop")
    }

    /// A removed print drops off the line, then leaves it.
    func fallAway() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            animator().alphaValue = 0
            animator().setFrameOrigin(CGPoint(x: frame.origin.x, y: frame.origin.y - 40))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        })
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !deleteButton.isHidden, deleteButton.frame.contains(local) { return deleteButton }
        // Only the paper (and the peg) take the mouse, not the swing margin around it.
        return paper.frame.insetBy(dx: -2, dy: -2).union(CGRect(x: pivot.x - 8, y: pivot.y - 12, width: 16, height: 18))
            .contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: paper.frame, options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        // A touch sets it swinging a little.
        kick(strength: 0.3, delay: 0)
        onNudge?()
    }

    override func mouseExited(with event: NSEvent) { isHovering = false }

    private func updateHighlight() {
        deleteButton.isHidden = !isHovering
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        let lit = isSelected || isHovering
        highlight.borderWidth = isSelected ? 5 : isHovering ? 4 : 0
        highlight.shadowOpacity = lit ? 0.95 : 0
        brighten.opacity = isHovering ? 0.1 : 0
        checkLayer.isHidden = !isSelected
        CATransaction.commit()
    }

    override func resetCursorRects() {
        addCursorRect(paper.frame, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, !dragged else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragged = true
        let files = dragFiles?() ?? [ImageFileDrag.File(url: fileURL, preview: thumbnail)]
        let size = ImageFileDrag.fitted(thumbnail?.size ?? paper.frame.size, maxSide: 160)
        let frame = CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
        onDragging?(true)
        ImageFileDrag.begin(files, frame: frame, from: self, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        guard downPoint != nil, !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?(event.modifierFlags)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }

    @objc private func deleteClicked() {
        onDelete?()
    }

    /// Shows `text` over the print for a moment.
    func flash(_ text: String) {
        let font = NSFont.systemFont(ofSize: flashLayer.fontSize, weight: .semibold)
        let width = min(paper.bounds.width - 8, (text as NSString).size(withAttributes: [.font: font]).width + 18)
        let height = flashLayer.fontSize * 1.7
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flashLayer.string = text
        flashLayer.frame = CGRect(x: (paper.bounds.width - width) / 2, y: picture.frame.midY - height / 2,
                                  width: width, height: height)
        flashLayer.opacity = 1
        CATransaction.commit()
        flashGeneration += 1
        let generation = flashGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, self.flashGeneration == generation else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.3)
            self.flashLayer.opacity = 0
            CATransaction.commit()
        }
    }

    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                     operation: NSDragOperation) {
        MainActor.assumeIsolated { onDragging?(false) }
    }
}

// MARK: - The menu bar tab

/// The small tab under the menu bar icon: it shows while the pointer is on the icon (or on the
/// tab), and stays while the line is down. Its arrow points down to drop the line, up to tuck it.
@MainActor
final class ClotheslineToggle: NSResponder {
    static let tabSize = CGSize(width: 38, height: 17)
    static let hideDelay: TimeInterval = 0.5

    /// The screen of the menu bar item, while one is attached.
    static weak var menuBarButton: NSView?
    static var menuBarScreen: NSScreen? { menuBarButton?.window?.screen }

    let panel: NSPanel
    var onClick: (() -> Void)?
    private weak var button: NSView?
    private let tab: ClotheslineTabView
    private var timer: Timer?
    private var lastInside = Date()
    private var lineOpen = false
    private var scrollMonitors: [Any] = []
    /// Fingers-down travel of the current swipe over the icon (negative: up).
    private var swipe: CGFloat = 0
    private var swipeDone = false

    init(button: NSView) {
        self.button = button
        Self.menuBarButton = button
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.tabSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        tab = ClotheslineTabView(frame: CGRect(origin: .zero, size: Self.tabSize))
        super.init()
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = tab
        tab.onClick = { [weak self] in self?.onClick?() }
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
        // A two-finger swipe down over the icon (or the tab) drops the line; up tucks it away.
        // Scrolls over the menu bar may go to the active app, so other apps' are watched too.
        let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let used = MainActor.assumeIsolated { self?.scrolled(event) ?? false }
            return used ? nil : event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { _ = self?.scrolled(event) }
        }
        scrollMonitors = [local, global].compactMap { $0 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseEntered(with event: NSEvent) {
        show()
    }

    /// The icon's frame on screen, with the tab under it.
    private var iconArea: CGRect? {
        guard let button, let window = button.window else { return nil }
        var area = window.convertToScreen(button.convert(button.bounds, to: nil))
        if panel.isVisible { area = area.union(panel.frame) }
        return area.insetBy(dx: -2, dy: -2)
    }

    /// Returns true when the scroll was over the icon (and so was ours).
    private func scrolled(_ event: NSEvent) -> Bool {
        guard let area = iconArea, area.contains(NSEvent.mouseLocation) else { return false }
        guard event.momentumPhase == [] else { return true }
        let dy = event.scrollingDeltaY
        // Fingers moving down: positive with natural scrolling, negative without.
        let down = event.isDirectionInvertedFromDevice ? dy : -dy
        if !event.hasPreciseScrollingDeltas {
            // A mouse wheel: one notch is enough.
            if down != 0 { act(down > 0) }
            return true
        }
        if event.phase == .began { swipe = 0; swipeDone = false }
        swipe += down
        if !swipeDone, abs(swipe) > 24 {
            swipeDone = true
            act(swipe > 0)
        }
        return true
    }

    private func act(_ down: Bool) {
        if down != lineOpen { onClick?() }
    }

    override func mouseExited(with event: NSEvent) {
        lastInside = Date()
    }

    /// Right under the icon, at the top of the visible area.
    private func tabFrame() -> CGRect? {
        guard let button, let window = button.window else { return nil }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let top = window.screen?.visibleFrame.maxY ?? icon.minY
        return CGRect(x: (icon.midX - Self.tabSize.width / 2).rounded(), y: top - Self.tabSize.height,
                      width: Self.tabSize.width, height: Self.tabSize.height)
    }

    func show() {
        guard let frame = tabFrame() else { return }
        lastInside = Date()
        tab.pointsUp = lineOpen
        panel.setFrame(frame, display: true)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
        startTimer()
    }

    func hideUnlessOpen() {
        guard !lineOpen else { return }
        hide()
    }

    private func hide() {
        stopTimer()
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timer == nil, !self.lineOpen else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    /// The line dropped or was tucked: the tab stays (arrow up) while it is down.
    func lineChanged(open: Bool) {
        lineOpen = open
        tab.pointsUp = open
        if open {
            show()
        } else {
            lastInside = Date()
            startTimer()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func checkPointer() {
        if lineOpen {
            // Keep it with the icon (the menu bar can move it when other items come and go).
            if let frame = tabFrame(), frame != panel.frame { panel.setFrame(frame, display: true) }
            return
        }
        let mouse = NSEvent.mouseLocation
        var inside = panel.frame.insetBy(dx: -4, dy: -4).contains(mouse)
        if let button, let window = button.window {
            inside = inside || window.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -2, dy: -2).contains(mouse)
        }
        if inside {
            lastInside = Date()
        } else if Date().timeIntervalSince(lastInside) > Self.hideDelay {
            hide()
        }
    }
}

/// The tab's face: a dark translucent tongue with a chevron.
final class ClotheslineTabView: NSVisualEffectView {
    var onClick: (() -> Void)?
    var pointsUp = false { didSet { if pointsUp != oldValue { updateImage() } } }
    private let arrow = NSImageView()
    private var hovering = false { didSet { layer?.backgroundColor = hovering ? NSColor.white.withAlphaComponent(0.12).cgColor : nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer?.masksToBounds = true
        arrow.frame = bounds
        arrow.autoresizingMask = [.width, .height]
        arrow.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        addSubview(arrow)
        updateImage()
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func updateImage() {
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        arrow.image = NSImage(systemSymbolName: pointsUp ? "chevron.up" : "chevron.down",
                              accessibilityDescription: nil)?.withSymbolConfiguration(config)
        let label = pointsUp ? "Tuck the screenshot clothesline away" : "Drop the screenshot clothesline"
        toolTip = SettingsStore.shared.settings.clotheslineLearningMode ? label : nil
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
