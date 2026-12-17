import AppKit
import SwiftUI

/// Items of the temporary tray: kept only while it is open, unless saved, and never shown in the main tray.
final class TempTrayStore: ObservableObject {
    @Published private(set) var items: [ClipItem] = []
    /// The saved tray this one was saved as or opened from; Save updates it.
    @Published private(set) var savedID: UUID?
    /// Changed since it was last saved or opened.
    @Published private(set) var hasChanges = false

    /// Adds `item` at the front; content already in the tray moves to the front instead.
    func add(_ item: ClipItem) {
        items.removeAll { $0.fingerprint == item.fingerprint }
        items.insert(item, at: 0)
        hasChanges = true
    }

    func remove(_ item: ClipItem) {
        items.removeAll { $0.id == item.id }
        hasChanges = true
    }

    func removeAll() {
        items = []
        hasChanges = true
    }

    /// Replaces the contents with a saved tray's.
    func load(_ tray: SavedTray) {
        items = tray.items
        savedID = tray.id
        hasChanges = false
    }

    func markSaved(as id: UUID) {
        savedID = id
        hasChanges = false
    }

    /// The saved tray it came from was deleted; saving makes a new one.
    func forgetSaved() {
        savedID = nil
        hasChanges = !items.isEmpty
    }

    /// Empty and not linked to a saved tray, as when first opened.
    func reset() {
        items = []
        savedID = nil
        hasChanges = false
    }
}

/// Floating panel for the temporary tray. Its header moves it; dragging anywhere else drags all its items.
/// ⌘V adds the clipboard's content. Drops from other apps, and cards dragged from the main tray, are added.
final class TempTrayPanel: NSPanel {
    static let size = NSSize(width: 360, height: 280)
    static let headerHeight: CGFloat = 48

    /// Called once the pointer moves a few points after a mouse-down below the header.
    var onDragAll: ((NSView, NSEvent) -> Void)?
    /// Called on ⌘V.
    var onPaste: (() -> Void)?
    /// Called with a drop. Returns true if anything was added.
    var onDrop: ((NSDraggingInfo) -> Bool)? {
        get { dropView.onDrop }
        set { dropView.onDrop = newValue }
    }
    /// Whether a drag with this source may be dropped in.
    var acceptsSource: ((Any?) -> Bool)? {
        get { dropView.acceptsSource }
        set { dropView.acceptsSource = newValue }
    }
    var onDropTargeted: ((Bool) -> Void)? {
        get { dropView.onTargeted }
        set { dropView.onTargeted = newValue }
    }

    private var mouseDown: NSEvent?
    private var dropView: TempDropHostingView<AnyView> { contentView as! TempDropHostingView<AnyView> }

    init<Content: View>(rootView: Content) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = rootView
            .frame(width: Self.size.width, height: Self.size.height)
            .background(GlassBackground(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        contentView = TempDropHostingView(rootView: AnyView(content))
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            // Becomes key so ⌘V reaches it, without activating the app.
            makeKey()
            if event.locationInWindow.y > frame.height - Self.headerHeight, !isOnControl(event) {
                mouseDown = nil
                performDrag(with: event)
                return
            }
            mouseDown = isOnControl(event) ? nil : event
        case .leftMouseDragged:
            if let down = mouseDown, hypot(event.locationInWindow.x - down.locationInWindow.x,
                                           event.locationInWindow.y - down.locationInWindow.y) > 4 {
                mouseDown = nil
                if let view = contentView { onDragAll?(view, down) }
                return
            }
        case .leftMouseUp:
            mouseDown = nil
        case .keyDown:
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
                onPaste?()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    /// Whether the event is on a button, which handles the click itself.
    private func isOnControl(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        var view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        while let current = view, current !== content {
            if current is NSControl { return true }
            view = current.superview
        }
        // SwiftUI buttons are not NSControls; their area is found from the layout instead.
        return TempTrayView.buttonFrames.contains { $0.contains(content.convert(event.locationInWindow, from: nil)) }
    }

    /// Top right corner next to `anchor`'s top left, or below the status item when there is no anchor; on screen.
    func place(nextTo anchor: NSRect?, below button: NSStatusBarButton?) {
        var origin: NSPoint
        if let anchor {
            origin = NSPoint(x: anchor.minX - frame.width - 10, y: anchor.maxY - frame.height)
        } else if let button, let window = button.window {
            let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
            origin = NSPoint(x: buttonFrame.midX - frame.width / 2, y: buttonFrame.minY - frame.height - 6)
        } else {
            origin = .zero
        }
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - frame.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - frame.height)
        }
        setFrameOrigin(origin)
    }
}

/// Hosting view that accepts drops: content from other apps, and cards from the main tray.
private final class TempDropHostingView<Content: View>: NSHostingView<Content> {
    var onDrop: ((NSDraggingInfo) -> Bool)?
    var acceptsSource: ((Any?) -> Bool)?
    var onTargeted: ((Bool) -> Void)?

    private static var acceptedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .URL, .string, .rtf, .rtfd, .html, .tiff, .png, .pdf,
         NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic"),
         NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
         NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")]
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsSource?(sender.draggingSource) == true ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = operation(sender)
        onTargeted?(!operation.isEmpty)
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) { onTargeted?(false) }

    override func draggingEnded(_ sender: NSDraggingInfo) { onTargeted?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargeted?(false)
        guard !operation(sender).isEmpty else { return false }
        return onDrop?(sender) ?? false
    }
}

/// Whether a drop is over the temporary tray, for its highlight.
final class TempTrayState: ObservableObject {
    @Published var dropTargeted = false
}

struct TempTrayView: View {
    @ObservedObject var store: TempTrayStore
    @ObservedObject var state: TempTrayState
    let onSave: () -> Void
    /// Deletes the saved tray this one was opened from or saved as, and closes it.
    let onDeleteSaved: () -> Void
    let onClose: () -> Void

    /// Frames of the header's buttons in the hosting view, so a mouse-down there is not taken as a move or drag.
    static var buttonFrames: [CGRect] = []

    private static let columns = 4
    private static let tile: CGFloat = 74
    private static let spacing: CGFloat = 10

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if store.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.spacing), count: Self.columns),
                              spacing: Self.spacing) {
                        ForEach(store.items) { item in
                            TrayTile(item: item, side: Self.tile) { store.remove(item) }
                        }
                    }
                    .padding(12)
                }
                dragStrip
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: Design.panelRadius, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: state.dropTargeted ? 3 : 0)
        )
        .coordinateSpace(name: "temp")
        .onPreferenceChange(ButtonFramesKey.self) { Self.buttonFrames = $0 }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "tray.and.arrow.down.fill")
                .foregroundStyle(.white)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.trayGradient))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
            VStack(alignment: .leading, spacing: 1) {
                Text("Temporary Tray")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                HStack(spacing: 4) {
                    // Lit while it takes your copies.
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                    Text(store.items.isEmpty ? "Collecting copies" : "\(store.items.count) \(store.items.count == 1 ? "item" : "items") · collecting")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Spacer(minLength: 4)
            if !store.items.isEmpty {
                Button { store.removeAll() } label: {
                    Text("Clear")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .reportFrame()
            }
            if store.hasChanges, !store.items.isEmpty {
                Button(action: onSave) {
                    Label(store.savedID == nil ? "Save" : "Update", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Design.trayGradient))
                }
                .buttonStyle(.plain)
                .reportFrame()
            } else if store.savedID != nil {
                Label("Saved", systemImage: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if store.savedID != nil {
                roundButton("trash", label: "Delete Saved Tray", action: onDeleteSaved)
            }
            roundButton("xmark", label: "Close", action: onClose)
        }
        .padding(.horizontal, 12)
        .frame(height: TempTrayPanel.headerHeight)
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Hoverable { hovering in
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(hovering ? Color.primary : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(hovering ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel(label)
        .reportFrame()
    }

    // MARK: - Body

    /// Says that the items can be dragged out together, which the whole tray does.
    private var dragStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 11, weight: .medium))
            Text("Drag anywhere to take all \(store.items.count) with you")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(Color.primary.opacity(0.05))
    }

    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop files here, or press ⌘V")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Copies you make while this tray is open land here, not in the main tray. Closing it empties it; Save keeps it in the Saved tab.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .padding(12)
        )
    }
}

/// A tile of the temporary tray; the pointer over it shows a button that removes it.
private struct TrayTile: View {
    let item: ClipItem
    let side: CGFloat
    let onRemove: () -> Void

    var body: some View {
        Hoverable { hovering in
            TempTile(item: item, side: side)
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button(action: onRemove) {
                            Image(systemName: "xmark")
                                .font(.system(size: 7.5, weight: .heavy))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Circle().fill(Color.black.opacity(0.65)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 0.5))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove")
                        .reportFrame()
                        .offset(x: 5, y: -5)
                    }
                }
        }
        .contextMenu { Button("Remove", action: onRemove) }
    }
}

/// One item: its thumbnail, or the start of its text, with a type-colored edge.
struct TempTile: View {
    @ObservedObject var item: ClipItem
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            shape.fill(Color(nsColor: .textBackgroundColor))
            if let thumbnail = item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(4)
            } else if let text = item.text {
                Text(String(text.prefix(120)))
                    .font(.system(size: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(4)
            } else {
                Image(systemName: item.kind.symbol).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Design.hairline, lineWidth: 0.5))
        .overlay(alignment: .bottomLeading) {
            // The type, as a small mark in its color, instead of a thick colored edge.
            Circle().fill(item.kind.color).frame(width: 6, height: 6).padding(4)
        }
        .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
        .help(item.title)
    }
}

private struct ButtonFramesKey: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private extension View {
    /// Reports the view's frame in the hosting view's flipped coordinates, which TempTrayPanel turns into window ones.
    func reportFrame() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: ButtonFramesKey.self, value: [proxy.frame(in: .named("temp"))])
        })
    }
}
