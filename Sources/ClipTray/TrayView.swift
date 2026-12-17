import AppKit
import ServiceManagement
import SwiftUI

private final class FooterState: ObservableObject {
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// Custom history size being typed.
    @Published var capacityText = ""
    /// Why the typed size was refused.
    @Published var capacityProblem: String?
}

private enum TrayField {
    case search, capacity
}

/// Grid of recent clipboard items, newest first, scrolling vertically: a header to move the tray, the search field and
/// tabs, the cards, and a footer that shows hints, the actions for the marked cards, or the last removal to undo.
struct TrayView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var selection: TraySelection
    /// Observed so the app order re-sorts when the learned usage is reset.
    @ObservedObject var usage: UsageStats
    let position: PanelPosition
    let onPaste: (ClipItem) -> Void
    /// Puts the tray back under the status item after it was dragged elsewhere.
    let onResetPosition: () -> Void
    let onClose: () -> Void
    let onQuit: () -> Void
    let onToggleTempTray: () -> Void
    @ObservedObject var savedTrays: SavedTrayStore
    let onOpenSavedTray: (SavedTray) -> Void

    @StateObject private var footer = FooterState()
    @StateObject private var scroller = TrayScroller()
    @FocusState private var focus: TrayField?

    static let columns = 4
    static let sectionHeaderHeight: CGFloat = 24
    private static let spacing: CGFloat = 10
    private static let padding: CGFloat = 12
    private static let visibleRows = 3
    /// Header, search field, tabs and footer, kept on screen along with the grid.
    private static let chromeHeight: CGFloat = 170
    /// Pointer within this distance of the top or bottom of the grid scrolls it, faster nearer the edge.
    private static let edgeZone: CGFloat = 50
    private static let maxScrollSpeed: CGFloat = 900

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(selection.tileSize.cardWidth), spacing: Self.spacing), count: Self.columns)
    }

    var body: some View {
        let items = selection.visible(store.items)
        VStack(spacing: 0) {
            TrayHeader(position: position, onClose: onClose, onResetPosition: onResetPosition)
            if store.items.isEmpty && savedTrays.trays.isEmpty {
                // As tall as the tray with one card: the controls are laid out but hidden.
                VStack(spacing: 0) {
                    controls.hidden().disabled(true)
                    Color.clear.frame(height: gridHeight(count: 1))
                }
                .overlay(emptyTray)
            } else {
                controls
                    // The panel becomes key only after it is shown.
                    .onAppear { DispatchQueue.main.async { focus = .search } }
                Divider().opacity(0.5)
                gridArea(items)
            }
            footerBar(items)
        }
        .frame(width: width)
        // Also when Escape closes the custom history size field, via AppDelegate.
        .onChange(of: selection.isEditingCapacity) { editing in if !editing { focus = .search } }
        .overlay(
            RoundedRectangle(cornerRadius: Design.panelRadius, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: selection.dropTargeted ? 3 : 0)
        )
    }

    // MARK: - Controls

    /// Search field, the temporary tray and settings buttons, and the tabs.
    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                searchField
                TempTrayButton(isOpen: selection.isTempTrayOpen, action: onToggleTempTray)
                settingsButton
            }
            FilterBar(selection: selection)
        }
        .padding(.horizontal, Self.padding)
        .padding(.bottom, 8)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search clipboard", text: $selection.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focus, equals: .search)
            if !selection.query.isEmpty {
                Button { selection.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(focus == .search ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.5))
    }

    private var settingsButton: some View {
        IconButton(symbol: "gearshape.fill", help: "Settings", size: 30, isOn: selection.isShowingSettings) {
            selection.isShowingSettings.toggle()
        }
        .popover(isPresented: $selection.isShowingSettings, arrowEdge: .bottom) {
            SettingsView(
                store: store, selection: selection, usage: usage,
                launchAtLogin: $footer.launchAtLogin,
                setCapacity: setCapacity,
                onCustomCapacity: {
                    selection.isShowingSettings = false
                    footer.capacityText = "\(store.capacity)"
                    footer.capacityProblem = nil
                    selection.isEditingCapacity = true
                    DispatchQueue.main.async { focus = .capacity }
                },
                onQuit: onQuit
            )
        }
        .onChange(of: footer.launchAtLogin, perform: setLaunchAtLogin)
    }

    // MARK: - Cards

    @ViewBuilder private func gridArea(_ items: [ClipItem]) -> some View {
        if selection.filter == .savedTrays {
            savedTraysGrid
        } else if store.items.isEmpty {
            emptyGridMessage("Copy or drop something and it will appear here", symbol: "doc.on.clipboard")
        } else if items.isEmpty {
            // As tall as one row of cards, so the tray keeps the size it has with one card.
            emptyGridMessage(selection.filter == .favorites && selection.query.isEmpty ? "No favorites yet" : "No matches",
                             symbol: selection.filter == .favorites && selection.query.isEmpty ? "star" : "magnifyingglass")
        } else {
            cardGrid(items)
        }
    }

    private func cardGrid(_ items: [ClipItem]) -> some View {
        let sections = selection.sections(of: items)
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVGrid(columns: gridColumns, spacing: Self.spacing) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.cards) { card in
                                    cardView(card.item, index: card.index)
                                }
                            } header: {
                                if section.title != nil {
                                    SectionHeaderView(section: section,
                                                      allMarked: section.cards.allSatisfy { selection.marked.contains($0.id) }) {
                                        selection.toggleMarks(section.cards.map(\.id))
                                    }
                                }
                            }
                        }
                    }
                    .padding(Self.padding)
                    .background(EnclosingScrollViewFinder { scroller.scrollView = $0 })
                }
                // Hover is tracked for the whole grid, not per card: when the grid scrolls under a resting
                // pointer, per-card hover would not update.
                .background(PointerTracker { point in
                    scroller.pointerY = point?.y
                    pointerMoved(height: geo.size.height)
                })
                .onAppear { scroller.onScroll = { pointerMoved(height: geo.size.height, scrolling: true) } }
                .onDisappear { scroller.setSpeed(0) }
                .onChange(of: selection.keyboardMoves) { _ in
                    let items = selection.visible(store.items)
                    guard items.indices.contains(selection.index) else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(items[selection.index].id) }
                }
                .onChange(of: selection.query) { _ in scrollToTop() }
                .onChange(of: selection.grouping) { _ in scrollToTop() }
                .onChange(of: selection.sort) { _ in scrollToTop() }
                .onChange(of: selection.filter) { _ in scrollToTop() }
            }
        }
        .frame(height: gridHeight(sections: sections))
    }

    private func cardView(_ item: ClipItem, index: Int) -> some View {
        let group = selection.group(for: item, in: store.items)
        let count = group.count > 1 ? " \(group.count) Items" : ""
        return ClipCard(
            item: item,
            size: selection.tileSize,
            showsSource: selection.grouping == .none,
            focused: index == selection.index,
            selecting: !selection.marked.isEmpty,
            markNumber: selection.marked.firstIndex(of: item.id).map { $0 + 1 },
            onToggleMark: { toggleMark(item) },
            onDelete: { selection.delete(selection.group(for: item, in: store.items), from: store) },
            onCopy: { copy(item) },
            onFavorite: { toggleFavorite(item) }
        )
            .id(item.id)
            .background(CardAnchor(itemID: item.id))
            .onTapGesture { tapped(item) }
            .contextMenu {
                Button("Paste\(count)") { onPaste(item) }
                Button("Copy\(count) to Clipboard") { copy(item) }
                Button(item.isFavorite ? "Remove\(count) from Favorites" : "Add\(count) to Favorites") { toggleFavorite(item) }
                Button(selection.marked.contains(item.id) ? "Deselect" : "Select") { toggleMark(item) }
                Divider()
                Button("Delete\(count)") { selection.delete(group, from: store) }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
    }

    @ViewBuilder private var savedTraysGrid: some View {
        if savedTrays.trays.isEmpty {
            emptyGridMessage("No saved trays yet. Save one from the temporary tray.", symbol: "tray.2")
        } else {
            ScrollView(.vertical) {
                LazyVGrid(columns: gridColumns, spacing: Self.spacing) {
                    ForEach(savedTrays.trays) { tray in
                        SavedTrayCard(tray: tray, size: selection.tileSize,
                                      onOpen: { onOpenSavedTray(tray) },
                                      onDelete: { withAnimation { savedTrays.delete(tray) } })
                    }
                }
                .padding(Self.padding)
            }
            .frame(height: gridHeight(count: savedTrays.trays.count))
        }
    }

    private func emptyGridMessage(_ text: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: gridHeight(count: 1))
    }

    /// Nothing copied and nothing saved: what the tray does, and the capture shortcuts.
    private var emptyTray: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                ForEach([ClipItem.Kind.text, .image, .files, .url], id: \.self) { KindBadge(kind: $0, side: 32) }
            }
            VStack(spacing: 4) {
                Text("Nothing copied yet").font(.system(size: 15, weight: .semibold))
                Text("Copy something, or drop it here, and it will appear in this tray.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                KeyHint(keys: ["⌘⌘"], label: "capture an image")
                KeyHint(keys: ["⌥⌥"], label: "capture text")
            }
        }
        .multilineTextAlignment(.center)
    }

    // MARK: - Footer

    private func footerBar(_ items: [ClipItem]) -> some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                if selection.isEditingCapacity {
                    capacityEditor
                } else if let toast = selection.toast {
                    toastBar(toast)
                } else if !selection.marked.isEmpty {
                    selectionBar(shown: items)
                } else {
                    idleBar(items)
                }
            }
            .font(.caption)
            .padding(.horizontal, Self.padding)
            .frame(height: 40)
        }
    }

    private func countText(shown: Int) -> String {
        if selection.filter == .savedTrays { return "\(savedTrays.trays.count) saved" }
        let total = store.items.count
        let noun = total == 1 ? "item" : "items"
        return shown == total ? "\(total) \(noun)" : "\(shown) of \(total)"
    }

    /// Nothing marked: how many cards are shown, the keys, and Clear.
    @ViewBuilder private func idleBar(_ items: [ClipItem]) -> some View {
        if !store.items.isEmpty || !savedTrays.trays.isEmpty {
            Text(countText(shown: items.count))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        if !store.items.isEmpty, selection.filter != .savedTrays {
            HStack(spacing: 12) {
                KeyHint(keys: ["↩"], label: "Paste")
                KeyHint(keys: ["⌘", "⌫"], label: "Delete")
                KeyHint(keys: ["⌘", "click"], label: "Select")
            }
            .padding(.leading, 6)
            .opacity(0.9)
        }
        Spacer(minLength: 8)
        // Clears only the cards the search and tab show, and never favorites.
        let clearable = items.filter { !$0.isFavorite }
        if !store.items.isEmpty, selection.filter != .favorites, selection.filter != .savedTrays {
            BarButton(title: "Clear", symbol: "trash") {
                selection.delete(clearable, from: store, verb: "Cleared")
                selection.index = 0
            }
            .disabled(clearable.isEmpty)
            .opacity(clearable.isEmpty ? 0.4 : 1)
            .trayTooltip("Removes the shown cards except favorites", .aboveTrailing)
        }
    }

    /// Some cards are marked: how many, and what to do with them.
    private func selectionBar(shown: [ClipItem]) -> some View {
        let group = selection.markedItems(in: store.items)
        let allFavorites = group.allSatisfy(\.isFavorite)
        return HStack(spacing: 8) {
            Text("\(selection.marked.count) selected")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(Color.accentColor))
                .trayTooltip("Drag any selected card to an app to drop them all, in the numbered order", .aboveLeading)
            if shown.contains(where: { !selection.marked.contains($0.id) }) {
                BarButton(title: "Select All") { selection.markAll(shown.map(\.id)) }
            }
            Spacer(minLength: 8)
            BarButton(title: "Copy", symbol: "doc.on.doc") { selection.copy(group, to: store) }
            BarButton(title: allFavorites ? "Unfavorite" : "Favorite", symbol: allFavorites ? "star.slash" : "star") {
                store.setFavorite(group, !allFavorites)
                selection.index = min(selection.index, max(selection.visible(store.items).count - 1, 0))
            }
            BarButton(title: "Delete \(group.count)", symbol: "trash", style: .destructive) {
                selection.delete(group, from: store)
            }
            IconButton(symbol: "xmark", help: "Deselect (Esc)", size: 22, tooltip: .aboveTrailing) { selection.clearMarks() }
        }
    }

    /// The last message, e.g. a removal with its Undo.
    private func toastBar(_ toast: TrayToast) -> some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(toast.message)
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            if let title = toast.actionTitle, let action = toast.action {
                BarButton(title: title, symbol: "arrow.uturn.backward", action: action)
            }
            IconButton(symbol: "xmark", help: "Dismiss", size: 22, tooltip: .aboveTrailing) { selection.dismissToast() }
        }
        .transition(.opacity)
    }

    /// The custom history size, opened from the settings.
    @ViewBuilder private var capacityEditor: some View {
        Text("Keep the last")
        TextField("", text: $footer.capacityText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 64)
            .focused($focus, equals: .capacity)
            .onSubmit(applyCapacity)
        Text("items")
        if let problem = footer.capacityProblem {
            Text(problem).foregroundColor(.red)
        }
        Spacer(minLength: 8)
        BarButton(title: "Set", action: applyCapacity)
        BarButton(title: "Cancel", action: endCapacityEditing)
    }

    // MARK: - Actions

    private func setCapacity(_ capacity: Int) {
        store.capacity = capacity
        forgetRemovedMarks()
    }

    private func applyCapacity() {
        let range = ClipboardStore.capacityRange
        guard let capacity = Int(footer.capacityText.trimmingCharacters(in: .whitespaces)), range.contains(capacity) else {
            footer.capacityProblem = "Enter \(range.lowerBound)–\(range.upperBound)"
            return
        }
        setCapacity(capacity)
        endCapacityEditing()
    }

    private func endCapacityEditing() {
        selection.isEditingCapacity = false
    }

    /// Scrolls to the top after the grid has laid out its new cards.
    private func scrollToTop() {
        DispatchQueue.main.async { _ = scroller.scrollView?.scrollVertically(by: -.greatestFiniteMagnitude) }
    }

    /// Selects the card under the pointer and sets the edge-scrolling speed.
    /// Between cards the selection stays where it was.
    private func pointerMoved(height: CGFloat, scrolling: Bool = false) {
        let items = selection.visible(store.items)
        guard let y = scroller.pointerY, !items.isEmpty else {
            scroller.setSpeed(0)
            return
        }
        if let id = scroller.cardUnderPointer(), let index = items.firstIndex(where: { $0.id == id }), selection.index != index {
            selection.index = index
        }
        guard !scrolling else { return }
        let zone = Self.edgeZone
        let top = max(0, (zone - y) / zone), bottom = max(0, (y - (height - zone)) / zone)
        scroller.setSpeed(Self.maxScrollSpeed * (bottom * bottom - top * top))
    }

    /// ⌘-click toggles a card's mark, ⇧-click marks a range, a plain click clears the marks. A double-click pastes, via TrayPanel.
    private func tapped(_ item: ClipItem) {
        if let event = NSApp.currentEvent, (event.window as? TrayPanel)?.endedBand(event) == true { return }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            selection.toggleMark(item.id)
        } else if flags.contains(.shift) {
            selection.markRange(to: item.id, in: selection.visible(store.items).map(\.id))
        } else if selection.marked.contains(item.id) {
            selection.clearMarksUnlessDoubleClicked()
        } else {
            selection.clearMarks()
        }
    }

    /// The card's selection circle: toggles its mark, or with ⇧ marks the range up to it.
    private func toggleMark(_ item: ClipItem) {
        selection.cancelPendingClear()
        if NSEvent.modifierFlags.contains(.shift) {
            selection.markRange(to: item.id, in: selection.visible(store.items).map(\.id))
        } else {
            selection.toggleMark(item.id)
        }
    }

    /// Puts the card, or the marked group it belongs to, on the clipboard without pasting; the tray stays open.
    private func copy(_ item: ClipItem) {
        selection.copy(selection.group(for: item, in: store.items), to: store)
    }

    /// The card leaves the tab when it becomes a favorite while favorites show only in Favorites, or stops being one there.
    private func toggleFavorite(_ item: ClipItem) {
        store.setFavorite(selection.group(for: item, in: store.items), !item.isFavorite)
        selection.index = min(selection.index, max(selection.visible(store.items).count - 1, 0))
    }

    /// Drops marks on items no longer in the store.
    private func forgetRemovedMarks() {
        let ids = Set(store.items.map(\.id))
        selection.marked.removeAll { !ids.contains($0) }
        selection.index = min(selection.index, max(selection.visible(store.items).count - 1, 0))
    }

    private var width: CGFloat {
        let columns = CGFloat(Self.columns)
        return columns * selection.tileSize.cardWidth + (columns - 1) * Self.spacing + 2 * Self.padding
    }

    /// Grows with the shown cards up to `visibleRows` rows, then scrolls. Shorter if the tray would not fit on the screen.
    private func gridHeight(count: Int) -> CGFloat {
        let rows = min((count + Self.columns - 1) / Self.columns, Self.visibleRows)
        return min(contentHeight(rows: rows, headers: 0), screenLimit)
    }

    /// Like `gridHeight(count:)` for sections: each header takes the room of a row, and the cap has room for one.
    private func gridHeight(sections: [TraySection]) -> CGFloat {
        let rows = sections.reduce(0) { $0 + ($1.cards.count + Self.columns - 1) / Self.columns }
        let headers = sections.filter { $0.title != nil }.count
        let cap = contentHeight(rows: Self.visibleRows, headers: headers > 0 ? 1 : 0)
        return min(contentHeight(rows: rows, headers: headers), cap, screenLimit)
    }

    private func contentHeight(rows: Int, headers: Int) -> CGFloat {
        let rows = CGFloat(rows), headers = CGFloat(headers)
        return rows * selection.tileSize.cardHeight + headers * Self.sectionHeaderHeight
            + max(rows + headers - 1, 0) * Self.spacing + 2 * Self.padding
    }

    /// The most the grid may take so the whole tray fits on the screen.
    private var screenLimit: CGFloat {
        NSScreen.main.map { $0.visibleFrame.height - Self.chromeHeight } ?? .greatestFiniteMagnitude
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            NSAlert(error: error).runModal()
        }
        let actual = service.status == .enabled
        if footer.launchAtLogin != actual { footer.launchAtLogin = actual }
    }
}
