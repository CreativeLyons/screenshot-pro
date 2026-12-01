import ScreenshotProCore
import SwiftUI

/// Results: the floating card that follows each screen capture.
struct ResultsSettingsTab: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        SettingsTab(restoreDefaults: restoreDefaults) {
            Section("Result Card") {
                Toggle("Show a floating card after each screenshot", isOn: $store.settings.showResultCards)
                Text("The card replaces the capture window. Turn it off to be asked where each capture goes instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Corner", selection: $store.settings.resultCardCorner) {
                    ForEach(ScreenCorner.allCases, id: \.self) { corner in
                        Text(corner.displayName).tag(corner)
                    }
                }
                Picker("Close after", selection: $store.settings.resultCardHideAfterSeconds) {
                    Text("Never (close it yourself)").tag(0)
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                }
                Toggle("Show button names on hover", isOn: $store.settings.resultCardButtonNames)
            }
            Section("Buttons") {
                ForEach(0..<ResultAction.slots, id: \.self) { slot in
                    Picker(slot < ResultAction.perRow ? "Top row \(slot + 1)" : "Bottom row \(slot - ResultAction.perRow + 1)", selection: binding(for: slot)) {
                        ForEach(ResultAction.allCases, id: \.self) { action in
                            Label(action.displayName, systemImage: action.symbolName).tag(action)
                        }
                    }
                }
            }
            .disabled(!store.settings.showResultCards)
        }
    }

    private func filled(_ actions: [ResultAction]) -> [ResultAction] {
        var actions = Array(actions.prefix(ResultAction.slots))
        for d in ResultAction.defaultButtons where actions.count < ResultAction.slots && !actions.contains(d) {
            actions.append(d)
        }
        return actions
    }

    private func binding(for slot: Int) -> Binding<ResultAction> {
        Binding(
            get: { filled(store.settings.resultCardButtons)[slot] },
            set: { action in
                var actions = filled(store.settings.resultCardButtons)
                // Picking a button already shown elsewhere swaps the two.
                if let other = actions.firstIndex(of: action), other != slot { actions[other] = actions[slot] }
                actions[slot] = action
                store.settings.resultCardButtons = actions
            })
    }

    private func restoreDefaults() {
        store.restore { s, d in
            s.showResultCards = d.showResultCards
            s.resultCardCorner = d.resultCardCorner
            s.resultCardHideAfterSeconds = d.resultCardHideAfterSeconds
            s.resultCardButtons = d.resultCardButtons
            s.resultCardButtonNames = d.resultCardButtonNames
        }
    }
}
