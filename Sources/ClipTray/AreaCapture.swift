import AppKit

/// Screen-area capture shortcut: tap the modifier (⌘ or ⌥) twice and keep it held on the second press, then drag to
/// mark an area, or click to take the window under the pointer, or the whole screen where there is no window
/// (desktop, menu bar, Dock). Releasing the mouse captures it as PNG and hands it to `onCapture`.
/// Releasing the modifier or pressing any key before that cancels.
///
/// The double tap alone shows nothing: invisible overlays only catch the mouse, so the press and drag don't reach the
/// app underneath, and other shortcuts that start with the same double tap (⌘⌘B) go unnoticed. The interface appears
/// once the pointer has moved `revealDistance`: a small pill next to it names what a click would take (a window, or
/// the screen) and the rest of the screen dims around it. Pressing the mouse starts an area, which dims around it and
/// shows its size. A second after the first movement without a press, a hint bar says how it works. See CaptureUI.
///
/// Watching keys in other apps needs Accessibility; the capture itself needs Screen Recording.
final class AreaCapture: CaptureOverlayState {
    /// Longest press of the modifier that counts as a tap, and longest pause between the tap and the second press.
    private static let tapInterval: TimeInterval = 0.35
    private static let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control, .function]
    /// A drag shorter than this both ways is a click.
    private static let minDragSize: CGFloat = 4
    /// How far the pointer must move from where the double tap was made for the interface to appear.
    static let revealDistance: CGFloat = 6

    /// Called on the main thread with the PNG data of a capture.
    var onCapture: ((Data) -> Void)?

    /// What it copies: the image of the area, or the text in it.
    let mode: CaptureMode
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
    /// From the press to the pointer, while the mouse is down, in global screen coordinates (origin at the bottom left
    /// of the primary screen). A click is a drag that stays within `minDragSize`.
    private var dragRect: NSRect?
    /// Area being marked: `dragRect` once it is more than a click. Until then the target under the press stays shown.
    private(set) var selection: NSRect?
    /// Mouse location during the drag, in global screen coordinates.
    private(set) var pointer: NSPoint?
    /// The window or screen a click would take, while no area is being marked.
    private(set) var hovered: CaptureTarget?
    private let hud = CaptureHUD()
    /// Shows the hint bar once the interface has been up a moment without a press.
    private var hintTimer: Timer?
    private static let hintDelay: TimeInterval = 1.0
    /// The pointer when the double tap armed the capture, and whether it has moved far enough since to show the interface.
    private var armPoint: NSPoint?
    private var isRevealed = false
    /// Read once per double tap, when first needed.
    private var windows: [CaptureTarget.Window]?

    /// The modifier is held after its double tap (e.g. ⌘⌘) and no area is being marked yet.
    var isArmed: Bool { !overlays.isEmpty && dragStart == nil }

    /// `modifier` is the one tapped twice, e.g. `.command` for ⌘⌘.
    init(modifier: NSEvent.ModifierFlags, mode: CaptureMode) {
        self.modifier = modifier
        self.mode = mode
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
            panel.acceptsMouseMovedEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.capture = self
            panel.contentView = view
            panel.orderFrontRegardless()
            return panel
        }
        hud.begin(mode: mode)
        pointer = NSEvent.mouseLocation
        armPoint = pointer
        isRevealed = false
    }

    private static func timer(after seconds: TimeInterval, _ fire: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in fire() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func cancel() {
        guard !overlays.isEmpty else { return }
        hintTimer?.invalidate()
        hintTimer = nil
        hud.end()
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        if dragStart != nil { NSCursor.pop() }
        dragStart = nil
        dragRect = nil
        selection = nil
        pointer = nil
        armPoint = nil
        isRevealed = false
        hovered = nil
        windows = nil
    }

    /// The window or screen under `point`.
    private func target(at point: NSPoint) -> CaptureTarget? {
        if windows == nil { windows = CaptureTarget.windows() }
        return CaptureTarget.under(point, windows: windows ?? [])
    }

    func pointerMoved() {
        guard !overlays.isEmpty, dragStart == nil else { return }
        let point = NSEvent.mouseLocation
        if !isRevealed {
            guard let armPoint, Self.isDeliberate(from: armPoint, to: point) else { return }
            isRevealed = true
            hintTimer = Self.timer(after: Self.hintDelay) { [weak self] in
                guard let self, dragStart == nil, let pointer else { return }
                hud.showHint(at: pointer)
            }
        }
        pointer = point
        hovered = target(at: point)
        refresh()
    }

    /// Whether the pointer moved from `origin` to `point` far enough to mean it, rather than a touch of the mouse.
    static func isDeliberate(from origin: NSPoint, to point: NSPoint) -> Bool {
        hypot(point.x - origin.x, point.y - origin.y) >= revealDistance
    }

    func dragBegan() {
        // Asked here rather than on the double tap, so other uses of ⌘⌘ (e.g. Siri) never bring up the prompt.
        guard CGPreflightScreenCaptureAccess() else {
            cancel()
            CGRequestScreenCaptureAccess()
            return
        }
        NSCursor.crosshair.push()
        hintTimer?.invalidate()
        hud.hideHint()
        dragStart = NSEvent.mouseLocation
        updateSelection()
    }

    func dragMoved() {
        updateSelection()
    }

    func dragEnded() {
        updateSelection()
        var target: CaptureTarget?
        if let rect = dragRect, let dragStart {
            if rect.width < Self.minDragSize, rect.height < Self.minDragSize {
                target = self.target(at: dragStart)
            } else if rect.width >= Self.minDragSize, rect.height >= Self.minDragSize {
                target = .area(rect)
            }
        }
        cancel()
        guard let target else { return }
        // Lets the window server remove the overlays before the capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.capture(target) }
    }

    private func updateSelection() {
        guard let dragStart else { return }
        let point = NSEvent.mouseLocation
        pointer = point
        let rect = NSRect(x: min(dragStart.x, point.x), y: min(dragStart.y, point.y),
                          width: abs(point.x - dragStart.x), height: abs(point.y - dragStart.y))
        dragRect = rect
        selection = rect.width >= Self.minDragSize || rect.height >= Self.minDragSize ? rect : nil
        refresh()
    }

    /// Redraws the overlays and says in the HUD what the click or release would take.
    private func refresh() {
        overlays.forEach { ($0.contentView as? SelectionView)?.update() }
        guard let pointer else { return }
        if let selection {
            hud.update(title: "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))",
                       subtitle: "Release to \(mode.action)", near: pointer)
        } else if let hovered {
            hud.update(title: hovered.name, subtitle: "Click to \(mode.action)", near: pointer)
        }
    }

    /// Captures to a file rather than with -c, so the clipboard change is not credited to the frontmost app.
    private func capture(_ target: CaptureTarget) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ClipTray-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // Without -x, screencapture plays the system screenshot sound (if UI sound effects are on).
        process.arguments = ["-t", "png"] + target.screencaptureArguments + [file.path]
        process.terminationHandler = { [weak self] _ in
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            guard let data else { return }
            DispatchQueue.main.async { self?.onCapture?(data) }
        }
        try? process.run()
    }
}
