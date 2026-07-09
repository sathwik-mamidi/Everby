import AppKit

enum EverbyBrand {
    static func logoImage() -> NSImage {
        if let url = Bundle.main.url(forResource: "EverbyLogo", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = false
            return image
        }

        return fallbackLogo()
    }

    /// Logo inset to Apple's 824/1024 icon grid so a runtime-assigned dock icon
    /// sits at the same visual size as other apps' icons.
    static func dockIconImage() -> NSImage {
        let canvas: CGFloat = 1024
        let content: CGFloat = 824
        let inset = (canvas - content) / 2
        let logo = logoImage()

        let image = NSImage(size: NSSize(width: canvas, height: canvas))
        image.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        logo.draw(
            in: NSRect(x: inset, y: inset, width: content, height: content),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        image.unlockFocus()
        return image
    }

    private static func fallbackLogo() -> NSImage {
        let size = NSSize(width: 1024, height: 1024)
        let image = NSImage(size: size)
        image.lockFocus()

        let rect = NSRect(origin: .zero, size: size)
        NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.13, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 220, yRadius: 220).fill()

        NSColor(calibratedRed: 0.10, green: 0.48, blue: 0.95, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 188, y: 188, width: 648, height: 648)).fill()

        NSColor(calibratedRed: 0.11, green: 0.78, blue: 0.63, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 588, y: 604, width: 148, height: 148)).fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 430, weight: .bold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]
        NSString(string: "C").draw(in: NSRect(x: 0, y: 265, width: 1024, height: 520), withAttributes: attributes)

        image.unlockFocus()
        return image
    }
}
