import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Menu bar item that shows a tray of recent clipboard items and pastes the chosen one
/// into the frontmost app. The tray panel is non-activating, so that app stays frontmost.
final class AppDelegate: NSObject, NSApplicationDelegate, NSDraggingSource {
    private var statusItem: NSStatusItem!
    private var panel: TrayPanel?
    private let position = PanelPosition()
    private var keyMonitor: Any?
    private let usage = UsageStats()
    private let store: ClipboardStore
    private let selection: TraySelection
    private let areaCapture = AreaCapture()
    private let captureThumbnail = CaptureThumbnail()
    private let plainTextPaste = PlainTextPaste()
    private var shortcut: TrayShortcut!
    private var shortcutObserver: AnyCancellable?
    /// Items of the current drag out of the tray, counted in UsageStats if dropped.
    private var draggedItems: [ClipItem] = []

    override init() {
        store = ClipboardStore(usage: usage)
        selection = TraySelection(usage: usage)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = MenuBarIcon.make()
            button.action = #selector(toggleTray(_:))
            button.target = self
        }
        shortcut = TrayShortcut { [weak self] in
            guard let self, let button = statusItem.button else { return }
            toggleTray(button)
        }
        shortcutObserver = shortcut.$combo.sink { [weak self] combo in
            self?.statusItem.button?.toolTip = "ClipTray (\(combo.display))"
        }
        enableLaunchAtLoginOnFirstRun()
        // The area-capture shortcut needs Accessibility to see keys in other apps; ask up front.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        areaCapture.onCapture = { [weak self] png in
            guard let self, let item = store.addScreenCapture(png), let image = NSImage(data: png) else { return }
            captureThumbnail.show(item, image: image)
        }
        captureThumbnail.onDropped = { [weak self] item in
            self?.usage.record([item])
            self?.store.recordPaste([item])
        }
        areaCapture.start()
        plainTextPaste.isArmed = { [weak self] in self?.areaCapture.isArmed ?? false }
        plainTextPaste.onPaste = { [weak self] in
            guard let self else { return }
            areaCapture.disarm()
            // Out of the event tap's callback, so the tap is not held up. Without text, pastes as ⌘V would.
            DispatchQueue.main.async {
                if !self.store.pastePlainText({ Self.postCommandV() }) { Self.postCommandV() }
            }
        }
        plainTextPaste.start()
    }

    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }

    // MARK: - Tray

    /// Opened by clicking the status item or pressing the tray shortcut anywhere.
    /// The tray closes on Escape, pasting an item, clicking the status item or pressing the shortcut again,
    /// but not when another app is activated, so items can be dragged out to that app.
    @objc private func toggleTray(_ sender: NSStatusBarButton) {
        if panel != nil {
            closeTray()
            return
        }
        selection.reset()
        let panel = TrayPanel(
            rootView: TrayView(store: store, selection: selection, usage: usage, shortcut: shortcut, position: position,
                             onPaste: { [weak self] in self?.paste($0) },
                             onResetPosition: { [weak self] in self?.panel?.resetPosition() },
                             onClose: { [weak self] in self?.closeTray() },
                             onQuit: { [weak self] in self?.quitFromTray() }),
            anchor: sender,
            position: position
        )
        panel.onCardDrag = { [weak self] card, event in self?.drag(from: card, event: event) ?? false }
        panel.onCardDoubleClick = { [weak self] id in
            guard let self, let item = store.items.first(where: { $0.id == id }) else { return }
            selection.cancelPendingClear()
            paste(item)
        }
        panel.onEmptyGridClick = { [weak self] in self?.selection.clearMarks() }
        panel.onBandBegan = { [weak self] in self?.selection.beginBand() }
        panel.onBandChanged = { [weak self] ids in
            guard let self else { return }
            selection.updateBand(store.items.map(\.id).filter(ids.contains))
        }
        panel.onDrop = { [weak self] pasteboard in self?.store.add(from: pasteboard) ?? false }
        panel.onDropTargeted = { [weak self] targeted in self?.selection.dropTargeted = targeted }
        panel.show()
        panel.makeKey()
        self.panel = panel
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
    }

    /// Quitting while the tray is open can leave the auto-hidden Dock unable to slide in, so the tray closes first.
    private func quitFromTray() {
        closeTray()
        // Gives the tray's closing time to reach the system before exiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
    }

    private func closeTray() {
        shortcut.cancelRecording()
        panel?.orderOut(nil)
        panel = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Arrow keys move the selection, Return pastes, Escape clears the search, then closes. Other keys go to the
    /// search field, as do ←/→ with a modifier.
    private func handleKey(_ event: NSEvent) -> Bool {
        if shortcut.record(event) { return true }
        // The settings popover is open: Escape closes it, other keys go to it.
        if selection.isShowingSettings {
            if event.keyCode == 53 { selection.isShowingSettings = false }
            return event.keyCode == 53
        }
        // Typing a custom history size: keys go to its field, which applies on Return; Escape closes it.
        if selection.isEditingCapacity, !event.modifierFlags.contains(.command) {
            if event.keyCode == 53 { selection.isEditingCapacity = false }
            return event.keyCode == 53
        }
        let items = selection.visible(store.items)
        let last = max(items.count - 1, 0)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, let digit = event.charactersIgnoringModifiers.flatMap(Int.init),
           selection.filters.indices.contains(digit - 1) {
            selection.filter = selection.filters[digit - 1]
            return true
        }
        // ⌘C copies the selected card, unless text is selected in the search field.
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
           ((event.window?.firstResponder as? NSTextView)?.selectedRange().length ?? 0) == 0,
           items.indices.contains(selection.index) {
            store.copy(selection.group(for: items[selection.index], in: store.items))
            selection.moveByKeyboard(to: 0)
            return true
        }
        if modifiers == .command, let action = Self.editActions[event.charactersIgnoringModifiers?.lowercased() ?? ""] {
            // The app has no Edit menu, so the search field gets no edit shortcuts otherwise.
            return NSApp.sendAction(action, to: nil, from: nil)
        }
        switch event.keyCode {
        case 123 where !modifiers.isEmpty, 124 where !modifiers.isEmpty: return false
        case 123: selection.moveByKeyboard(to: max(selection.index - 1, 0))
        case 124: selection.moveByKeyboard(to: min(selection.index + 1, last))
        case 126, 125:
            if let index = selection.verticalNeighbor(of: selection.index, step: event.keyCode == 126 ? -1 : 1, count: items.count) {
                selection.moveByKeyboard(to: index)
            }
        case 36, 76:
            if items.indices.contains(selection.index) { paste(items[selection.index]) }
        case 53:
            if selection.query.isEmpty { closeTray() } else { selection.query = "" }
        default: return false
        }
        return true
    }

    private static let editActions: [String: Selector] = [
        "a": #selector(NSText.selectAll(_:)),
        "c": #selector(NSText.copy(_:)),
        "v": #selector(NSText.paste(_:)),
        "x": #selector(NSText.cut(_:)),
        "z": Selector(("undo:")),
    ]

    // MARK: - Drag

    private func drag(from card: CardAnchorView, event: NSEvent) -> Bool {
        guard let dragged = store.items.first(where: { $0.id == card.itemID }) else { return false }
        let items = selection.group(for: dragged, in: store.items)
        let visibleCards = card.window?.contentView?.cardAnchors() ?? [:]
        let fallbackImage = card.snapshot()

        var draggingItems: [NSDraggingItem] = []
        for item in items {
            let image = visibleCards[item.id]?.snapshot() ?? fallbackImage
            if let promise = PastedFilePromise(item: item) {
                let draggingItem = NSDraggingItem(pasteboardWriter: promise)
                draggingItem.setDraggingFrame(card.bounds, contents: image)
                draggingItems.append(draggingItem)
                continue
            }
            for (i, pasteboardItem) in item.pasteboardItems(forDrag: true).enumerated() {
                let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
                draggingItem.setDraggingFrame(card.bounds, contents: i == 0 ? image : nil)
                draggingItems.append(draggingItem)
            }
        }
        guard !draggingItems.isEmpty else { return false }
        draggedItems = items
        let session = card.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = draggingItems.count > 1 ? .pile : .none
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty {
            usage.record(draggedItems)
            store.recordPaste(draggedItems)
        }
        draggedItems = []
    }

    // MARK: - Paste

    /// Pastes the marked group if `item` is marked, otherwise only `item`.
    private func paste(_ item: ClipItem) {
        let items = selection.group(for: item, in: store.items)
        store.copy(items)
        store.recordPaste(items)
        closeTray()

        // Posting ⌘V needs Accessibility. Without it the item is still on the clipboard.
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return }
        guard let target = NSWorkspace.shared.frontmostApplication,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        target.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { Self.postCommandV() }
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
