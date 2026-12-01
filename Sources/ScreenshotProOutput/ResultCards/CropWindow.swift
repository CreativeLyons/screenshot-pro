import AppKit
import ScreenshotProCore
import SwiftUI

/// "Crop and resize" for a result card: drag a selection over the capture, pick an aspect
/// ratio or a size preset, type an exact size, then crop. The card re-renders with the result.
@MainActor
final class CropWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [UUID: CropWindowController] = [:]

    static func open(for item: ResultItem) {
        if let existing = open[item.id] {
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let controller = CropWindowController(item: item)
        open[item.id] = controller
        controller.window?.center()
        controller.showWindow(nil)
        NSApp.activate()
    }

    /// The open crop windows (for previews and tests).
    static var windows: [NSWindow] { open.values.compactMap(\.window) }

    private let itemID: UUID

    private init(item: ResultItem) {
        itemID = item.id
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Crop: \(item.fileName)"
        window.titlebarAppearsTransparent = true
        window.minSize = CGSize(width: 780, height: 500)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Result Crop Window")
        super.init(window: window)
        let model = CropModel(item: item)
        let view = CropView(model: model, finish: { [weak self] apply in
            if apply { model.apply() }
            self?.close()
        })
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        ResultCards.shared.busyCards.insert(item.id)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        ResultCards.shared.busyCards.remove(itemID)
        Self.open[itemID] = nil
    }
}

// MARK: - Model

struct AspectPreset: Identifiable, Equatable {
    var name: String
    /// Width over height in landscape; nil is free.
    var ratio: Double?
    var id: String { name }

    static let all: [AspectPreset] = [
        AspectPreset(name: "Free", ratio: nil),
        AspectPreset(name: "16:9", ratio: 16.0 / 9), AspectPreset(name: "16:10", ratio: 16.0 / 10),
        AspectPreset(name: "4:3", ratio: 4.0 / 3), AspectPreset(name: "3:2", ratio: 3.0 / 2),
        AspectPreset(name: "5:4", ratio: 5.0 / 4), AspectPreset(name: "1:1", ratio: 1),
        AspectPreset(name: "2:1", ratio: 2), AspectPreset(name: "21:9", ratio: 21.0 / 9),
        AspectPreset(name: "φ:1", ratio: 1.618), AspectPreset(name: "A4", ratio: 297.0 / 210),
    ]
}

struct SizePreset: Identifiable, Equatable {
    var name: String
    var width: Int
    var height: Int
    var id: String { name }

    static let all: [SizePreset] = [
        SizePreset(name: "App icon", width: 128, height: 128),
        SizePreset(name: "Medium square", width: 512, height: 512),
        SizePreset(name: "Large square", width: 1024, height: 1024),
        SizePreset(name: "Open Graph", width: 1200, height: 630),
        SizePreset(name: "720p", width: 1280, height: 720),
        SizePreset(name: "Mac App Store", width: 1440, height: 900),
        SizePreset(name: "Social post", width: 1600, height: 900),
        SizePreset(name: "1080p", width: 1920, height: 1080),
    ].sorted { $0.width * $0.height < $1.width * $1.height }
}

@MainActor
final class CropModel: ObservableObject {
    let item: ResultItem
    let image: CGImage
    let imageSize: CGSize

    /// Selection in image pixels, top-left origin.
    @Published var selection: CGRect
    @Published var aspect: AspectPreset = AspectPreset.all[0]
    @Published var portrait = false
    /// Final pixel size when it differs from the selection (a preset or typed size).
    @Published var outputSize: CGSize?
    @Published var sizePreset: SizePreset?
    @Published var locked = true

    init(item: ResultItem) {
        self.item = item
        image = item.capture.image
        imageSize = CGSize(width: image.width, height: image.height)
        selection = item.recipe.crop ?? CGRect(origin: .zero, size: imageSize)
        outputSize = item.recipe.outputSize
    }

    var bounds: CGRect { CGRect(origin: .zero, size: imageSize) }

    /// Width over height the selection must keep, or nil when free.
    var lockedRatio: Double? {
        if let outputSize { return outputSize.width / outputSize.height }
        guard let r = aspect.ratio else { return nil }
        return portrait ? 1 / r : r
    }

    var finalSize: CGSize { outputSize ?? selection.integral.size }

    func choose(_ preset: AspectPreset) {
        aspect = preset
        outputSize = nil
        sizePreset = nil
        if let r = lockedRatio { fitSelection(to: r) }
    }

    func toggleOrientation(portrait: Bool) {
        guard portrait != self.portrait else { return }
        self.portrait = portrait
        if let size = outputSize {
            outputSize = CGSize(width: size.height, height: size.width)
        }
        if let r = lockedRatio { fitSelection(to: r) }
    }

    func choose(_ preset: SizePreset) {
        sizePreset = preset
        aspect = AspectPreset.all[0]
        portrait = false
        outputSize = CGSize(width: preset.width, height: preset.height)
        fitSelection(to: Double(preset.width) / Double(preset.height))
    }

    func fits(_ preset: SizePreset) -> Bool {
        CGFloat(preset.width) <= imageSize.width && CGFloat(preset.height) <= imageSize.height
    }

    /// The largest selection of ratio `r` inside the image, centred on the current selection.
    func fitSelection(to r: Double) {
        var w = imageSize.width, h = w / r
        if h > imageSize.height { h = imageSize.height; w = h * r }
        let current = selection
        // Keep the current size when it already fits, so switching ratio does not jump around.
        let area = current.width * current.height
        let keep = (area / r).squareRoot()
        if keep * r <= imageSize.width, keep <= imageSize.height, keep >= 24 {
            w = keep * r
            h = keep
        }
        var rect = CGRect(x: current.midX - w / 2, y: current.midY - h / 2, width: w, height: h)
        rect = clamp(rect)
        selection = rect
    }

    /// Typed width or height. With the lock on the other side follows the ratio.
    func setSize(width: Int?, height: Int?) {
        let current = finalSize
        let ratio = current.width / max(current.height, 1)
        var w = CGFloat(width ?? Int(current.width)), h = CGFloat(height ?? Int(current.height))
        if locked {
            if width != nil { h = (w / ratio).rounded() } else { w = (h * ratio).rounded() }
        }
        w = max(1, w)
        h = max(1, h)
        sizePreset = nil
        if !locked {
            aspect = AspectPreset.all[0]
            fitSelection(to: Double(w / h))
        }
        let sel = selection.integral.size
        outputSize = (Int(w) == Int(sel.width) && Int(h) == Int(sel.height)) ? nil : CGSize(width: w, height: h)
    }

    func reset() {
        selection = bounds
        aspect = AspectPreset.all[0]
        portrait = false
        outputSize = nil
        sizePreset = nil
    }

    func clamp(_ rect: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(r.width, imageSize.width)
        r.size.height = min(r.height, imageSize.height)
        r.origin.x = min(max(r.minX, 0), imageSize.width - r.width)
        r.origin.y = min(max(r.minY, 0), imageSize.height - r.height)
        return r
    }

    func apply() {
        let rect = selection.integral.intersection(bounds)
        let crop: CGRect? = rect == bounds ? nil : rect
        var size = outputSize
        if let s = size, Int(s.width) == Int(rect.width), Int(s.height) == Int(rect.height) { size = nil }
        item.setCrop(crop, outputSize: size)
    }
}

// MARK: - View

struct CropView: View {
    @ObservedObject var model: CropModel
    var finish: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            CropCanvas(model: model)
                .padding(EdgeInsets(top: 44, leading: 28, bottom: 28, trailing: 28))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.35))
            Divider()
            CropSidebar(model: model, finish: finish)
                .frame(width: 270)
        }
        .background(.regularMaterial)
        .ignoresSafeArea()
        .onExitCommand { finish(false) }
    }
}

private struct CropSidebar: View {
    @ObservedObject var model: CropModel
    var finish: (Bool) -> Void
    @State private var widthText = ""
    @State private var heightText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    aspectSection
                    sizeSection
                }
                .padding(.top, 44)
                .padding(.horizontal, 16)
            }
            Divider()
            dimensions.padding(.horizontal, 16)
            HStack {
                Button("Reset") { model.reset() }
                Spacer()
                Button { finish(true) } label: {
                    Text(verbatim: "Crop to \(Int(model.finalSize.width))×\(Int(model.finalSize.height))")
                }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(ResultStyle.accent)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .onAppear(perform: syncFields)
        .onChange(of: model.finalSize) { _, _ in syncFields() }
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .kerning(0.8)
            .foregroundStyle(.secondary)
    }

    private var aspectSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                header("Aspect ratio")
                Spacer()
                Picker("", selection: Binding(get: { model.portrait }, set: { model.toggleOrientation(portrait: $0) })) {
                    Image(systemName: "rectangle").tag(false).help("Landscape")
                    Image(systemName: "rectangle.portrait").tag(true).help("Portrait")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 76)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 5)], spacing: 5) {
                ForEach(AspectPreset.all) { preset in
                    let selected = model.aspect == preset && model.sizePreset == nil
                    Button { model.choose(preset) } label: {
                        HStack(spacing: 5) {
                            AspectIcon(ratio: preset.ratio.map { model.portrait ? 1 / $0 : $0 })
                            Text(preset.name).font(.system(size: 11, weight: .medium, design: .rounded))
                        }
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? ResultStyle.accent.opacity(0.25) : Color.primary.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(selected ? ResultStyle.accent.opacity(0.85) : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var sizeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            header("Size presets")
            ForEach(SizePreset.all) { preset in
                let selected = model.sizePreset == preset
                Button { model.choose(preset) } label: {
                    HStack {
                        AspectIcon(ratio: Double(preset.width) / Double(preset.height))
                        Text(preset.name).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(verbatim: "\(preset.width)×\(preset.height)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? ResultStyle.accent.opacity(0.25) : Color.primary.opacity(0.05)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.fits(preset))
                .opacity(model.fits(preset) ? 1 : 0.35)
            }
        }
    }

    private var dimensions: some View {
        HStack(spacing: 6) {
            TextField("W", text: $widthText)
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .onSubmit { model.setSize(width: Int(widthText), height: nil) }
            Text("×").foregroundStyle(.secondary)
            TextField("H", text: $heightText)
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .onSubmit { model.setSize(width: nil, height: Int(heightText)) }
            Text("px").foregroundStyle(.secondary).font(.system(size: 11))
            Spacer()
            Button { model.locked.toggle() } label: {
                Image(systemName: model.locked ? "lock.fill" : "lock.open")
                    .foregroundStyle(model.locked ? ResultStyle.accent : .secondary)
            }
            .buttonStyle(.plain)
            .help(model.locked ? "Aspect ratio locked" : "Aspect ratio free")
        }
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 12, design: .monospaced))
    }

    private func syncFields() {
        widthText = "\(Int(model.finalSize.width))"
        heightText = "\(Int(model.finalSize.height))"
    }
}

/// A small rectangle drawn in the shape of a ratio (dashed when free).
private struct AspectIcon: View {
    var ratio: Double?
    var body: some View {
        let box: CGFloat = 15
        let r = ratio ?? 1.4
        let w = r >= 1 ? box : box * CGFloat(r)
        let h = r >= 1 ? box / CGFloat(r) : box
        RoundedRectangle(cornerRadius: 2)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.3, dash: ratio == nil ? [2, 1.5] : []))
            .foregroundStyle(ratio == nil ? Color.secondary : ResultStyle.accent)
            .frame(width: w, height: max(h, 3))
            .frame(width: box, height: box)
    }
}

// MARK: - Canvas

/// The image with the selection: drag inside to move, the handles to resize, outside to draw anew.
private struct CropCanvas: View {
    @ObservedObject var model: CropModel
    @State private var drag: DragKind?
    @State private var start: CGRect = .zero

    enum DragKind: Equatable {
        case move, draw(CGPoint), handle(Handle)
    }

    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var x: CGFloat { [.topLeft, .left, .bottomLeft].contains(self) ? 0 : [.top, .bottom].contains(self) ? 0.5 : 1 }
        var y: CGFloat { [.topLeft, .top, .topRight].contains(self) ? 0 : [.left, .right].contains(self) ? 0.5 : 1 }
        var isCorner: Bool { x != 0.5 && y != 0.5 }
    }

    var body: some View {
        GeometryReader { geo in
            let fit = min(geo.size.width / model.imageSize.width, geo.size.height / model.imageSize.height)
            let shown = CGSize(width: model.imageSize.width * fit, height: model.imageSize.height * fit)
            let origin = CGPoint(x: (geo.size.width - shown.width) / 2, y: (geo.size.height - shown.height) / 2)
            let sel = CGRect(x: origin.x + model.selection.minX * fit, y: origin.y + model.selection.minY * fit,
                             width: model.selection.width * fit, height: model.selection.height * fit)
            ZStack(alignment: .topLeading) {
                Image(decorative: model.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: origin.x, y: origin.y)
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                // Dim everything outside the selection.
                Path { p in
                    p.addRect(CGRect(origin: origin, size: shown))
                    p.addRect(sel)
                }
                .fill(Color.black.opacity(drag == nil ? 0.5 : 0.6), style: FillStyle(eoFill: true))
                if drag != nil { thirds(sel) }
                Rectangle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    .frame(width: sel.width, height: sel.height)
                    .offset(x: sel.minX, y: sel.minY)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                ForEach(Handle.allCases, id: \.self) { h in
                    handle(h)
                        .position(x: sel.minX + sel.width * h.x, y: sel.minY + sel.height * h.y)
                }
                badge.position(x: sel.midX, y: min(sel.maxY + 16, geo.size.height - 8))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { g in dragChanged(g, sel: sel, origin: origin, fit: fit) }
                .onEnded { _ in drag = nil })
            .onTapGesture(count: 2) { model.reset() }
        }
    }

    private func thirds(_ r: CGRect) -> some View {
        Path { p in
            for i in 1...2 {
                let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            }
        }
        .stroke(.white.opacity(0.35), lineWidth: 0.75)
    }

    private func handle(_ h: Handle) -> some View {
        Group {
            if h.isCorner {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 10, height: 10)
            } else {
                Capsule().fill(.white).frame(width: h.x == 0.5 ? 24 : 5, height: h.x == 0.5 ? 5 : 24)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 1.5)
        .allowsHitTesting(false)
    }

    private var badge: some View {
        let sel = model.selection.integral.size
        let out = model.finalSize
        let text = Int(sel.width) == Int(out.width) && Int(sel.height) == Int(out.height)
            ? "\(Int(sel.width))×\(Int(sel.height)) px"
            : "\(Int(sel.width))×\(Int(sel.height)) → \(Int(out.width))×\(Int(out.height)) px"
        return Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(0.7)))
            .allowsHitTesting(false)
    }

    private func dragChanged(_ g: DragGesture.Value, sel: CGRect, origin: CGPoint, fit: CGFloat) {
        func toImage(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - origin.x) / fit, y: (p.y - origin.y) / fit)
        }
        if drag == nil {
            start = model.selection
            let hit = Handle.allCases.first { h in
                let c = CGPoint(x: sel.minX + sel.width * h.x, y: sel.minY + sel.height * h.y)
                return abs(g.startLocation.x - c.x) <= 13 && abs(g.startLocation.y - c.y) <= 13
            }
            if let hit {
                drag = .handle(hit)
            } else if sel.contains(g.startLocation) {
                drag = .move
            } else {
                drag = .draw(toImage(g.startLocation))
            }
        }
        let dx = g.translation.width / fit, dy = g.translation.height / fit
        switch drag {
        case .move:
            model.selection = model.clamp(start.offsetBy(dx: dx, dy: dy))
        case .draw(let anchor):
            guard hypot(g.translation.width, g.translation.height) >= 4 else { return }
            let p = toImage(g.location)
            model.selection = constrained(from: anchor, to: p)
        case .handle(let h):
            model.selection = resized(h, dx: dx, dy: dy)
        case nil:
            break
        }
    }

    /// A rectangle from `anchor` to `p`, kept inside the image and at the locked ratio.
    private func constrained(from anchor: CGPoint, to p: CGPoint) -> CGRect {
        let b = model.bounds
        let q = CGPoint(x: min(max(p.x, 0), b.width), y: min(max(p.y, 0), b.height))
        var w = abs(q.x - anchor.x), h = abs(q.y - anchor.y)
        if let r = model.lockedRatio {
            if w / max(h, 1) > r { w = h * r } else { h = w / r }
        }
        w = max(w, 24); h = max(h, 24)
        let x = q.x < anchor.x ? anchor.x - w : anchor.x
        let y = q.y < anchor.y ? anchor.y - h : anchor.y
        return model.clamp(CGRect(x: x, y: y, width: w, height: h))
    }

    private func resized(_ h: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if h.x == 0 { minX += dx } else if h.x == 1 { maxX += dx }
        if h.y == 0 { minY += dy } else if h.y == 1 { maxY += dy }
        let b = model.bounds
        minX = max(0, min(minX, maxX - 24)); maxX = min(b.width, max(maxX, minX + 24))
        minY = max(0, min(minY, maxY - 24)); maxY = min(b.height, max(maxY, minY + 24))
        var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard let r = model.lockedRatio else { return rect }
        // Keep the ratio: the dragged side leads, the other follows from the fixed edge.
        if h.y == 0.5 || (h.isCorner && abs(dx) * 1 >= abs(dy) * r) {
            let height = rect.width / r
            rect.origin.y = h.y == 0 ? rect.maxY - height : h.y == 1 ? rect.minY : start.midY - height / 2
            rect.size.height = height
        } else {
            let width = rect.height * r
            rect.origin.x = h.x == 0 ? rect.maxX - width : h.x == 1 ? rect.minX : start.midX - width / 2
            rect.size.width = width
        }
        if rect.minX < 0 || rect.minY < 0 || rect.maxX > b.width || rect.maxY > b.height {
            let shrink = min(1, b.width / rect.width, b.height / rect.height)
            rect.size = CGSize(width: rect.width * shrink, height: rect.height * shrink)
            rect = model.clamp(rect)
        }
        return rect
    }
}
