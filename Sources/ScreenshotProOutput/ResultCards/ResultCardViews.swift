import AppKit
import ScreenshotProCore
import SwiftUI

/// Shared look of the result cards.
enum ResultStyle {
    static let accent = Color(.sRGB, red: 0.24, green: 0.80, blue: 0.40)
    static let warning = Color(.sRGB, red: 1.0, green: 0.36, blue: 0.33)
    static let ink = Color(.sRGB, red: 0.10, green: 0.10, blue: 0.11)
    static let radius: CGFloat = 16
    static let spring = Animation.spring(response: 0.26, dampingFraction: 0.72)
}

// MARK: - Stack

/// All cards, newest nearest the screen corner, with Copy all and Clear all past one card.
struct ResultStackView: View {
    @ObservedObject var cards: ResultCards

    var body: some View {
        let corner = cards.stackCorner
        let ordered = corner.isTop ? cards.items.reversed() : cards.items
        VStack(alignment: corner.isLeft ? .leading : .trailing, spacing: ResultCards.spacing) {
            if !corner.isTop { footer }
            ForEach(Array(ordered)) { item in
                ResultCardView(item: item, cards: cards)
                    .transition(.asymmetric(
                        insertion: .move(edge: corner.isTop ? .top : .bottom).combined(with: .opacity),
                        removal: .offset(x: corner.isLeft ? -320 : 320).combined(with: .opacity)))
            }
            if corner.isTop { footer }
        }
        .padding(ResultCards.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: Alignment(horizontal: corner.isLeft ? .leading : .trailing,
                                    vertical: corner.isTop ? .top : .bottom))
    }

    @ViewBuilder private var footer: some View {
        if cards.items.count > 1 {
            HStack(spacing: 6) {
                FooterChip(title: "Copy all", done: "Copied") { cards.copyAll() }
                FooterChip(title: "Clear all") { cards.clearAll() }
            }
            .frame(height: ResultCards.footerHeight)
            .transition(.opacity)
        }
    }
}

private struct FooterChip: View {
    var title: String
    var done: String?
    var action: () -> Void
    @State private var hovering = false
    @State private var showDone = false

    var body: some View {
        Button {
            action()
            guard done != nil else { return }
            showDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { showDone = false }
        } label: {
            Text(showDone ? (done ?? title) : title)
                .font(.system(size: 11, weight: hovering ? .bold : .semibold, design: .rounded))
                .foregroundStyle(hovering ? ResultStyle.ink : .white)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(hovering ? Color.white : Color.black.opacity(0.55)))
                .overlay(Capsule().strokeBorder(.white.opacity(hovering ? 0 : 0.22), lineWidth: 1))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.13)) { hovering = h } }
    }
}

// MARK: - Card

/// The slider a card is showing instead of its buttons.
enum CardSliderKind: Equatable {
    case downscale, compression, fitUnder
}

struct ResultCardView: View {
    @ObservedObject var item: ResultItem
    @ObservedObject var cards: ResultCards
    @ObservedObject private var settings = SettingsStore.shared
    @State private var hovering = false
    @State private var slider: CardSliderKind?
    @State private var hint: String?
    @State private var renaming = false

    private var expanded: Bool { hovering || slider != nil || renaming }

    var body: some View {
        let size = ResultCards.cardSize
        ZStack {
            thumbnail
            restingOverlay.opacity(expanded ? 0 : 1)
            if expanded { hoverOverlay.transition(.opacity) }
            if let flash = item.flash { FlashLabel(text: flash).transition(.scale(scale: 0.85).combined(with: .opacity)) }
            VStack {
                Spacer()
                FormatBar(item: item)
                    .opacity(expanded ? 1 : 0.7)
                    .padding(.bottom, 6)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: ResultStyle.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ResultStyle.radius, style: .continuous)
            .strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.38), radius: 12, y: 7)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.15)) { hovering = h }
            if h { cards.hovered = item.id } else if cards.hovered == item.id { cards.hovered = nil }
            cards.touch(item)
        }
        .animation(.easeOut(duration: 0.18), value: item.flash)
        .onChange(of: cards.preview[item.id]) { _, preview in applyPreview(preview) }
        .onChange(of: slider) { _, kind in markBusy(kind != nil || renaming) }
        .onChange(of: renaming) { _, editing in markBusy(editing || slider != nil) }
    }

    private func applyPreview(_ preview: ResultCards.Preview?) {
        guard let preview else { return }
        hovering = preview.hover
        hint = preview.hint
        slider = switch preview.slider {
        case "downscale": .downscale
        case "compression": .compression
        case "fitUnder": .fitUnder
        default: nil
        }
    }

    private func markBusy(_ busy: Bool) {
        if busy { cards.busyCards.insert(item.id) } else { cards.busyCards.remove(item.id) }
    }

    // MARK: Layers

    private var thumbnail: some View {
        Image(nsImage: item.thumbnail)
            .resizable()
            .scaledToFill()
            .frame(width: ResultCards.cardSize.width, height: ResultCards.cardSize.height)
            .clipped()
            .blur(radius: expanded ? 6 : 0)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { ResultCards.editHandler?(item.currentCapture()) }
            .onDrag {
                guard let url = item.fileForDrag() else { return NSItemProvider() }
                return NSItemProvider(contentsOf: url) ?? NSItemProvider()
            } preview: {
                Image(nsImage: item.thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
    }

    private var restingOverlay: some View {
        VStack(spacing: 3) {
            Spacer()
            SizeLine(item: item)
            Text(dimensionText)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.72))
        }
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(stops: [.init(color: .black.opacity(0.72), location: 0),
                                   .init(color: .black.opacity(0.45), location: 0.35),
                                   .init(color: .clear, location: 0.75)],
                           startPoint: .bottom, endPoint: .top)
        )
        .allowsHitTesting(false)
    }

    private var dimensionText: String {
        let original = "\(item.capture.image.width)×\(item.capture.image.height)"
        let now = "\(Int(item.pixelSize.width))×\(Int(item.pixelSize.height))"
        return original == now ? now : "\(original) → \(now)"
    }

    private var hoverOverlay: some View {
        ZStack {
            Color.black.opacity(0.42).allowsHitTesting(false)
            if let slider {
                sliderView(slider)
            } else {
                ActionGrid(item: item, actions: settings.settings.resultCardActions,
                           openSlider: { kind in withAnimation(ResultStyle.spring) { slider = kind } },
                           hint: $hint)
                    .offset(y: -11)
            }
            VStack {
                HStack(alignment: .top) {
                    CornerButton(symbol: slider == nil ? "xmark" : "chevron.backward",
                                 help: slider == nil ? "Dismiss" : "Back") {
                        if slider != nil {
                            withAnimation(ResultStyle.spring) { slider = nil }
                        } else {
                            cards.dismiss(item)
                        }
                    }
                    Spacer()
                    if let hint, settings.settings.resultCardButtonNames, slider == nil {
                        HintTag(text: hint).transition(.opacity.combined(with: .offset(y: 3)))
                    }
                    Spacer()
                    CornerButton(symbol: "ellipsis", help: "More") { ResultMenu.show(for: item, cards: cards) }
                }
                Spacer()
                if slider == nil {
                    HStack(alignment: .bottom) {
                        CornerButton(symbol: "crop", help: "Crop and resize") { CropWindowController.open(for: item) }
                        Spacer(minLength: 8)
                        NamePill(item: item, renaming: $renaming) { cards.makeKey() }
                    }
                    .padding(.bottom, 26)
                    .transition(.opacity)
                }
            }
            .padding(8)
            .animation(.easeOut(duration: 0.12), value: hint)
        }
    }

    @ViewBuilder private func sliderView(_ kind: CardSliderKind) -> some View {
        let close = { withAnimation(ResultStyle.spring) { slider = nil } }
        switch kind {
        case .downscale:
            DownscaleSlider(item: item, close: close)
        case .compression:
            CompressionSlider(item: item, close: close)
        case .fitUnder:
            FitUnderSlider(item: item, close: close)
        }
    }
}

/// "1.3 MB → 353 KB", green when smaller, red when bigger.
private struct SizeLine: View {
    @ObservedObject var item: ResultItem
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 5) {
            if let before = item.originalBytes, let after = item.bytes, before != after {
                Text(ByteText.string(before)).foregroundStyle(.white.opacity(0.55))
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white.opacity(0.5))
                Text(ByteText.string(after)).foregroundStyle(after < before ? ResultStyle.accent : ResultStyle.warning)
            } else if let after = item.bytes {
                Text(ByteText.string(after)).foregroundStyle(.white)
            } else {
                Text("···").foregroundStyle(.white.opacity(0.6))
            }
        }
        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
        .opacity(item.isBusy ? (pulse ? 0.45 : 1) : 1)
        .onChange(of: item.isBusy) { _, busy in
            withAnimation(busy ? .easeInOut(duration: 0.55).repeatForever() : .default) { pulse = busy }
        }
    }
}

private struct FlashLabel: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(.black.opacity(0.72)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .allowsHitTesting(false)
    }
}

private struct HintTag: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(.black.opacity(0.82)))
            .allowsHitTesting(false)
    }
}

// MARK: - Buttons

/// The dark rounded-square buttons of the action grid.
struct GridButtonStyle: ButtonStyle {
    var size: CGFloat = 38
    var radius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        GridButtonBody(configuration: configuration, size: size, radius: radius)
    }
}

private struct GridButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    let radius: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .foregroundStyle(hovering && isEnabled ? ResultStyle.accent : .white)
            .frame(width: size, height: size)
            .background(shape.fill(Color(white: hovering ? 0.2 : 0.13).opacity(0.94)))
            .background(shape.fill(.ultraThinMaterial))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.05)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
            .scaleEffect(configuration.isPressed ? 0.9 : hovering ? 1.07 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(ResultStyle.spring, value: configuration.isPressed)
            .animation(ResultStyle.spring, value: hovering)
            .onHover { hovering = $0 }
            .contentShape(shape)
    }
}

/// The small round buttons in the card's corners.
private struct CornerButton: View {
    var symbol: String
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .heavy))
        }
        .buttonStyle(GridButtonStyle(size: 24, radius: 12))
        .accessibilityLabel(help)
    }
}

/// Up to six action buttons, three per row.
private struct ActionGrid: View {
    @ObservedObject var item: ResultItem
    var actions: [ResultAction]
    var openSlider: (CardSliderKind) -> Void
    @Binding var hint: String?

    var body: some View {
        let slots = Array(actions.prefix(6))
        VStack(spacing: 10) {
            HStack(spacing: 10) { ForEach(slots.prefix(3), id: \.self, content: button) }
            if slots.count > 3 {
                HStack(spacing: 10) { ForEach(slots.dropFirst(3), id: \.self, content: button) }
            }
        }
    }

    private func button(_ action: ResultAction) -> some View {
        let name = action == .restore ? item.restoreLabel : action.displayName
        let symbol = action == .restore ? item.restoreSymbol : action.symbolName
        return Button { perform(action) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold))
        }
        .buttonStyle(GridButtonStyle())
        .disabled(!isAvailable(action))
        .onHover { h in
            if h { hint = name } else if hint == name { hint = nil }
        }
        .accessibilityLabel(name)
    }

    private func isAvailable(_ action: ResultAction) -> Bool {
        switch action {
        case .fitUnder: return (item.bytes ?? 0) > 40_000
        case .showInFinder: return item.savedURL != nil
        default: return true
        }
    }

    private func perform(_ action: ResultAction) {
        hint = nil
        switch action {
        case .downscale: openSlider(.downscale)
        case .compression: openSlider(.compression)
        case .fitUnder: openSlider(.fitUnder)
        case .restore: item.restoreOrOptimize()
        case .edit: ResultCards.editHandler?(item.currentCapture())
        case .copy: item.copy()
        case .saveAs: ResultMenu.saveAs(item)
        case .share: ResultMenu.share(item)
        case .showInFinder:
            if let url = item.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .crop: CropWindowController.open(for: item)
        }
    }
}

/// The file name in the bottom right corner; click it to rename.
private struct NamePill: View {
    @ObservedObject var item: ResultItem
    @Binding var renaming: Bool
    var becomeKey: () -> Void
    @State private var draft = ""
    @State private var hovering = false
    @State private var cursorPushed = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if renaming {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { renaming = false }
                    .onChange(of: focused) { _, isFocused in if !isFocused, renaming { commit() } }
                    .frame(width: 128)
            } else {
                Text(item.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 112)
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.92)))
        .overlay(Capsule().strokeBorder(.white.opacity(hovering ? 0.32 : 0.14), lineWidth: 0.6))
        .onHover { h in
            hovering = h
            if h, !renaming, !cursorPushed {
                NSCursor.iBeam.push()
                cursorPushed = true
            } else if !h, cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .onTapGesture {
            guard !renaming else { return }
            draft = item.name
            becomeKey()
            renaming = true
            DispatchQueue.main.async { focused = true }
        }
    }

    private func commit() {
        item.rename(to: draft)
        renaming = false
    }
}
