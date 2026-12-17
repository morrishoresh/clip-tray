import AppKit
import SwiftUI

/// What a capture copies: an image of the area, or the text read from it.
enum CaptureMode {
    case image, text

    var symbol: String { self == .image ? "camera.viewfinder" : "text.viewfinder" }
    /// The accent of the overlay and HUD, so the two modes are told apart at a glance.
    var color: NSColor { self == .image ? .systemBlue : .systemTeal }
    var name: String { self == .image ? "Image" : "Text" }
    /// What releasing the mouse does.
    var action: String { self == .image ? "capture" : "copy its text" }
}

// MARK: - Overlay

/// What the overlay shows and the mouse events it passes on: implemented by AreaCapture.
protocol CaptureOverlayState: AnyObject {
    var mode: CaptureMode { get }
    /// The area being marked, in global screen coordinates.
    var selection: NSRect? { get }
    /// The window or screen a click would take, while no area is being marked.
    var hovered: CaptureTarget? { get }
    /// The pointer, in global screen coordinates.
    var pointer: NSPoint? { get }
    func pointerMoved()
    func dragBegan()
    func dragMoved()
    func dragEnded()
}

/// Fills one screen while a capture is armed. Transparent apart from what marks the capture: the rest of the screen
/// dims around the window, screen or area the next click or release would take, which gets an outline in the mode's
/// color. Drawn with layers, so updating it while the pointer moves does not repaint the screen.
final class SelectionView: NSView {
    weak var capture: CaptureOverlayState?

    private let dim = CAShapeLayer()
    private let tint = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let inner = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
        outline.fillColor = nil
        outline.lineJoin = .round
        inner.fillColor = nil
        inner.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        inner.lineWidth = 1
        [dim, tint, outline, inner].forEach {
            $0.actions = ["path": NSNull(), "hidden": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
            $0.isHidden = true
            layer?.addSublayer($0)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { capture?.dragBegan() }
    override func mouseDragged(with event: NSEvent) { capture?.dragMoved() }
    override func mouseUp(with event: NSEvent) { capture?.dragEnded() }
    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        capture?.pointerMoved()
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func layout() {
        super.layout()
        [dim, tint, outline, inner].forEach { $0.frame = bounds }
        update()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    /// Redraws from the capture's state: the target under the pointer, or the area being marked.
    func update() {
        guard let capture, let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let accent = capture.mode.color
        var hole: CGPath?
        var isTarget = false
        if let area = capture.selection {
            let rect = window.convertFromScreen(area)
            hole = CGPath(rect: rect, transform: nil)
            outline.path = CGPath(rect: rect.insetBy(dx: -1, dy: -1), transform: nil)
            inner.path = CGPath(rect: rect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
        } else if let target = capture.hovered {
            let rect = window.convertFromScreen(target.frame)
            // Windows have rounded corners; a screen has none.
            var radius: CGFloat = 0
            if case .window = target { radius = 10 }
            hole = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            outline.path = CGPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), cornerWidth: max(radius - 1.5, 0), cornerHeight: max(radius - 1.5, 0), transform: nil)
            isTarget = true
        }
        guard let hole else {
            [dim, tint, outline, inner].forEach { $0.isHidden = true }
            return
        }

        // Only the screen the pointer is on dims, unless the marked area reaches into this one.
        let pointerHere = capture.pointer.map { window.frame.contains($0) } ?? false
        let areaHere = capture.selection.map { $0.intersects(window.frame) } ?? false
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addPath(hole)
        dim.path = path
        dim.isHidden = !(pointerHere || areaHere)

        outline.strokeColor = accent.cgColor
        outline.lineWidth = isTarget ? 3 : 2
        outline.isHidden = false
        tint.path = hole
        tint.fillColor = accent.withAlphaComponent(0.14).cgColor
        tint.isHidden = !isTarget
        inner.isHidden = isTarget
    }
}

// MARK: - HUD

/// What the HUD says, and in which mode.
final class CaptureHUDModel: ObservableObject {
    @Published var mode = CaptureMode.image
    @Published var title = ""
    @Published var subtitle: String?
}

/// The pill that follows the pointer while a capture is armed, and the hint bar at the foot of the screen.
/// Both let mouse events through, so the overlay under them still gets the click.
final class CaptureHUD {
    private let model = CaptureHUDModel()
    private var pill: NSPanel?
    private var pillHost: NSHostingView<CapturePillView>?
    private var hint: NSPanel?

    private static let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

    var isShowingPill: Bool { pill?.isVisible == true }

    func begin(mode: CaptureMode) {
        model.mode = mode
        end()
        let host = NSHostingView(rootView: CapturePillView(model: model))
        pillHost = host
        pill = Self.panel(for: host)
        let hintHost = NSHostingView(rootView: CaptureHintView(model: model))
        hint = Self.panel(for: hintHost)
    }

    /// Shows the pill next to `pointer` with `title` and an optional line under it.
    func update(title: String, subtitle: String?, near pointer: NSPoint) {
        guard let pill, let host = pillHost else { return }
        model.title = title
        model.subtitle = subtitle
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        pill.setContentSize(size)
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        let bounds = screen?.frame ?? .zero
        // Below and to the right of the pointer, flipped to stay on the screen.
        var origin = NSPoint(x: pointer.x + 20, y: pointer.y - 22 - size.height)
        if origin.x + size.width > bounds.maxX - 6 { origin.x = pointer.x - 20 - size.width }
        if origin.y < bounds.minY + 6 { origin.y = pointer.y + 22 }
        pill.setFrameOrigin(origin)
        if !pill.isVisible { pill.orderFrontRegardless() }
    }

    /// Shows the hint bar at the bottom of the screen with `point`.
    func showHint(at point: NSPoint) {
        guard let hint, let host = hint.contentView as? NSHostingView<CaptureHintView> else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        hint.setContentSize(size)
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        hint.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 40))
        hint.alphaValue = 0
        hint.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            hint.animator().alphaValue = 1
        }
    }

    func hideHint() {
        hint?.orderOut(nil)
    }

    func end() {
        pill?.orderOut(nil)
        hint?.orderOut(nil)
        pill = nil
        pillHost = nil
        hint = nil
    }

    private static func panel(for host: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host
        return panel
    }
}

/// Dark, so it reads on any screen content: the mode's symbol, the target's name or the size, and what a click does.
struct CapturePillView: View {
    @ObservedObject var model: CaptureHUDModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.mode.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color(nsColor: model.mode.color)))
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                if let subtitle = model.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
    }
}

/// How to use the capture, for someone who holds the keys and does not know what comes next.
struct CaptureHintView: View {
    @ObservedObject var model: CaptureHUDModel

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: model.mode.symbol).font(.system(size: 11, weight: .semibold))
                Text(model.mode.name).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(Color(nsColor: model.mode.color)))
            step("Drag", "to mark an area")
            step("Click", "a window or the screen")
            step("Esc", "to cancel")
        }
        .foregroundStyle(.white)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
    }

    private func step(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 17)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.2)))
            Text(label).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
        }
    }
}

// MARK: - Toast

/// What the text capture reports: it is reading, what it copied, or that it found nothing.
final class CaptureToastModel: ObservableObject {
    enum State {
        case reading
        case copied(String)
        case noText
    }

    @Published var state = State.reading
}

/// Small message near the pointer after a text capture: it lets mouse events through and goes by itself.
final class CaptureToast {
    private let model = CaptureToastModel()
    private var panel: NSPanel?
    private var hideTimer: Timer?

    func show(_ state: CaptureToastModel.State, near pointer: NSPoint) {
        hideTimer?.invalidate()
        model.state = state
        let host = NSHostingView(rootView: CaptureToastView(model: model))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let panel = self.panel ?? {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            self.panel = panel
            return panel
        }()
        panel.contentView = host
        panel.setContentSize(size)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 16, dy: 16)
            let x = min(max(pointer.x - size.width / 2, visible.minX), visible.maxX - size.width)
            let y = min(max(pointer.y + 26, visible.minY), visible.maxY - size.height)
            panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
        switch state {
        case .reading: break
        case .copied: schedule(after: 3.2)
        case .noText: schedule(after: 2.2)
        }
    }

    func dismiss() {
        hideTimer?.invalidate()
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    private func schedule(after seconds: TimeInterval) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in self?.dismiss() }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }
}

struct CaptureToastView: View {
    @ObservedObject var model: CaptureToastModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                switch model.state {
                case .reading:
                    Text("Reading text…")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(minHeight: 28)
                case .copied(let text):
                    Text("Copied text").font(.system(size: 12, weight: .semibold))
                    // The ideal width makes the text wrap at 240 even when the parent proposes no width.
                    Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .frame(idealWidth: 240, maxWidth: 240, alignment: .leading)
                    Text("\(text.count) \(text.count == 1 ? "character" : "characters")")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                case .noText:
                    Text("No text found").font(.system(size: 12, weight: .semibold))
                    Text("Mark an area with more of the words in it.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
        .padding(10)
    }

    @ViewBuilder private var icon: some View {
        switch model.state {
        case .reading:
            CaptureSpinner().frame(width: 16, height: 16).frame(width: 28, height: 28)
        case .copied:
            SymbolBadge(symbol: "checkmark", color: .teal, side: 28)
        case .noText:
            SymbolBadge(symbol: "text.magnifyingglass", color: .orange, side: 28)
        }
    }
}

/// A turning arc. `ProgressView` draws in the window's appearance and would be dark on the dark toast.
struct CaptureSpinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0.08, to: 0.78)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
    }
}
