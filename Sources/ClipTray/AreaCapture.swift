import AppKit

/// Screen-area capture shortcut: tap the modifier (⌘ or ⌥) twice and keep it held on the second press, then drag to
/// mark an area. Releasing the mouse captures the area as PNG and hands it to `onCapture`.
/// Releasing the modifier or pressing any key before that cancels.
///
/// After the second press nothing is shown: invisible overlays only catch the mouse, so the press and drag
/// don't reach the app underneath. The cursor and selection rectangle appear once the mouse is pressed.
///
/// Watching keys in other apps needs Accessibility; the capture itself needs Screen Recording.
final class AreaCapture {
    /// Longest press of the modifier that counts as a tap, and longest pause between the tap and the second press.
    private static let tapInterval: TimeInterval = 0.35
    private static let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control, .function]

    /// Called on the main thread with the PNG data of a captured area.
    var onCapture: ((Data) -> Void)?

    /// The modifier tapped twice.
    private let modifier: NSEvent.ModifierFlags
    /// Modifiers that must be up when the modifier is pressed.
    private let otherModifiers: NSEvent.ModifierFlags

    private var monitors: [Any] = []
    private var modifierIsDown = false
    private var modifierDownAt = Date.distantPast
    /// Nothing else was pressed or clicked since the modifier went down.
    private var pressIsClean = false
    /// End of the last clean tap of the modifier.
    private var tapEndedAt: Date?

    private var overlays: [NSPanel] = []
    private var dragStart: NSPoint?
    /// Area being marked, in global screen coordinates (origin at the bottom left of the primary screen).
    private(set) var selection: NSRect?
    /// Mouse location during the drag, in global screen coordinates.
    private(set) var pointer: NSPoint?

    /// The modifier is held after its double tap (e.g. ⌘⌘) and no area is being marked yet.
    var isArmed: Bool { !overlays.isEmpty && dragStart == nil }

    /// `modifier` is the one tapped twice, e.g. `.command` for ⌘⌘.
    init(modifier: NSEvent.ModifierFlags) {
        self.modifier = modifier
        otherModifiers = Self.modifiers.subtracting(modifier)
    }

    /// Ends the double tap without capturing, e.g. after ⌘⌘V.
    func disarm() {
        tapEndedAt = nil
        cancel()
    }

    func start() {
        // Global monitors only receive events once Accessibility is granted; checks again until then.
        guard AXIsProcessTrusted() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
            return
        }
        let types: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(monitor)
        }
        // Events sent to this app (e.g. while the tray panel is key) bypass global monitors.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitors.append(monitor)
        }
    }

    // MARK: - Shortcut

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let down = flags.contains(modifier)
            guard down != modifierIsDown else {
                // Another modifier changed while this one is held, e.g. ⌘⇧.
                pressIsClean = false
                return
            }
            modifierIsDown = down
            down ? modifierPressed(alone: flags.isDisjoint(with: otherModifiers)) : modifierReleased()
        case .keyDown, .leftMouseDown, .rightMouseDown:
            // Overlay clicks are its own drag, not an interruption.
            if event.type == .leftMouseDown, overlays.contains(where: { $0 === event.window }) { return }
            pressIsClean = false
            tapEndedAt = nil
            if event.type == .keyDown { cancel() }
        default:
            break
        }
    }

    private func modifierPressed(alone: Bool) {
        let now = Date()
        if alone, let tapEndedAt, now.timeIntervalSince(tapEndedAt) < Self.tapInterval {
            self.tapEndedAt = nil
            pressIsClean = false
            begin()
            return
        }
        modifierDownAt = now
        pressIsClean = alone
    }

    private func modifierReleased() {
        let now = Date()
        tapEndedAt = pressIsClean && now.timeIntervalSince(modifierDownAt) < Self.tapInterval ? now : nil
        pressIsClean = false
        cancel()
    }

    // MARK: - Overlay

    private func begin() {
        guard overlays.isEmpty else { return }
        overlays = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.capture = self
            panel.contentView = view
            panel.orderFrontRegardless()
            return panel
        }
    }

    private func cancel() {
        guard !overlays.isEmpty else { return }
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        if dragStart != nil { NSCursor.pop() }
        dragStart = nil
        selection = nil
        pointer = nil
    }

    fileprivate func dragBegan() {
        // Asked here rather than on the double tap, so other uses of ⌘⌘ (e.g. Siri) never bring up the prompt.
        guard CGPreflightScreenCaptureAccess() else {
            cancel()
            CGRequestScreenCaptureAccess()
            return
        }
        NSCursor.crosshair.push()
        dragStart = NSEvent.mouseLocation
        updateSelection()
    }

    fileprivate func dragMoved() {
        updateSelection()
    }

    fileprivate func dragEnded() {
        updateSelection()
        let rect = selection
        cancel()
        guard let rect, rect.width >= 4, rect.height >= 4 else { return }
        // Lets the window server remove the overlays before the capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.capture(rect) }
    }

    private func updateSelection() {
        guard let dragStart else { return }
        let point = NSEvent.mouseLocation
        pointer = point
        selection = NSRect(x: min(dragStart.x, point.x), y: min(dragStart.y, point.y),
                           width: abs(point.x - dragStart.x), height: abs(point.y - dragStart.y))
        overlays.forEach { $0.contentView?.needsDisplay = true }
    }

    /// `screencapture -R` takes top-left-origin coordinates relative to the primary screen.
    /// Captures to a file rather than with -c, so the clipboard change is not credited to the frontmost app.
    private func capture(_ rect: NSRect) {
        guard let primary = NSScreen.screens.first else { return }
        let top = primary.frame.maxY - rect.maxY
        let region = [rect.minX, top, rect.width, rect.height].map { String(Int($0.rounded())) }.joined(separator: ",")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ClipTray-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // Without -x, screencapture plays the system screenshot sound (if UI sound effects are on).
        process.arguments = ["-t", "png", "-R", region, file.path]
        process.terminationHandler = { [weak self] _ in
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            guard let data else { return }
            DispatchQueue.main.async { self?.onCapture?(data) }
        }
        try? process.run()
    }
}

/// Transparent; draws only the marked area, styled like the system's ⌘⇧4 selection:
/// translucent gray fill, thin light border, and the size next to the pointer.
private final class SelectionView: NSView {
    weak var capture: AreaCapture?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { capture?.dragBegan() }
    override func mouseDragged(with event: NSEvent) { capture?.dragMoved() }
    override func mouseUp(with event: NSEvent) { capture?.dragEnded() }

    override func draw(_ dirtyRect: NSRect) {
        guard let selection = capture?.selection, let window else { return }
        let rect = window.convertFromScreen(selection)
        NSColor(white: 0.5, alpha: 0.3).setFill()
        rect.fill()
        NSColor(white: 1, alpha: 0.7).setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()

        guard let pointer = capture?.pointer, window.frame.contains(pointer) else { return }
        let point = window.convertPoint(fromScreen: pointer)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
        ]
        let label = "\(Int(selection.width.rounded()))\n\(Int(selection.height.rounded()))"
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(at: NSPoint(x: point.x + 12, y: point.y - 12 - size.height), withAttributes: attributes)
    }
}
