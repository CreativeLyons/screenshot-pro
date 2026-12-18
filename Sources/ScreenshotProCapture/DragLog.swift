import AppKit

/// Diagnostic trace of the selection overlay's mouse handling, appended to
/// ~/Library/Logs/ScreenshotPro/drag.log. Used to find why a region drag can end before the
/// button is released.
enum DragLog {
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ScreenshotPro")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("drag.log")
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func note(_ message: String) {
        let line = "\(formatter.string(from: Date())) buttons=\(NSEvent.pressedMouseButtons) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// One mouse event with where it came from: a source PID of 0 is the hardware.
    static func event(_ name: String, _ event: NSEvent, window: NSWindow?) {
        let cg = event.cgEvent
        let pid = cg?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1
        let stateID = cg?.getIntegerValueField(.eventSourceStateID) ?? -1
        let pressure = String(format: "%.2f", event.pressure)
        note("\(name) win=\(window?.windowNumber ?? -1) key=\(window?.isKeyWindow ?? false) "
             + "loc=\(NSEvent.mouseLocation) clicks=\(event.clickCount) pressure=\(pressure) "
             + "subtype=\(event.subtype.rawValue) srcPID=\(pid) srcState=\(stateID) active=\(NSApp.isActive)")
    }
}
