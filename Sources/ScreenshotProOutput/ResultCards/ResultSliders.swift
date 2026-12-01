import AppKit
import ScreenshotProCore
import SwiftUI

// MARK: - Slider

/// The track, ticks and knob shared by the card's sliders. `position` is 0...1; `snap` maps a
/// raw position onto the slider's magnetic stops; `commit` runs when the knob is let go.
struct CardSlider: View {
    @Binding var position: Double
    var ticks: [Double]
    var snap: (Double) -> Double
    var commit: () -> Void

    @State private var dragging = false
    private let knob: CGFloat = 13

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = CGFloat(position) * width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 3)
                Capsule().fill(ResultStyle.accent).frame(width: max(x, 0), height: 3)
                ForEach(ticks, id: \.self) { t in
                    Capsule()
                        .fill(.white.opacity(t <= position ? 0.9 : 0.45))
                        .frame(width: 1.5, height: 7)
                        .offset(x: CGFloat(t) * width - 0.75)
                }
                Circle()
                    .fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .scaleEffect(dragging ? 1.2 : 1)
                    .offset(x: x - knob / 2)
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !dragging { withAnimation(ResultStyle.spring) { dragging = true } }
                    let raw = Double(min(max(g.location.x / max(width, 1), 0), 1))
                    let snapped = snap(raw)
                    if snapped != position, ticks.contains(snapped) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    position = snapped
                }
                .onEnded { _ in
                    withAnimation(ResultStyle.spring) { dragging = false }
                    commit()
                })
        }
        .frame(height: 22)
    }
}

/// The label above a slider: a bold title and an optional second line.
private struct SliderLabel: View {
    var title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .monospacedDigit()
            if let detail {
                Text(detail)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Capsule().fill(.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .contentTransition(.numericText())
    }
}

private struct SliderPanel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 12) { content }
            .padding(.horizontal, 20)
            .offset(y: -8)
    }
}

// MARK: - Downscale

/// 0.1x on the left to 1x on the right, sticking at 1, 0.75, 0.5, 0.25 and 0.1.
struct DownscaleSlider: View {
    @ObservedObject var item: ResultItem
    var close: () -> Void
    @State private var position: Double = 1

    private static func factor(_ p: Double) -> Double { 0.1 + 0.9 * p }
    private static func position(_ f: Double) -> Double { (f - 0.1) / 0.9 }

    var body: some View {
        let f = Self.factor(position)
        let size = ResultRenderer.scaledSize(ResultRenderer.pixelSize(of: item.capture.image, recipe: {
            var r = item.recipe
            r.downscale = 1
            return r
        }()), by: f)
        SliderPanel {
            SliderLabel(title: String(format: "%.2g×", f), detail: "\(Int(size.width))×\(Int(size.height))")
            CardSlider(position: $position, ticks: SliderSnap.downscaleStops.map(Self.position),
                       snap: { Self.position(SliderSnap.snap(Self.factor($0), to: SliderSnap.downscaleStops, within: 0.04)) },
                       commit: {
                           let f = Self.factor(position)
                           if abs(f - item.recipe.downscale) > 0.01 { item.setDownscale(f) }
                           close()
                       })
        }
        .onAppear { position = Self.position(min(max(item.recipe.downscale, 0.1), 1)) }
    }
}

// MARK: - Compression

/// Four stops: Off, Lossless, Smart, Maximum.
struct CompressionSlider: View {
    @ObservedObject var item: ResultItem
    var close: () -> Void
    @State private var position: Double = 0

    private static let levels = OptimizationLevel.allCases
    private static func position(_ level: OptimizationLevel) -> Double {
        Double(levels.firstIndex(of: level) ?? 0) / Double(levels.count - 1)
    }
    private static func level(_ p: Double) -> OptimizationLevel {
        levels[Int((p * Double(levels.count - 1)).rounded())]
    }

    var body: some View {
        let level = Self.level(position)
        SliderPanel {
            SliderLabel(title: level == .off ? "No compression" : "\(level.displayName) compression",
                        detail: detail(level))
            CardSlider(position: $position, ticks: Self.levels.map(Self.position),
                       snap: { Self.position(Self.level($0)) },
                       commit: {
                           if level != item.recipe.level || item.recipe.quality != nil { item.setLevel(level) }
                           close()
                       })
        }
        .onAppear { position = Self.position(item.recipe.level) }
    }

    private func detail(_ level: OptimizationLevel) -> String {
        let format = item.format.displayName
        guard item.format.supportsQuality else { return format }
        var r = item.recipe
        r.level = level
        r.quality = nil
        return "\(format) · quality \(r.lossyQuality(base: SettingsStore.shared.settings.jpegQuality))"
    }
}

// MARK: - Fit under

/// Log scale from just under the current size down to a small target, sticking at common limits.
struct FitUnderSlider: View {
    @ObservedObject var item: ResultItem
    var close: () -> Void
    @State private var position: Double = 1
    @State private var range: ClosedRange<Double> = 30_000...1_000_000

    var body: some View {
        let target = SliderSnap.bytes(at: position, range: range)
        let stops = SliderSnap.sizeStops.map(Double.init).filter { range.contains($0) }
        let ticks = stops.map { SliderSnap.position(of: $0, range: range) }
        SliderPanel {
            SliderLabel(title: "fit under \(ByteText.string(target))",
                        detail: item.bytes.map { "now \(ByteText.string($0))" })
            CardSlider(position: $position, ticks: ticks,
                       snap: { SliderSnap.snap($0, to: ticks, within: 0.035) },
                       commit: {
                           let target = SliderSnap.bytes(at: position, range: range)
                           if let now = item.bytes, Double(target) < Double(now) * 0.98 { item.fit(under: target) }
                           close()
                       })
        }
        .onAppear {
            range = SliderSnap.fitRange(for: item.bytes ?? 1_000_000)
            position = 1
        }
    }
}

// MARK: - Format bar

/// JPEG | AVIF | HEIC | PNG along the bottom of the card. The pill slides to the chosen format;
/// the segment under the pointer swells and nudges its neighbours aside.
struct FormatBar: View {
    @ObservedObject var item: ResultItem
    @State private var hovered: ImageFormat?
    @State private var pending: ImageFormat?
    @State private var pulse = false
    @Namespace private var pill

    private let formats = ResultRenderer.formats

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(formats.enumerated()), id: \.element) { index, format in
                if index > 0 {
                    Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 9)
                }
                segment(format, index: index)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: 20)
        .background(Capsule().fill(.black.opacity(0.5)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .padding(.horizontal, 10)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: item.format)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: hovered)
        .onChange(of: item.isBusy) { _, busy in
            if !busy { pending = nil }
            withAnimation(busy && pending != nil ? .easeInOut(duration: 0.55).repeatForever() : .default) {
                pulse = busy && pending != nil
            }
        }
    }

    private func segment(_ format: ImageFormat, index: Int) -> some View {
        let selected = item.format == format
        let hoveredIndex = hovered.flatMap { formats.firstIndex(of: $0) }
        let distance = hoveredIndex.map { index - $0 } ?? 0
        let nudge: CGFloat = hoveredIndex == nil || distance == 0 ? 0 : (distance > 0 ? 3 : -3) / CGFloat(abs(distance))
        return Text(format == .jpg ? "JPEG" : format.displayName)
            .font(.system(size: 8.5, weight: selected ? .heavy : .bold, design: .monospaced))
            .foregroundStyle(selected ? ResultStyle.ink : .white.opacity(hovered == nil || hovered == format ? 0.92 : 0.5))
            .frame(maxWidth: .infinity)
            .frame(height: 16)
            .background {
                if selected {
                    Capsule().fill(.white.opacity(0.94)).matchedGeometryEffect(id: "pill", in: pill)
                } else if pending == format {
                    Capsule().fill(.white.opacity(pulse ? 0.4 : 0.12))
                }
            }
            .scaleEffect(hovered == format ? 1.22 : 1, anchor: .bottom)
            .offset(x: nudge, y: hovered == format ? -1 : 0)
            .contentShape(Rectangle())
            .onHover { h in
                if h { hovered = format } else if hovered == format { hovered = nil }
            }
            .onTapGesture {
                guard !selected else { return }
                pending = format
                item.setFormat(format)
            }
            .accessibilityLabel("Convert to \(format.displayName)")
    }
}
