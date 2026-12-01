import ScreenshotProCore
import SwiftUI

/// Results: the floating card that follows a capture once it is copied or saved.
struct ResultsSettingsTab: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        SettingsTab(restoreDefaults: restoreDefaults) {
            Section("Result Card") {
                Toggle("Show a result card after copying or saving", isOn: $store.settings.showResultCards)
                Picker("Corner", selection: $store.settings.resultCardCorner) {
                    ForEach(ScreenCorner.allCases, id: \.self) { corner in
                        Text(corner.displayName).tag(corner)
                    }
                }
                Picker("Hide after", selection: $store.settings.resultCardAutoHideSeconds) {
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                    Text("Never").tag(0)
                }
                Toggle("Show button names on hover", isOn: $store.settings.resultCardButtonNames)
            }
            Section("Buttons") {
                ForEach(0..<6, id: \.self) { slot in
                    Picker("Button \(slot + 1)", selection: binding(for: slot)) {
                        ForEach(ResultAction.allCases, id: \.self) { action in
                            Label(action.displayName, systemImage: action.symbolName).tag(action)
                        }
                    }
                }
            }
            .disabled(!store.settings.showResultCards)
        }
    }

    private func binding(for slot: Int) -> Binding<ResultAction> {
        Binding(
            get: {
                let actions = store.settings.resultCardActions
                return slot < actions.count ? actions[slot] : ResultAction.defaultButtons[slot]
            },
            set: { action in
                var actions = store.settings.resultCardActions
                while actions.count < 6 { actions.append(ResultAction.defaultButtons[actions.count]) }
                // Picking a button already shown elsewhere swaps the two.
                if let other = actions.firstIndex(of: action), other != slot { actions[other] = actions[slot] }
                actions[slot] = action
                store.settings.resultCardActions = actions
            })
    }

    private func restoreDefaults() {
        store.restore { s, d in
            s.showResultCards = d.showResultCards
            s.resultCardCorner = d.resultCardCorner
            s.resultCardAutoHideSeconds = d.resultCardAutoHideSeconds
            s.resultCardActions = d.resultCardActions
            s.resultCardButtonNames = d.resultCardButtonNames
        }
    }
}
