import AppKit

/// The pointer for picking a window: a small camera, drawn in code like the system cursors
/// (black body, white outline) so it reads on light and dark windows. The hot spot is the
/// centre of the lens.
@MainActor
enum CameraCursor {
    static let shared: NSCursor = {
        let size = NSSize(width: 28, height: 24)
        let image = NSImage(size: size, flipped: true) { _ in
            draw()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 14, y: 14))
    }()

    /// Draws in a 28 x 24 point flipped space (y down).
    private static func draw() {
        let body = NSBezierPath(roundedRect: NSRect(x: 3, y: 7, width: 22, height: 14), xRadius: 3, yRadius: 3)
        let hump = NSBezierPath(roundedRect: NSRect(x: 9, y: 3.5, width: 10, height: 5), xRadius: 1.5, yRadius: 1.5)
        let outline = NSBezierPath()
        outline.append(body)
        outline.append(hump)

        // White halo first, then the black camera on top.
        NSColor.white.setStroke()
        outline.lineWidth = 3
        outline.lineJoinStyle = .round
        outline.stroke()
        NSColor.black.setFill()
        body.fill()
        hump.fill()

        // Lens: white ring with a dark centre, and a small white flash dot.
        let lensRect = NSRect(x: 9, y: 9, width: 10, height: 10)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: lensRect).fill()
        NSColor.black.setFill()
        NSBezierPath(ovalIn: lensRect.insetBy(dx: 2, dy: 2)).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 20.5, y: 9, width: 2.5, height: 2.5)).fill()
    }
}

extension OverlayState.Mode {
    /// Crosshair for drawing a region, camera for picking a window.
    @MainActor var cursor: NSCursor {
        switch self {
        case .region: return .crosshair
        case .window: return CameraCursor.shared
        }
    }
}
