import AppKit

/// Template image for the menu bar: a small calendar page showing today's day of the month.
enum StatusIcon {
    /// With `badge`, adds a dot in that colour at the top right; the image is then not a template, and the
    /// page is drawn in the menu bar's label colour, resolved when it is drawn.
    static func image(for date: Date, badge: NSColor? = nil) -> NSImage {
        let day = Calendar.current.component(.day, from: date)
        let dot = NSRect(x: 12.5, y: 10.5, width: 7, height: 7)
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { bounds in
            NSGraphicsContext.saveGraphicsState()
            if badge != nil {
                // Leave a gap around the dot so it stands apart from the page outline.
                let clip = NSBezierPath(rect: bounds)
                clip.appendOval(in: dot.insetBy(dx: -1.2, dy: -1.2))
                clip.windingRule = .evenOdd
                clip.addClip()
            }
            let page = NSRect(x: 1.5, y: 1, width: 15, height: 14.5)
            let body = NSBezierPath(roundedRect: page, xRadius: 3.2, yRadius: 3.2)
            let ink = badge == nil ? NSColor.black : NSColor.labelColor
            ink.set()
            body.lineWidth = 1.3
            body.stroke()
            NSGraphicsContext.saveGraphicsState()
            body.addClip()
            NSRect(x: 0, y: 11.5, width: 18, height: 6).fill()
            NSGraphicsContext.restoreGraphicsState()

            let text = "\(day)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .foregroundColor: ink,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: page.midX - size.width / 2, y: 1 + (10.5 - size.height) / 2), withAttributes: attributes)

            NSGraphicsContext.restoreGraphicsState()
            if let badge {
                badge.setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        image.isTemplate = badge == nil
        image.accessibilityDescription = "CalTray"
        return image
    }
}
