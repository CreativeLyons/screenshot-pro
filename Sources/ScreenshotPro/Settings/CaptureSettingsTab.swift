import ScreenshotProCore
import SwiftUI

/// Capture: mouse pointer, magnifier, window shadow and the delay before capturing.
struct CaptureSettingsTab: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        SettingsTab(restoreDefaults: restoreDefaults) {
            Section("Capture") {
                Toggle("Capture mouse pointer", isOn: $store.settings.captureMousePointer)
                Toggle("Always show the magnifier while selecting a region", isOn: $store.settings.alwaysShowMagnifier)
                Text("When off, hold Shift while selecting to show it. Z switches it on or off for one capture.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Include window shadow in window captures", isOn: $store.settings.windowShadow)
            }
            Section("Screenshot History") {
                Stepper(value: $store.settings.historyLimit, in: 0...100) {
                    LabeledContent("Keep the last") {
                        Text(store.settings.historyLimit == 0 ? "None (off)" : "\(store.settings.historyLimit) screenshots")
                            .monospacedDigit()
                    }
                }
                Picker("Move to the Trash after", selection: $store.settings.historyMaxAgeDays) {
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("1 week").tag(7)
                    Text("2 weeks").tag(14)
                    Text("1 month").tag(30)
                    Text("Never").tag(0)
                }
                Picker("Filmstrip and clothesline size", selection: $store.settings.historyStripSize) {
                    ForEach(HistoryStripSize.allCases, id: \.self) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("Auto-hide the filmstrip", isOn: $store.settings.historyAutoHide)
                Text("Screen captures are kept in a filmstrip you open from the menu bar or with its hotkey: click one to open it, \u{2318}-click to copy it, drag it into any app, right click for more. Drag its grab bar anywhere: dropped near a screen edge it docks there and auto-hides, tucking into a small tab that slides out when you point at it, like the Dock; dropped anywhere else it stays pinned where you left it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Or hang them on the clothesline: point at the Screenshot Pro menu bar icon and click the small arrow under it. The line drops along the top of the screen; the arrows, the Left and Right keys or a sideways scroll pull it along. Each screenshot is kept as a PNG file, so a long history takes more disk space.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Close the clothesline after", selection: $store.settings.clotheslineAutoCloseSeconds) {
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("20 seconds").tag(20)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("Never").tag(0)
                }
                Toggle("Learning mode: show hints on the clothesline", isOn: $store.settings.clotheslineLearningMode)
            }
            Section("Delay") {
                Stepper(value: $store.settings.captureDelay, in: 0...10, step: 1) {
                    LabeledContent("Wait before capturing") {
                        Text(delayText)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private var delayText: String {
        let seconds = Int(store.settings.captureDelay)
        switch seconds {
        case 0: return "No delay"
        case 1: return "1 second"
        default: return "\(seconds) seconds"
        }
    }

    private func restoreDefaults() {
        store.restore { s, d in
            s.captureMousePointer = d.captureMousePointer
            s.alwaysShowMagnifier = d.alwaysShowMagnifier
            s.windowShadow = d.windowShadow
            s.captureDelay = d.captureDelay
            s.historyLimit = d.historyLimit
            s.historyMaxAgeDays = d.historyMaxAgeDays
            s.historyStripSize = d.historyStripSize
            s.historyAutoHide = d.historyAutoHide
        }
    }
}
