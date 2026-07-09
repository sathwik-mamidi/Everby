import AppKit

@MainActor
enum WindowPositioning {
    static func placeTopRight(_ window: NSWindow, margin: CGFloat = 18) {
        let screen = NSScreen.main ?? window.screen
        guard let visibleFrame = screen?.visibleFrame else {
            return
        }

        let frame = window.frame
        let x = visibleFrame.maxX - frame.width - margin
        let y = visibleFrame.maxY - frame.height - margin
        window.setFrameOrigin(NSPoint(x: max(visibleFrame.minX + margin, x), y: max(visibleFrame.minY + margin, y)))
    }
}
