import Carbon.HIToolbox
import Foundation
import ScreenshotProCore

/// Single keys that act on the card under the pointer: S saves, T copies text, E edits, C copies,
/// K crops, minus downscales, Esc dismisses. They are Carbon hotkeys, registered only while the
/// pointer is on a card, so typing in other apps is untouched the rest of the time and no
/// keyboard focus is taken.
@MainActor
final class ResultHoverKeys {
    static let shared = ResultHoverKeys()

    nonisolated private static let signature: OSType = 0x5350_5243 // "SPRC"
    private static let escapeID: UInt32 = 1000

    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private var actions: [UInt32: ResultAction] = [:]
    private var onAction: ((ResultAction) -> Void)?
    private var onEscape: (() -> Void)?

    private init() {}

    var isActive: Bool { !refs.isEmpty }

    func start(onAction: @escaping (ResultAction) -> Void, onEscape: @escaping () -> Void) {
        stop()
        self.onAction = onAction
        self.onEscape = onEscape
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == ResultHoverKeys.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ResultHoverKeys.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, &handlerRef)

        var bindings: [(UInt32, UInt32)] = [(UInt32(kVK_Escape), Self.escapeID)]
        for (i, action) in ResultAction.allCases.enumerated() {
            guard let key = action.key, let code = Self.keyCode(key) else { continue }
            let id = UInt32(i + 1)
            actions[id] = action
            bindings.append((code, id))
        }
        for (code, id) in bindings {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(code, 0, EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) }
        }
    }

    func stop() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        actions.removeAll()
        onAction = nil
        onEscape = nil
    }

    private func fire(_ id: UInt32) {
        if id == Self.escapeID {
            onEscape?()
        } else if let action = actions[id] {
            onAction?(action)
        }
    }

    private static func keyCode(_ key: Character) -> UInt32? {
        switch key {
        case "s": return UInt32(kVK_ANSI_S)
        case "t": return UInt32(kVK_ANSI_T)
        case "e": return UInt32(kVK_ANSI_E)
        case "c": return UInt32(kVK_ANSI_C)
        case "k": return UInt32(kVK_ANSI_K)
        case "-": return UInt32(kVK_ANSI_Minus)
        default: return nil
        }
    }
}
