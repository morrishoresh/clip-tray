import AppKit

/// Floating preview of a fresh area capture, centered on the mouse pointer and shown on every desktop.
/// Dragging it drops the capture into an app, also on another desktop reached during the drag.
/// A drag that rests at the left or right screen edge switches to the desktop on that side, as ⌃← and ⌃→ do.
/// Untouched, it shrinks away after `lifetime`; the pointer resting on it holds it.
final class CaptureThumbnail: NSObject, NSDraggingSource {
    /// Seconds a thumbnail stays when untouched; 0 turns thumbnails off. Kept across launches.
    static var lifetime: TimeInterval {
        get { UserDefaults.standard.object(forKey: lifetimeKey) as? Double ?? 5 }
        set { UserDefaults.standard.set(newValue, forKey: lifetimeKey) }
    }
    static let lifetimeChoices: [TimeInterval] = [0, 3, 5, 10, 30]
    private static let lifetimeKey = "captureThumbnailSeconds"

    private static let maxSide: CGFloat = 200
    private static let margin: CGFloat = 20
    private static let animationDuration: TimeInterval = 0.25
    /// Size, relative to the full thumbnail, it grows from and shrinks to.
    private static let collapsedScale: CGFloat = 0.6
    /// Rest at a screen edge during a drag before the desktop switches, and between further switches.
    private static let edgeDelay: TimeInterval = 0.6
    /// Distance from a screen edge that counts as at the edge.
    private static let edgeZone: CGFloat = 3

    /// Called after the capture was dropped into an app.
    var onDropped: ((ClipItem) -> Void)?

    private var panel: NSPanel?
    private var item: ClipItem?
    /// The capture being dragged, for a drop in the temporary tray.
    var draggedItem: ClipItem? { isDragging ? item : nil }
    private var hideTimer: Timer?
    private var isHovered = false
    private var isDragging = false
    /// Direction of the edge the drag rests at: -1 left, 1 right, 0 none.
    private var edgeDirection = 0
    private var edgeTimer: Timer?

    func show(_ item: ClipItem, image: NSImage) {
        guard Self.lifetime > 0 else { return }
        dismiss(animated: false)
        self.item = item

        let scale = min(1, Self.maxSide / max(image.size.width, image.size.height, 1))
        let size = NSSize(width: max(40, (image.size.width * scale).rounded()), height: max(40, (image.size.height * scale).rounded()))
        guard let frame = Self.frame(of: size, centeredAt: NSEvent.mouseLocation) else { return }

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let view = ThumbnailView(image: image, owner: self)
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        self.panel = panel

        // Grows from its center while fading in.
        panel.setFrame(Self.collapsed(frame), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        guard !isHovered, !isDragging else { return }
        let timer = Timer(timeInterval: Self.lifetime, repeats: false) { [weak self] _ in self?.dismiss(animated: true) }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    /// Centered on `point`, kept inside the usable area of the screen it is on.
    private static func frame(of size: NSSize, centeredAt point: NSPoint) -> NSRect? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main else { return nil }
        let visible = screen.visibleFrame.insetBy(dx: margin, dy: margin)
        let x = min(max(point.x - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(point.y - size.height / 2, visible.minY), visible.maxY - size.height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private static func collapsed(_ frame: NSRect) -> NSRect {
        frame.insetBy(dx: frame.width * (1 - collapsedScale) / 2, dy: frame.height * (1 - collapsedScale) / 2)
    }

    /// Shrinks toward its center, fading out.
    func dismiss(animated: Bool) {
        hideTimer?.invalidate()
        hideTimer = nil
        guard let panel else { return }
        self.panel = nil
        item = nil
        isHovered = false
        isDragging = false
        guard animated else {
            panel.orderOut(nil)
            return
        }
        let target = Self.collapsed(panel.frame)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    // MARK: - Pointer

    fileprivate func closeClicked() {
        dismiss(animated: true)
    }

    fileprivate func hoverChanged(_ hovered: Bool) {
        isHovered = hovered
        if hovered { hideTimer?.invalidate() } else { scheduleHide() }
    }

    fileprivate func beginDrag(from view: NSView, event: NSEvent, image: NSImage) {
        guard let item, !isDragging else { return }
        let writer: NSPasteboardWriting = PastedFilePromise(item: item) ?? image
        let draggingItem = NSDraggingItem(pasteboardWriter: writer)
        draggingItem.setDraggingFrame(view.bounds, contents: image)
        isDragging = true
        hideTimer?.invalidate()
        let session = view.beginDraggingSession(with: [draggingItem], event: event, source: self)
        // Where no app takes it, the thumbnail moves to the drop point instead.
        session.animatesToStartingPositionsOnCancelOrFail = false
        panel?.animator().alphaValue = 0.4
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Inside the app, only the temporary tray takes it.
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(screenPoint, $0.frame, false) }
        var direction = 0
        if let frame = screen?.frame {
            if screenPoint.x <= frame.minX + Self.edgeZone { direction = -1 }
            if screenPoint.x >= frame.maxX - Self.edgeZone { direction = 1 }
        }
        guard direction != edgeDirection else { return }
        edgeDirection = direction
        edgeTimer?.invalidate()
        edgeTimer = nil
        guard direction != 0 else { return }
        let timer = Timer(timeInterval: Self.edgeDelay, repeats: true) { [weak self] _ in
            guard let self else { return }
            Self.switchDesktop(self.edgeDirection)
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeTimer = timer
    }

    /// Posts ⌃← or ⌃→, the system shortcuts for the desktop to the left or right.
    private static func switchDesktop(_ direction: Int) {
        let keyCode: CGKeyCode = direction < 0 ? 123 : 124
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            event.post(tap: .cghidEventTap)
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        edgeTimer?.invalidate()
        edgeTimer = nil
        edgeDirection = 0
        if !operation.isEmpty, let item {
            onDropped?(item)
            dismiss(animated: true)
            return
        }
        if let panel, let frame = Self.frame(of: panel.frame.size, centeredAt: NSEvent.mouseLocation) {
            panel.setFrame(frame, display: true)
        }
        panel?.animator().alphaValue = 1
        // The pointer may have left during the drag without an exit event reaching the view.
        isHovered = panel.map { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? false
        scheduleHide()
    }
}

/// The capture with rounded corners and a light border; starts a drag and reports the pointer resting on it.
/// A chip says it was copied, and while the pointer is on it, that it can be dragged into an app.
final class ThumbnailView: NSView {
    private let image: NSImage
    private weak var owner: CaptureThumbnail?
    private var mouseDownEvent: NSEvent?
    private let scrim = PassthroughView()
    private let chip = ThumbnailChip()
    private let closeButton = NSButton()

    /// Below this size the chip would cover the capture.
    private static let chipMinimum = NSSize(width: 96, height: 64)
    private static let chipInset: CGFloat = 6

    init(image: NSImage, owner: CaptureThumbnail) {
        self.image = image
        self.owner = owner
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Design.cardRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.contents = image
        layer?.contentsGravity = .resizeAspect

        // Darkens the capture a little while the pointer is on it, so the chip and the close button stand out.
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor
        scrim.alphaValue = 0
        addSubview(scrim)

        chip.setFrameOrigin(NSPoint(x: Self.chipInset, y: Self.chipInset))
        addSubview(chip)

        let symbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold)
                .applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.55)])))
        closeButton.image = symbol
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.toolTip = "Close"
        closeButton.isHidden = true
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scrim.frame = bounds
        chip.isHidden = newSize.width < Self.chipMinimum.width || newSize.height < Self.chipMinimum.height
    }

    /// The look while the pointer is on the thumbnail, or off it.
    func setHovered(_ hovered: Bool) {
        closeButton.isHidden = !hovered
        chip.show(hovered ? .drag : .copied)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            scrim.animator().alphaValue = hovered ? 1 : 0
        }
    }

    @objc private func close() { owner?.closeClicked() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        owner?.hoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        owner?.hoverChanged(false)
    }

    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard dx * dx + dy * dy > 9 else { return }
        mouseDownEvent = nil
        owner?.beginDrag(from: self, event: start, image: image)
    }

    override func mouseUp(with event: NSEvent) { mouseDownEvent = nil }
}

/// A view that lets every mouse event through to the view under it.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A small dark label on the thumbnail: a symbol and a line of text.
private final class ThumbnailChip: NSView {
    enum Content {
        case copied
        case drag
    }

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private static let height: CGFloat = 22
    private static let iconSide: CGFloat = 14

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.74).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        layer?.borderWidth = 0.5
        layer?.cornerRadius = Self.height / 2
        icon.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byClipping
        addSubview(icon)
        addSubview(label)
        show(.copied)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ content: Content) {
        let symbol: String
        let tint: NSColor
        let text: String
        switch content {
        case .copied:
            symbol = "checkmark.circle.fill"
            tint = .systemGreen
            text = "Copied"
        case .drag:
            symbol = "arrow.up.forward.app"
            tint = .white
            text = "Drag into an app"
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        icon.contentTintColor = tint
        label.stringValue = text
        label.sizeToFit()
        let iconX: CGFloat = 7
        let labelX = iconX + Self.iconSide + 4
        setFrameSize(NSSize(width: (labelX + label.frame.width + 8).rounded(.up), height: Self.height))
        icon.frame = NSRect(x: iconX, y: (Self.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
        label.frame.origin = NSPoint(x: labelX, y: ((Self.height - label.frame.height) / 2).rounded())
    }
}
