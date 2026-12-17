import AppKit
import SwiftUI

/// Sizes shared by the tray, the temporary tray, the capture feedback and the settings, so they look alike.
enum Design {
    static let panelRadius: CGFloat = 18
    static let cardRadius: CGFloat = 12
    static let previewRadius: CGFloat = 8
    /// Edge of a thin outline on glass, light or dark.
    static let hairline = Color.primary.opacity(0.12)
    /// Gradient of the temporary tray's identity: its header icon, button and Save.
    static let trayGradient = LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - Pointer

/// Reports the pointer location over the view, from its top left, or nil once the pointer leaves.
/// Used instead of .onContinuousHover and .onHover, which never fire in the non-activating tray panel.
struct PointerTracker: NSViewRepresentable {
    let moved: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.moved = moved
        return view
    }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.moved = moved
    }

    final class TrackerView: NSView {
        var moved: ((CGPoint?) -> Void)?

        override var isFlipped: Bool { true }

        // AppKit does not always call updateTrackingAreas for a view whose frame never changes, as in the header.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTrackingAreas()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }
        override func mouseMoved(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { moved?(nil) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Whether the pointer is over a view.
final class HoverState: ObservableObject {
    @Published var isHovering = false
}

/// Builds `content` knowing whether the pointer is over it.
struct Hoverable<Content: View>: View {
    @StateObject private var state = HoverState()
    private let content: (Bool) -> Content

    init(@ViewBuilder content: @escaping (Bool) -> Content) {
        self.content = content
    }

    var body: some View {
        content(state.isHovering)
            .background(PointerTracker { [state] point in
                let inside = point != nil
                if state.isHovering != inside { state.isHovering = inside }
            })
    }
}

// MARK: - Tooltip

/// Where a tooltip bubble opens, and which edge of the control it lines up with. Controls near the top of a panel open
/// below, and the bubble must not reach past the panel's side.
enum TooltipPlacement {
    case aboveLeading, aboveTrailing, belowLeading, belowTrailing

    var alignment: Alignment {
        switch self {
        case .aboveLeading: return .topLeading
        case .aboveTrailing: return .topTrailing
        case .belowLeading: return .bottomLeading
        case .belowTrailing: return .bottomTrailing
        }
    }

    var isAbove: Bool { self == .aboveLeading || self == .aboveTrailing }
}

/// Tooltip bubble next to the view after the pointer rests on it.
/// Used instead of .help, which does not show in the non-activating tray panel.
private final class TooltipState: ObservableObject {
    var hovered = false
    @Published var shown = false
}

private struct TrayTooltip: ViewModifier {
    let text: String
    let placement: TooltipPlacement
    @StateObject private var state = TooltipState()

    private var bubbleWidth: CGFloat {
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        return min(220, width.rounded(.up) + 2)
    }

    private var bubble: some View {
        Text(text)
            .font(.system(size: 11))
            .multilineTextAlignment(.leading)
            .frame(width: bubbleWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    func body(content: Content) -> some View {
        content
            .background(PointerTracker { point in
                let inside = point != nil
                guard inside != state.hovered else { return }
                state.hovered = inside
                if inside {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [state] in
                        if state.hovered { withAnimation(.easeOut(duration: 0.12)) { state.shown = true } }
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { state.shown = false }
                }
            })
            .overlay(alignment: placement.alignment) {
                if state.shown {
                    if placement.isAbove {
                        bubble.alignmentGuide(.top) { $0[.bottom] + 4 }
                    } else {
                        bubble.alignmentGuide(.bottom) { $0[.top] - 4 }
                    }
                }
            }
            .zIndex(state.shown ? 1 : 0)
    }
}

extension View {
    func trayTooltip(_ text: String, _ placement: TooltipPlacement = .aboveTrailing) -> some View {
        modifier(TrayTooltip(text: text, placement: placement))
    }
}

// MARK: - Controls

/// Dims while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Round button with a symbol, brighter under the pointer; `isOn` fills it with the accent color.
struct IconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 24
    var tint: Color = .secondary
    var isOn = false
    var tooltip: TooltipPlacement = .belowTrailing
    let action: () -> Void

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(isOn ? Color.white : (hovering ? Color.primary : tint))
                    .frame(width: size, height: size)
                    .background(Circle().fill(isOn ? Color.accentColor : Color.primary.opacity(hovering ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
        }
        .trayTooltip(help, tooltip)
        .accessibilityLabel(help)
    }
}

/// Small capsule button; filled with the accent color when `selected`.
struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.14 : 0.08)))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
        }
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// A keyboard key as a small cap, for the hints.
struct KeyCap: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Design.hairline, lineWidth: 0.5))
    }
}

/// Keys and what they do: "↩ Paste".
struct KeyHint: View {
    let keys: [String]
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { KeyCap($0) }
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .fixedSize()
    }
}

/// White symbol on a rounded square of `color`, as in System Settings.
struct SymbolBadge: View {
    let symbol: String
    let color: Color
    var side: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(0.8), color], startPoint: .top, endPoint: .bottom)))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
    }
}

/// White type symbol on a disc of the type's color.
struct KindBadge: View {
    let kind: ClipItem.Kind
    var side: CGFloat = 18

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: side * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(Circle().fill(LinearGradient(colors: [kind.color.opacity(0.85), kind.color],
                                                     startPoint: .top, endPoint: .bottom)))
            .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
    }
}
