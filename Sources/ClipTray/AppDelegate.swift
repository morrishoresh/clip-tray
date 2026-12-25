import AppKit
import ServiceManagement
import SwiftUI

/// Menu bar item that shows a tray of recent clipboard items and pastes the chosen one
/// into the frontmost app. The tray panel is non-activating, so that app stays frontmost.
final class AppDelegate: NSObject, NSApplicationDelegate, NSDraggingSource {
    private var statusItem: NSStatusItem!
    private var panel: TrayPanel?
    private let position = PanelPosition()
    private var keyMonitor: Any?
    private let tempStore = TempTrayStore()
    private let tempState = TempTrayState()
    private let savedTrays = SavedTrayStore()
    private var tempPanel: TempTrayPanel?
    /// The current drag started in the temporary tray, so dropping it is not counted as a paste from the main tray.
    private var isDraggingFromTempTray = false
    /// Cards of the current drag from the main tray were dropped in the temporary tray, which is not a paste.
    private var droppedInTempTray = false
    private let usage = UsageStats()
    private let store: ClipboardStore
    private let selection: TraySelection
    /// ⌘⌘ copies the image of an area, window or screen.
    private let areaCapture = AreaCapture(modifier: .command, mode: .image)
    /// ⌥⌥ copies the text in an area, window or screen.
    private let textCapture = AreaCapture(modifier: .option, mode: .text)
    private let captureThumbnail = CaptureThumbnail()
    private let captureToast = CaptureToast()
    private let plainTextPaste = PlainTextPaste()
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
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            // A right-click opens the menu; a left-click opens the tray.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.button?.toolTip = "ClipTray"
        // A saved tray deleted from the Saved tab while open in the temporary tray: saving there makes a new one.
        savedTrays.onDelete = { [weak self] id in
            if self?.tempStore.savedID == id { self?.tempStore.forgetSaved() }
        }
        MailAttachments.removeUnused()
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
        textCapture.onCapture = { [weak self] png in self?.copyText(in: png) }
        textCapture.start()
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

    /// Puts the text read from a ⌥⌥ capture on the clipboard and shows it near the pointer; beeps and says so when the
    /// area has no text.
    private func copyText(in png: Data) {
        let pointer = NSEvent.mouseLocation
        captureToast.show(.reading, near: pointer)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = ContentText.recognizeText(in: png)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if text.isEmpty {
                    NSSound.beep()
                    captureToast.show(.noText, near: pointer)
                } else {
                    store.addScreenCaptureText(text)
                    captureToast.show(.copied(text), near: pointer)
                }
            }
        }
    }

    // MARK: - Tray

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else {
            toggleTray(sender)
        }
    }

    /// The menu of a right-click on the status item.
    private func showStatusMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: panel == nil ? "Open ClipTray" : "Close ClipTray", action: #selector(toggleFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClipTray", action: #selector(quitFromMenu), keyEquivalent: "q").target = self
        // Attached only while it is shown, so left-clicks still reach the action.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleFromMenu() {
        if let button = statusItem.button { toggleTray(button) }
    }

    @objc private func quitFromMenu() {
        quitFromTray()
    }

    /// The menu-bar icon, with a dot while the temporary tray is open and taking copies.
    private func updateStatusIcon() {
        statusItem.button?.image = MenuBarIcon.make(collecting: tempPanel != nil)
    }

    /// Opened by clicking the status item.
    /// The tray closes on Escape, pasting an item or clicking the status item again,
    /// but not when another app is activated, so items can be dragged out to that app.
    private func toggleTray(_ sender: NSStatusBarButton) {
        if panel != nil {
            closeTray()
            return
        }
        selection.reset()
        let panel = TrayPanel(
            rootView: TrayView(store: store, selection: selection, usage: usage, position: position,
                             onPaste: { [weak self] in self?.paste($0) },
                             onResetPosition: { [weak self] in self?.panel?.resetPosition() },
                             onClose: { [weak self] in self?.closeTray() },
                             onQuit: { [weak self] in self?.quitFromTray() },
                             onToggleTempTray: { [weak self] in self?.toggleTempTray() },
                             savedTrays: savedTrays,
                             onOpenSavedTray: { [weak self] in self?.openSavedTray($0) }),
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
        panel?.orderOut(nil)
        panel = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Arrow keys move the selection, Return pastes, Escape deselects, then clears the search, then closes.
    /// ⌘A selects all shown cards, ⌘⌫ deletes the selected ones. Other keys go to the search field, as do ←/→ with a modifier.
    private func handleKey(_ event: NSEvent) -> Bool {
        // Keys for the temporary tray are its own.
        guard event.window === panel else { return false }
        // A popover (settings, view options) is open: Escape closes it, other keys go to it.
        if selection.isShowingPopover {
            if event.keyCode == 53 { selection.closePopovers() }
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
            selection.copy(selection.group(for: items[selection.index], in: store.items), to: store)
            return true
        }
        // ⌘Z takes back a removal while its Undo is showing.
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z", selection.undoLastRemoval() {
            return true
        }
        // ⌘A selects all shown cards while the search field is empty.
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a", selection.query.isEmpty, !items.isEmpty {
            selection.markAll(items.map(\.id))
            return true
        }
        // ⌘⌫ deletes the selected cards, or the highlighted card while the search field is empty.
        if modifiers == .command, event.keyCode == 51 || event.keyCode == 117 {
            if !selection.marked.isEmpty {
                selection.delete(selection.markedItems(in: store.items), from: store)
                return true
            }
            if selection.query.isEmpty, items.indices.contains(selection.index) {
                selection.delete([items[selection.index]], from: store)
                return true
            }
            return false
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
            if let index = selection.verticalNeighbor(of: selection.index, step: event.keyCode == 126 ? -1 : 1, in: items) {
                selection.moveByKeyboard(to: index)
            }
        case 36, 76:
            if items.indices.contains(selection.index) { paste(items[selection.index]) }
        case 53:
            if !selection.marked.isEmpty {
                selection.clearMarks()
            } else if selection.query.isEmpty {
                closeTray()
            } else {
                selection.query = ""
            }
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

    // MARK: - Temporary tray

    private func toggleTempTray() {
        if tempPanel != nil { closeTempTray() } else { openTempTray() }
    }

    private func openTempTray() {
        let panel = TempTrayPanel(rootView: TempTrayView(store: tempStore, state: tempState,
                                                         onSave: { [weak self] in self?.saveTempTray() },
                                                         onDeleteSaved: { [weak self] in self?.deleteOpenSavedTray() },
                                                         onClose: { [weak self] in self?.closeTempTray() }))
        panel.onDragAll = { [weak self] view, event in self?.dragTempItems(from: view, event: event) }
        panel.onPaste = { [weak self] in
            guard let self, let item = ClipItem(pasteboard: .general, source: nil) else { return }
            tempStore.add(item)
        }
        panel.acceptsSource = { [weak self] source in
            guard let self else { return false }
            // From other apps, and from the main tray or a capture thumbnail; not from itself.
            if source == nil { return true }
            return (source as AnyObject) === self ? !isDraggingFromTempTray : source is CaptureThumbnail
        }
        panel.onDrop = { [weak self] info in
            guard let self else { return false }
            if (info.draggingSource as AnyObject?) === self, !draggedItems.isEmpty {
                draggedItems.forEach(tempStore.add)
                droppedInTempTray = true
                return true
            }
            if let thumbnail = info.draggingSource as? CaptureThumbnail, let item = thumbnail.draggedItem {
                tempStore.add(item)
                return true
            }
            guard let item = ClipItem(pasteboard: info.draggingPasteboard, source: nil) else { return false }
            tempStore.add(item)
            return true
        }
        panel.onDropTargeted = { [weak self] in self?.tempState.dropTargeted = $0 }
        panel.place(nextTo: self.panel?.frame, below: statusItem.button)
        panel.orderFrontRegardless()
        tempPanel = panel
        selection.isTempTrayOpen = true
        store.copyTarget = { [weak self] in self?.tempStore.add($0) }
        updateStatusIcon()
    }

    private func deleteOpenSavedTray() {
        guard let id = tempStore.savedID else { return }
        savedTrays.delete(id: id)
        closeTempTray()
    }

    private func saveTempTray() {
        let id = savedTrays.save(tempStore.items, as: tempStore.savedID)
        tempStore.markSaved(as: id)
    }

    /// Opens the temporary tray with the saved tray's items, replacing what it holds. Save then updates that tray.
    private func openSavedTray(_ tray: SavedTray) {
        if tempPanel == nil { openTempTray() }
        tempStore.load(tray)
        tempPanel?.makeKeyAndOrderFront(nil)
    }

    /// Empties it; its items were never in the main tray.
    private func closeTempTray() {
        tempPanel?.orderOut(nil)
        tempPanel = nil
        tempStore.reset()
        selection.isTempTrayOpen = false
        store.copyTarget = nil
        updateStatusIcon()
    }

    private func dragTempItems(from view: NSView, event: NSEvent) {
        let items = tempStore.items
        guard !items.isEmpty else { return }
        let start = view.convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: start.x - 30, y: start.y - 30, width: 60, height: 60)
        var draggingItems: [NSDraggingItem] = []
        for item in items {
            let image = item.thumbnail ?? NSImage(systemSymbolName: item.kind.symbol, accessibilityDescription: nil) ?? NSImage()
            if let promise = PastedFilePromise(item: item) {
                let draggingItem = NSDraggingItem(pasteboardWriter: promise)
                draggingItem.setDraggingFrame(frame, contents: image)
                draggingItems.append(draggingItem)
                continue
            }
            for (i, pasteboardItem) in item.pasteboardItems(forDrag: true).enumerated() {
                let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
                draggingItem.setDraggingFrame(frame, contents: i == 0 ? image : nil)
                draggingItems.append(draggingItem)
            }
        }
        guard !draggingItems.isEmpty else { return }
        isDraggingFromTempTray = true
        let session = view.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = draggingItems.count > 1 ? .pile : .none
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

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
        // Inside the app, only the temporary tray takes drops; the main tray refuses its own cards.
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if isDraggingFromTempTray || droppedInTempTray {
            isDraggingFromTempTray = false
            droppedInTempTray = false
            draggedItems = []
            return
        }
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
