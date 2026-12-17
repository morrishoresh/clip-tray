import AppKit

/// Menu-bar template image: two clip cards fanned out of a tray. With `collecting`, a dot in the corner says that the
/// temporary tray is open and takes the copies.
enum MenuBarIcon {
    static func make(collecting: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Back card, tilted left.
            context.saveGState()
            context.translateBy(x: 7, y: 10)
            context.rotate(by: 14 * .pi / 180)
            let back = NSBezierPath(roundedRect: NSRect(x: -3.6, y: -5, width: 7.2, height: 9.5), xRadius: 1.6, yRadius: 1.6)
            back.lineWidth = 1.3
            back.stroke()
            context.restoreGState()

            // Front card, tilted right; its body erases the back card where they overlap.
            context.saveGState()
            context.translateBy(x: 11, y: 10)
            context.rotate(by: -8 * .pi / 180)
            let frontRect = NSRect(x: -3.6, y: -5, width: 7.2, height: 9.5)
            let front = NSBezierPath(roundedRect: frontRect, xRadius: 1.6, yRadius: 1.6)
            context.setBlendMode(.clear)
            front.fill()
            context.setBlendMode(.normal)
            front.lineWidth = 1.3
            front.stroke()
            // Text lines on the front card.
            for (y, width) in [(2.0, 4.0), (0.0, 4.0), (-2.0, 2.6)] {
                NSBezierPath(roundedRect: NSRect(x: -2, y: y - 0.5, width: width, height: 1), xRadius: 0.5, yRadius: 0.5).fill()
            }
            context.restoreGState()

            // Tray: erase behind it, then a rounded U holding the cards.
            let trayBody = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.2, width: 15, height: 5.6), xRadius: 2.2, yRadius: 2.2)
            context.setBlendMode(.clear)
            trayBody.fill()
            context.setBlendMode(.normal)
            let tray = NSBezierPath()
            tray.move(to: NSPoint(x: 2, y: 7))
            tray.line(to: NSPoint(x: 2, y: 4))
            tray.appendArc(withCenter: NSPoint(x: 4.5, y: 4), radius: 2.5, startAngle: 180, endAngle: 270)
            tray.line(to: NSPoint(x: 13.5, y: 1.5))
            tray.appendArc(withCenter: NSPoint(x: 13.5, y: 4), radius: 2.5, startAngle: 270, endAngle: 360)
            tray.line(to: NSPoint(x: 16, y: 7))
            tray.lineWidth = 1.5
            tray.lineCapStyle = .round
            tray.lineJoinStyle = .round
            tray.stroke()
            // Rim line across the tray mouth.
            let rim = NSBezierPath()
            rim.move(to: NSPoint(x: 2, y: 7))
            rim.line(to: NSPoint(x: 16, y: 7))
            rim.lineWidth = 1.5
            rim.lineCapStyle = .round
            rim.stroke()

            if collecting {
                // Cut a gap around the dot so it stands apart from the cards.
                let center = NSPoint(x: 14.6, y: 14.6)
                context.setBlendMode(.clear)
                NSBezierPath(ovalIn: NSRect(x: center.x - 4.2, y: center.y - 4.2, width: 8.4, height: 8.4)).fill()
                context.setBlendMode(.normal)
                NSBezierPath(ovalIn: NSRect(x: center.x - 2.9, y: center.y - 2.9, width: 5.8, height: 5.8)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ClipTray"
        return image
    }
}
