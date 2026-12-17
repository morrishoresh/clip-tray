import AppKit
import SwiftUI

/// Pointer over the header's buttons or drag strip, and whether the tray is being dragged.
private final class HeaderState: ObservableObject {
    @Published var closeHovered = false
    @Published var resetHovered = false
    @Published var handleHovered = false
    @Published var dragging = false
}

/// Close button, the strip that moves the tray with a grabber in the middle, and, once moved, a button that puts it
/// back under the menu-bar icon.
struct TrayHeader: View {
    @ObservedObject var position: PanelPosition
    let onClose: () -> Void
    let onResetPosition: () -> Void
    @StateObject private var state = HeaderState()

    var body: some View {
        HStack(spacing: 0) {
            // On the left, like a window's close button; turns red under the pointer.
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .heavy))
                    .foregroundStyle(state.closeHovered ? Color.white : Color.secondary)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(state.closeHovered ? Color.red : Color.primary.opacity(0.12)))
                    .overlay(Circle().strokeBorder(Color.black.opacity(state.closeHovered ? 0.15 : 0), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background(PointerTracker { state.closeHovered = $0 != nil })
            .accessibilityLabel("Close")
            .padding(.horizontal, 12)
            MoveHandle { state.dragging = $0 }
                .background(PointerTracker { state.handleHovered = $0 != nil })
            Button(action: onResetPosition) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(state.resetHovered ? Color.primary : Color.secondary)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.primary.opacity(state.resetHovered ? 0.2 : 0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background(PointerTracker { state.resetHovered = $0 != nil })
            .accessibilityLabel("Reset Position")
            .padding(.horizontal, 12)
            .opacity(position.topLeft == nil ? 0 : 1)
            .disabled(position.topLeft == nil)
        }
        .overlay(grabber.allowsHitTesting(false))
        .frame(height: 20)
        // Clear of the tray's rounded top edge.
        .padding(.top, 8)
        .padding(.bottom, 2)
        .animation(.easeOut(duration: 0.15), value: state.closeHovered)
        .animation(.easeOut(duration: 0.15), value: state.resetHovered)
        .animation(.easeOut(duration: 0.15), value: position.topLeft == nil)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: state.handleHovered)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: state.dragging)
    }

    /// Widens under the pointer and takes the accent color while the tray is dragged.
    private var grabber: some View {
        let active = state.handleHovered || state.dragging
        return Capsule()
            .fill(state.dragging
                  ? AnyShapeStyle(Color.accentColor)
                  : AnyShapeStyle(LinearGradient(colors: [Color.secondary.opacity(active ? 0.75 : 0.45), Color.secondary.opacity(active ? 0.55 : 0.3)],
                                                 startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            .frame(width: active ? 52 : 38, height: 5)
    }
}

/// Strip along the top of the tray that moves it when dragged. Tracks the drag itself rather than with performDrag,
/// so it knows when the drag ends.
private struct MoveHandle: NSViewRepresentable {
    /// Called with true when a drag starts and false when it ends.
    let onDragging: (Bool) -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.toolTip = "Drag to move the tray"
        view.onDragging = onDragging
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onDragging = onDragging
    }

    final class HandleView: NSView {
        var onDragging: ((Bool) -> Void)?

        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? TrayPanel else { return }
            onDragging?(true)
            defer { onDragging?(false) }
            let start = NSEvent.mouseLocation, origin = panel.frame.origin
            var moved = false
            while let next = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
                let now = NSEvent.mouseLocation
                panel.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
                moved = true
            }
            if moved { panel.endMove() }
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
}

// MARK: - Scrolling

/// Scrolls the grid's underlying NSScrollView continuously while the pointer rests near the top or bottom.
/// Ported from folio's Filmstrip.
final class TrayScroller: ObservableObject {
    weak var scrollView: NSScrollView?
    var onScroll: (() -> Void)?
    /// Pointer y in the grid's visible area, from its top, while over it.
    var pointerY: CGFloat?
    private var speed: CGFloat = 0
    private var timer: Timer?
    private var last = Date()

    /// Item ID of the card under the mouse pointer.
    func cardUnderPointer() -> UUID? {
        guard let window = scrollView?.window else { return nil }
        let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return window.contentView?.cardAnchor(at: point)?.itemID
    }

    /// Points per second; positive scrolls toward older items, negative toward newer, 0 stops.
    func setSpeed(_ speed: CGFloat) {
        self.speed = speed
        if speed == 0 {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        last = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func step() {
        let now = Date()
        let dt = now.timeIntervalSince(last)
        last = now
        if scrollView?.scrollVertically(by: speed * dt) == true { onScroll?() }
    }
}

extension NSScrollView {
    /// Positive scrolls toward the bottom, negative toward the top. Returns false if already at that end.
    func scrollVertically(by points: CGFloat) -> Bool {
        guard let document = documentView else { return false }
        let clip = contentView
        let maxY = max(0, document.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        // In an unflipped document view, y grows upward, so scrolling down lowers the origin.
        let y = min(max(0, origin.y + points * (document.isFlipped ? 1 : -1)), maxY)
        guard y != origin.y else { return false }
        origin.y = y
        clip.scroll(to: origin)
        reflectScrolledClipView(clip)
        return true
    }
}

/// Hands over the AppKit scroll view that backs the SwiftUI ScrollView this is placed in.
struct EnclosingScrollViewFinder: NSViewRepresentable {
    let found: (NSScrollView) -> Void

    func makeNSView(context: Context) -> FinderView {
        let view = FinderView()
        view.found = found
        return view
    }

    func updateNSView(_ view: FinderView, context: Context) {
        view.found = found
        view.report()
    }

    final class FinderView: NSView {
        var found: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        func report() {
            if let scrollView = enclosingScrollView { found?(scrollView) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
