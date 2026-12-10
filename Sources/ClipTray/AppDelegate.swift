import AppKit
import ServiceManagement
import SwiftUI

/// Menu bar item that shows a tray of recent clipboard items and pastes the chosen one
/// into the frontmost app. The tray panel is non-activating, so that app stays frontmost.
final class AppDelegate: NSObject, NSApplicationDelegate, NSDraggingSource {
    private var statusItem: NSStatusItem!
    private var panel: TrayPanel?
    private var keyMonitor: Any?
    private let store = ClipboardStore()
    private let selection = TraySelection()
    private let areaCapture = AreaCapture()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipTray")
            button.action = #selector(toggleTray(_:))
            button.target = self
        }
        enableLaunchAtLoginOnFirstRun()
        // The area-capture shortcut needs Accessibility to see keys in other apps; ask up front.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        areaCapture.start()
    }

    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }

    // MARK: - Tray

    /// The tray closes on Escape, pasting an item, or clicking the status item again,
    /// but not when another app is activated, so items can be dragged out to that app.
    @objc private func toggleTray(_ sender: NSStatusBarButton) {
        if panel != nil {
            closeTray()
            return
        }
        selection.reset()
        let panel = TrayPanel(
            rootView: TrayView(store: store, selection: selection, onPaste: { [weak self] in self?.paste($0) }),
            anchor: sender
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

    private func closeTray() {
        panel?.orderOut(nil)
        panel = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Arrow keys move the selection, Return pastes, Escape closes.
    private func handleKey(_ event: NSEvent) -> Bool {
        let last = max(store.items.count - 1, 0)
        let columns = TrayView.columns
        switch event.keyCode {
        case 123: selection.moveByKeyboard(to: max(selection.index - 1, 0))
        case 124: selection.moveByKeyboard(to: min(selection.index + 1, last))
        case 126: if selection.index >= columns { selection.moveByKeyboard(to: selection.index - columns) }
        case 125: if selection.index + columns <= last { selection.moveByKeyboard(to: selection.index + columns) }
        case 36, 76:
            if store.items.indices.contains(selection.index) { paste(store.items[selection.index]) }
        case 53: closeTray()
        default: return false
        }
        return true
    }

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
        let session = card.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = draggingItems.count > 1 ? .pile : .none
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    // MARK: - Paste

    /// Pastes the marked group if `item` is marked, otherwise only `item`.
    private func paste(_ item: ClipItem) {
        store.copy(selection.group(for: item, in: store.items))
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
