import AppKit
import ScreenshotProCore

/// Excalidraw's color presets: open-color families at shades 0, 2, 4, 6 and 8, plus its own
/// bronze. Stroke picks default to the middle (pastel) shade, fills to the lightest but one.
enum ExcalidrawColors {
    struct Family {
        let name: String
        let shades: [RGBAColor]
    }

    private static func family(_ name: String, _ hexes: [UInt32]) -> Family {
        Family(name: name, shades: hexes.map(Palette.hex))
    }

    static let families: [Family] = [
        family("Gray", [0xF8F9FA, 0xE9ECEF, 0xCED4DA, 0x868E96, 0x343A40]),
        family("Bronze", [0xF8F1EE, 0xEADDD7, 0xD2BAB0, 0xA18072, 0x846358]),
        family("Red", [0xFFF5F5, 0xFFC9C9, 0xFF8787, 0xFA5252, 0xE03131]),
        family("Pink", [0xFFF0F6, 0xFCC2D7, 0xF783AC, 0xE64980, 0xC2255C]),
        family("Grape", [0xF8F0FC, 0xEEBEFA, 0xDA77F2, 0xBE4BDB, 0x9C36B5]),
        family("Violet", [0xF3F0FF, 0xD0BFFF, 0x9775FA, 0x7950F2, 0x6741D9]),
        family("Blue", [0xE7F5FF, 0xA5D8FF, 0x4DABF7, 0x228BE6, 0x1971C2]),
        family("Cyan", [0xE3FAFC, 0x99E9F2, 0x3BC9DB, 0x15AABF, 0x0C8599]),
        family("Teal", [0xE6FCF5, 0x96F2D7, 0x38D9A9, 0x12B886, 0x099268]),
        family("Green", [0xEBFBEE, 0xB2F2BB, 0x69DB7C, 0x40C057, 0x2F9E44]),
        family("Yellow", [0xFFF9DB, 0xFFEC99, 0xFFD43B, 0xFAB005, 0xF08C00]),
        family("Orange", [0xFFF4E6, 0xFFD8A8, 0xFFA94D, 0xFD7E14, 0xE8590C]),
    ]

    static let black = Palette.hex(0x1E1E1E)
    static let white = Palette.hex(0xFFFFFF)

    /// The five swatches shown inline, as in Excalidraw's Stroke and Background rows.
    /// Strokes lean pastel (the middle shade) so marks stay soft but readable on screenshots.
    static let strokeQuick = [black, Palette.hex(0xFF8787), Palette.hex(0x69DB7C),
                              Palette.hex(0x4DABF7), Palette.hex(0xFFA94D)]
    static let fillQuick = [RGBAColor.clear, Palette.hex(0xFFC9C9), Palette.hex(0xB2F2BB),
                            Palette.hex(0xA5D8FF), Palette.hex(0xFFEC99)]

    static func name(of color: RGBAColor) -> String? {
        if color.alpha == 0 { return "Transparent" }
        if color == black { return "Black" }
        if color == white { return "White" }
        for f in families {
            if let i = f.shades.firstIndex(of: color) { return "\(f.name) \(i + 1)" }
        }
        return nil
    }

    static func family(containing color: RGBAColor) -> Family? {
        families.first { $0.shades.contains(color) }
    }
}

/// A small label, five preset swatches and a "current color" button that opens the full
/// Excalidraw-style palette (with shades, a hex field and the system color panel).
@MainActor
final class ColorControl: NSStackView {
    enum Kind { case stroke, fill }

    let label: NSTextField
    var onChange: ((RGBAColor) -> Void)?
    private let kind: Kind
    private var quick: [SwatchButton] = []
    private let currentButton = SwatchButton(color: .black, side: 22)
    private var popover: NSPopover?
    private var storedColor = RGBAColor.black

    init(label text: String, kind: Kind) {
        label = NSTextField(labelWithString: text)
        self.kind = kind
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 3
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addArrangedSubview(label)
        setCustomSpacing(5, after: label)
        let presets = kind == .stroke ? ExcalidrawColors.strokeQuick : ExcalidrawColors.fillQuick
        for c in presets {
            let b = SwatchButton(color: c, side: 18)
            b.target = self
            b.action = #selector(quickPicked(_:))
            b.toolTip = ExcalidrawColors.name(of: c)
            quick.append(b)
            addArrangedSubview(b)
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        addArrangedSubview(divider)
        setCustomSpacing(5, after: quick.last!)
        setCustomSpacing(5, after: divider)
        currentButton.target = self
        currentButton.action = #selector(openPalette(_:))
        currentButton.toolTip = "More colors"
        addArrangedSubview(currentButton)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Setting the color does not call `onChange`.
    var color: RGBAColor {
        get { storedColor }
        set {
            guard newValue != storedColor else { return }
            storedColor = newValue
            refresh()
            (popover?.contentViewController as? PaletteViewController)?.current = newValue
        }
    }

    private func refresh() {
        currentButton.color = storedColor
        for b in quick { b.isSelected = b.color == storedColor }
    }

    private func pick(_ c: RGBAColor) {
        guard c != storedColor else { return }
        storedColor = c
        refresh()
        (popover?.contentViewController as? PaletteViewController)?.current = c
        onChange?(c)
    }

    @objc private func quickPicked(_ sender: SwatchButton) { pick(sender.color) }

    @objc private func openPalette(_ sender: NSView) {
        if let popover, popover.isShown { popover.close(); return }
        let vc = PaletteViewController(kind: kind, current: storedColor)
        vc.onPick = { [weak self] c in self?.pick(c) }
        vc.onMore = { [weak self] in self?.openColorPanel() }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        popover = p
    }

    private func openColorPanel() {
        popover?.close()
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.setTarget(nil)
        panel.color = storedColor.nsColor
        panel.setTarget(self)
        panel.setAction(#selector(panelChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func panelChanged(_ panel: NSColorPanel) { pick(RGBAColor(panel.color)) }
}

/// The popover: every family at its default shade, the shades of the selected family, a hex
/// field and a button to the system color panel.
@MainActor
private final class PaletteViewController: NSViewController {
    var onPick: ((RGBAColor) -> Void)?
    var onMore: (() -> Void)?
    var current: RGBAColor { didSet { refresh() } }
    private let kind: ColorControl.Kind
    private var colorButtons: [SwatchButton] = []
    private let shadeStack = NSStackView()
    private let shadeTitle = NSTextField(labelWithString: "Shades")
    private let hexField = NSTextField()

    init(kind: ColorControl.Kind, current: RGBAColor) {
        self.kind = kind
        self.current = current
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var defaultShade: Int { kind == .stroke ? 2 : 1 }

    override func loadView() {
        let side: CGFloat = 24
        func title(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            t.textColor = .secondaryLabelColor
            return t
        }
        func swatch(_ c: RGBAColor) -> SwatchButton {
            let b = SwatchButton(color: c, side: side)
            b.target = self
            b.action = #selector(picked(_:))
            b.toolTip = ExcalidrawColors.name(of: c)
            colorButtons.append(b)
            return b
        }

        // Transparent, white and black, then the families at their default shade, five a row.
        var cells: [RGBAColor] = []
        if kind == .fill { cells.append(.clear) }
        cells += [ExcalidrawColors.white, ExcalidrawColors.black]
        cells += ExcalidrawColors.families.map { $0.shades[defaultShade] }
        let grid = NSStackView()
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 4
        var row: NSStackView?
        for (i, c) in cells.enumerated() {
            if i % 5 == 0 {
                let r = NSStackView()
                r.orientation = .horizontal
                r.spacing = 4
                grid.addArrangedSubview(r)
                row = r
            }
            row?.addArrangedSubview(swatch(c))
        }

        shadeStack.orientation = .horizontal
        shadeStack.spacing = 4

        hexField.placeholderString = "Hex"
        hexField.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        hexField.controlSize = .small
        hexField.target = self
        hexField.action = #selector(hexEntered(_:))
        hexField.widthAnchor.constraint(equalToConstant: 84).isActive = true
        let hash = NSTextField(labelWithString: "#")
        hash.textColor = .secondaryLabelColor
        let more = NSButton(title: "More…", target: self, action: #selector(moreClicked))
        more.controlSize = .small
        more.bezelStyle = .rounded
        let hexRow = NSStackView(views: [hash, hexField, more])
        hexRow.spacing = 4

        let stack = NSStackView(views: [title("Colors"), grid, shadeTitle, shadeStack, title("Hex code"), hexRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: grid)
        stack.setCustomSpacing(10, after: shadeStack)
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        view = stack
        refresh()
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let family = ExcalidrawColors.family(containing: current)
        shadeStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let family {
            for c in family.shades {
                let b = SwatchButton(color: c, side: 24)
                b.target = self
                b.action = #selector(picked(_:))
                b.toolTip = ExcalidrawColors.name(of: c)
                shadeStack.addArrangedSubview(b)
            }
        }
        shadeTitle.isHidden = family == nil
        shadeStack.isHidden = family == nil
        let selectedFamily = family?.shades[defaultShade]
        for b in colorButtons { b.isSelected = b.color == current || b.color == selectedFamily }
        for case let b as SwatchButton in shadeStack.arrangedSubviews { b.isSelected = b.color == current }
        hexField.stringValue = current.alpha == 0 ? "" : current.hexString
    }

    @objc private func picked(_ sender: SwatchButton) {
        current = sender.color
        onPick?(sender.color)
    }

    @objc private func hexEntered(_ sender: NSTextField) {
        guard let c = RGBAColor(hex: sender.stringValue) else { refresh(); return }
        current = c
        onPick?(c)
    }

    @objc private func moreClicked() { onMore?() }
}

/// A rounded-square color swatch; transparent shows a checkerboard. Selected swatches get an
/// accent ring, as in Excalidraw.
@MainActor
final class SwatchButton: NSButton {
    var color: RGBAColor { didSet { needsDisplay = true } }
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    private let side: CGFloat

    init(color: RGBAColor, side: CGFloat) {
        self.color = color
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        setAccessibilityLabel(ExcalidrawColors.name(of: color) ?? color.hexString)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let inner = bounds.insetBy(dx: isSelected ? 3 : 1, dy: isSelected ? 3 : 1)
        let r = side * 0.2
        let path = NSBezierPath(roundedRect: inner, xRadius: r * 0.8, yRadius: r * 0.8)
        if color.alpha < 1 {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSColor.white.setFill()
            inner.fill()
            NSColor(white: 0.8, alpha: 1).setFill()
            let cell = max(3, inner.width / 4)
            var y = inner.minY
            var rowIndex = 0
            while y < inner.maxY {
                var x = inner.minX + (rowIndex % 2 == 0 ? 0 : cell)
                while x < inner.maxX {
                    NSRect(x: x, y: y, width: cell, height: cell).fill()
                    x += cell * 2
                }
                y += cell
                rowIndex += 1
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        color.nsColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        if isSelected {
            let ring = NSBezierPath(roundedRect: outer, xRadius: r, yRadius: r)
            ring.lineWidth = 1.5
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.15).setFill()
            path.fill()
        }
    }
}

extension RGBAColor {
    /// "e03131", lowercase, no alpha.
    var hexString: String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "%02x%02x%02x", b(red), b(green), b(blue))
    }

    /// Parses "e03131", "#e03131" or "e31".
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self = Palette.hex(v)
    }
}
