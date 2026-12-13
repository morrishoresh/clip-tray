import AppKit
import SwiftUI

/// Top-left corner the tray was dragged to, in screen coordinates, kept across launches; nil puts it under the status item.
final class PanelPosition: ObservableObject {
    private static let key = "trayTopLeft"

    @Published var topLeft: NSPoint? = UserDefaults.standard.string(forKey: PanelPosition.key).map(NSPointFromString) {
        didSet { UserDefaults.standard.set(topLeft.map(NSStringFromPoint), forKey: Self.key) }
    }
}

/// Borderless floating panel used for the tray instead of NSPopover, which closes itself
/// when other apps activate. This panel only closes when AppDelegate orders it out.
final class TrayPanel: NSPanel {
    private weak var anchor: NSStatusBarButton?
    private let position: PanelPosition
    private var resizeObserver: NSObjectProtocol?
    private var mouseDown: NSEvent?
    /// Card under the previous mouse-down; a double-click pastes only if both clicks hit the same card.
    private var lastClickedCard: UUID?
    private var band: Band?
    /// Mouse-up that finished a selection rectangle; TrayView ignores the tap SwiftUI reports for it.
    private var bandMouseUp: TimeInterval?
    /// Called once the pointer moves a few points after a mouse-down on a card.
    /// Returns true when it started a dragging session.
    var onCardDrag: ((CardAnchorView, NSEvent) -> Bool)?
    /// Called on a double-click on a card.
    var onCardDoubleClick: ((UUID) -> Void)?
    /// Called on a mouse-down without ⌘ or ⇧ on grid space that has no card.
    var onEmptyGridClick: (() -> Void)?
    /// Called on a ⌘-mouse-down in the grid.
    var onBandBegan: (() -> Void)?
    /// Called while the selection rectangle is dragged, with the visible cards it touches.
    var onBandChanged: ((Set<UUID>) -> Void)?
    /// Called with the pasteboard of a drag dropped on the tray from another app. Returns true if it was recorded.
    var onDrop: ((NSPasteboard) -> Bool)? {
        get { dropView.onDrop }
        set { dropView.onDrop = newValue }
    }
    /// Called when a drag from another app enters or leaves the tray.
    var onDropTargeted: ((Bool) -> Void)? {
        get { dropView.onTargeted }
        set { dropView.onTargeted = newValue }
    }
    private var dropView: DropHostingView<AnyView> { contentView as! DropHostingView<AnyView> }

    init<Content: View>(rootView: Content, anchor: NSStatusBarButton, position: PanelPosition) {
        self.anchor = anchor
        self.position = position
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = rootView
            .background(GlassBackground(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        contentView = DropHostingView(rootView: AnyView(content))

        // The tray grows as items are added; keep the top edge where it is, below the menu bar or where it was dragged.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: self, queue: .main) { [weak self] _ in
            self?.reposition()
        }
    }

    deinit {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
    }

    override var canBecomeKey: Bool { true }

    /// Starts card drags here rather than with SwiftUI's .onDrag, which carries a single item.
    /// A drag that starts with ⌘ held draws a selection rectangle instead.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            mouseDown = event
            let card = contentView?.cardAnchor(at: event.locationInWindow)?.itemID
            defer { lastClickedCard = card }
            if let card, event.clickCount == 2, card == lastClickedCard,
               event.modifierFlags.isDisjoint(with: [.command, .shift]) {
                mouseDown = nil
                onCardDoubleClick?(card)
                return
            }
            if card == nil, event.modifierFlags.isDisjoint(with: [.command, .shift]),
               gridSpace(at: event.locationInWindow) != nil {
                onEmptyGridClick?()
            }
            if event.modifierFlags.contains(.command), let scrollView = gridSpace(at: event.locationInWindow),
               let document = scrollView.documentView {
                band = Band(scrollView: scrollView, start: document.convert(event.locationInWindow, from: nil),
                            pointer: event.locationInWindow)
                onBandBegan?()
            }
        case .leftMouseDragged:
            if let band {
                band.pointer = event.locationInWindow
                let start = band.startInWindow
                if band.view != nil || hypot(band.pointer.x - start.x, band.pointer.y - start.y) > 4 {
                    updateBand()
                    updateBandScrolling()
                }
                return
            }
            if let down = mouseDown, hypot(event.locationInWindow.x - down.locationInWindow.x,
                                           event.locationInWindow.y - down.locationInWindow.y) > 4 {
                mouseDown = nil
                if let card = contentView?.cardAnchor(at: down.locationInWindow), onCardDrag?(card, down) == true { return }
            }
        case .leftMouseUp:
            mouseDown = nil
            if band?.view != nil { bandMouseUp = event.timestamp }
            band?.end()
            band = nil
        default:
            break
        }
        super.sendEvent(event)
    }

    /// Whether the event is the mouse-up that finished a selection rectangle.
    func endedBand(_ event: NSEvent) -> Bool { event.type == .leftMouseUp && event.timestamp == bandMouseUp }

    /// The grid's scroll view, if the point is inside it but not on its scroll bars.
    private func gridSpace(at windowPoint: NSPoint) -> NSScrollView? {
        guard let content = contentView, let scrollView = content.firstScrollView(),
              scrollView.visibleRect.contains(scrollView.convert(windowPoint, from: nil)),
              !(content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint) is NSScroller)
        else { return nil }
        return scrollView
    }

    private func updateBand() {
        guard let band, let content = contentView else { return }
        let grid = band.gridRect
        let start = band.startInWindow
        // The pointer end stays inside the grid, so cards hidden past its top or bottom edge are not marked
        // until the grid scrolls them into view.
        let end = NSPoint(x: min(max(band.pointer.x, grid.minX), grid.maxX),
                          y: min(max(band.pointer.y, grid.minY), grid.maxY))
        let rect = NSRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        // Added above the hosting view rather than inside it, where SwiftUI's content draws over it.
        guard let frameView = content.superview else { return }
        let view = band.view ?? {
            let view = BandView()
            frameView.addSubview(view, positioned: .above, relativeTo: content)
            band.view = view
            return view
        }()
        view.frame = frameView.convert(rect.intersection(grid), from: nil)
        onBandChanged?(content.cardAnchorIDs(intersecting: rect))
    }

    /// Scrolls the grid while the pointer is near or past its top or bottom edge, faster nearer and past it.
    private func updateBandScrolling() {
        guard let band else { return }
        let grid = band.gridRect
        let zone = Band.edgeZone
        // Window y grows upward.
        let top = min(max((band.pointer.y - (grid.maxY - zone)) / zone, 0), 1)
        let bottom = min(max((grid.minY + zone - band.pointer.y) / zone, 0), 1)
        band.setSpeed(Band.maxScrollSpeed * (bottom * bottom - top * top)) { [weak self] in self?.updateBand() }
    }

    func show() {
        setContentSize(contentView?.fittingSize ?? .zero)
        reposition()
        orderFrontRegardless()
    }

    /// Called when MoveHandle finishes dragging the tray.
    func endMove() {
        position.topLeft = NSPoint(x: frame.minX, y: frame.maxY)
        reposition()
    }

    func resetPosition() {
        position.topLeft = nil
        reposition()
    }

    /// Puts the panel where it was dragged, or centers it under the status item; kept on screen either way.
    func reposition() {
        // A dragged position on a screen that is no longer attached falls back to the status item.
        if let topLeft = position.topLeft,
           let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(topLeft) }) {
            let visible = screen.visibleFrame
            let origin = NSPoint(x: min(max(topLeft.x, visible.minX), visible.maxX - frame.width),
                                 y: max(min(topLeft.y, visible.maxY) - frame.height, visible.minY))
            if frame.origin != origin { setFrameOrigin(origin) }
            invalidateShadow()
            return
        }
        guard let button = anchor, let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = NSPoint(x: buttonFrame.midX - frame.width / 2, y: buttonFrame.minY - frame.height - 6)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - frame.width - 8)
        if frame.origin != origin { setFrameOrigin(origin) }
        invalidateShadow()
    }
}

/// Selection rectangle dragged with ⌘ held.
private final class Band {
    static let edgeZone: CGFloat = 40
    static let maxScrollSpeed: CGFloat = 900

    let scrollView: NSScrollView
    /// In the grid's document coordinates, so the start moves with the cards as the grid scrolls.
    let start: NSPoint
    /// In window coordinates.
    var pointer: NSPoint
    var view: NSView?
    private var speed: CGFloat = 0
    private var timer: Timer?
    private var last = Date()

    init(scrollView: NSScrollView, start: NSPoint, pointer: NSPoint) {
        self.scrollView = scrollView
        self.start = start
        self.pointer = pointer
    }

    var startInWindow: NSPoint { scrollView.documentView?.convert(start, to: nil) ?? pointer }

    /// The grid's visible area in window coordinates.
    var gridRect: NSRect {
        let clip = scrollView.contentView
        return clip.convert(clip.bounds, to: nil)
    }

    /// Points per second; positive scrolls toward older items, negative toward newer, 0 stops.
    func setSpeed(_ speed: CGFloat, onScroll: @escaping () -> Void) {
        self.speed = speed
        if speed == 0 {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        last = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            if scrollView.scrollVertically(by: self.speed * now.timeIntervalSince(last)) { onScroll() }
            last = now
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func end() {
        timer?.invalidate()
        timer = nil
        view?.removeFromSuperview()
    }
}

/// Selection rectangle drawn over the grid.
private final class BandView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Hosting view that accepts drags from other apps, so their content can be added to the tray.
private final class DropHostingView<Content: View>: NSHostingView<Content> {
    var onDrop: ((NSPasteboard) -> Bool)?
    var onTargeted: ((Bool) -> Void)?

    private static var acceptedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .URL, .string, .rtf, .rtfd, .html, .tiff, .png, .pdf,
         NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")]
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Cards dragged out of the tray itself have a source in this app; dropping them back is a no-op.
        guard sender.draggingSource == nil else { return [] }
        onTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource == nil ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onTargeted?(false) }

    override func draggingEnded(_ sender: NSDraggingInfo) { onTargeted?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargeted?(false)
        guard sender.draggingSource == nil else { return false }
        return onDrop?(sender.draggingPasteboard) ?? false
    }
}

/// The system glass material (macOS 26+), falling back to the popover material on older systems.
private struct GlassBackground: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.style = .regular
            view.cornerRadius = cornerRadius
            return view
        }
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        // Panel is rarely key; keep the material from going flat when inactive.
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
