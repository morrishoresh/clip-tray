import AppKit
import ServiceManagement
import SwiftUI

// View state uses ObservableObjects: @State is a macro whose plugin ships only with Xcode,
// not the Command Line Tools that build.sh uses.

/// Selected card: follows the pointer, or the arrow keys via AppDelegate's key monitor.
final class TraySelection: ObservableObject {
    /// Orders the apps when grouping by app, and the type filter buttons.
    let usage: UsageStats

    init(usage: UsageStats) {
        self.usage = usage
    }

    @Published var index = 0
    /// Bumped on keyboard moves only, so those scroll the tray to the selection but pointer moves don't.
    @Published private(set) var keyboardMoves = 0

    func moveByKeyboard(to index: Int) {
        self.index = index
        keyboardMoves += 1
    }

    /// Cards marked with ⌘-click / ⇧-click / a selection rectangle (⌘-drag), in the order they were marked; dragging a marked card
    /// drags all of them in that order.
    @Published var marked: [UUID] = []
    /// Last ⌘-clicked card, where a ⇧-click range starts.
    private var rangeStart: UUID?

    func toggleMark(_ id: UUID) {
        if let i = marked.firstIndex(of: id) { marked.remove(at: i) } else { marked.append(id) }
        rangeStart = id
    }

    func markRange(to id: UUID, in ids: [UUID]) {
        guard let end = ids.firstIndex(of: id) else { return }
        let start = rangeStart.flatMap { ids.firstIndex(of: $0) } ?? end
        // Walks from the range start toward the clicked card, so the marking order follows the click direction.
        let range = start <= end ? Array(ids[start...end]) : Array(ids[end...start].reversed())
        marked.append(contentsOf: range.filter { !marked.contains($0) })
        rangeStart = rangeStart ?? id
    }

    /// Marks kept while a selection rectangle is dragged.
    private var bandBase: [UUID] = []

    func beginBand() {
        bandBase = marked
    }

    /// `ids` in grid order.
    func updateBand(_ ids: [UUID]) {
        marked = bandBase + ids.filter { !bandBase.contains($0) }
        if let last = ids.last { rangeStart = last }
    }

    /// A drag from another app is over the tray.
    @Published var dropTargeted = false

    /// Search field text. Only matching cards are shown; marks on hidden cards are kept.
    @Published var query = "" {
        didSet { if query != oldValue { index = 0 } }
    }

    /// Tab: all cards, favorites, or one type.
    @Published var filter = TrayFilter.all {
        didSet { if filter != oldValue { index = 0 } }
    }

    /// Types offered by the type filter, in its order: most used first, then in `defaultFilterKinds` order.
    /// ⌘2…⌘5 pick them, ⌘1 shows all, ⌘6 favorites. Sorted when the tray opens and when the learning is reset, not on every use,
    /// so the buttons don't move under the pointer.
    @Published private(set) var filterKinds = TraySelection.defaultFilterKinds

    private static let defaultFilterKinds: [ClipItem.Kind] = [.text, .files, .image, .url]

    func sortFilterKinds() {
        let counts = usage.kinds
        filterKinds = Self.defaultFilterKinds.enumerated().sorted { a, b in
            let (countA, countB) = (counts[a.element.name] ?? 0, counts[b.element.name] ?? 0)
            return countA != countB ? countA > countB : a.offset < b.offset
        }.map(\.element)
    }


    /// How cards are split into sections. Kept across launches.
    @Published var grouping = TrayGrouping(rawValue: UserDefaults.standard.string(forKey: "grouping") ?? "") ?? .none {
        didSet {
            guard grouping != oldValue else { return }
            UserDefaults.standard.set(grouping.rawValue, forKey: "grouping")
            index = 0
        }
    }

    /// Card size; the tray grows with it. Kept across launches.
    @Published var tileSize = TileSize(rawValue: UserDefaults.standard.string(forKey: "tileSize") ?? "") ?? .small {
        didSet {
            guard tileSize != oldValue else { return }
            UserDefaults.standard.set(tileSize.rawValue, forKey: "tileSize")
        }
    }

    /// Favorites also show in All and the type tabs; when off, only in Favorites. Kept across launches.
    @Published var showsFavoritesInOtherTabs = UserDefaults.standard.object(forKey: "showsFavoritesInOtherTabs") as? Bool ?? true {
        didSet {
            guard showsFavoritesInOtherTabs != oldValue else { return }
            UserDefaults.standard.set(showsFavoritesInOtherTabs, forKey: "showsFavoritesInOtherTabs")
            index = 0
        }
    }

    /// Tabs in order, for ⌘1…⌘6.
    var filters: [TrayFilter] { [.all] + filterKinds.map(TrayFilter.kind) + [.favorites, .savedTrays] }

    /// Card order: most recently copied first, or most pasted first. Kept across launches.
    @Published var sort = TraySort(rawValue: UserDefaults.standard.string(forKey: "sort") ?? "") ?? .recent {
        didSet {
            guard sort != oldValue else { return }
            UserDefaults.standard.set(sort.rawValue, forKey: "sort")
            index = 0
        }
    }

    /// Cards shown, in display order: items of `filter` matching `query`, in `sort` order, by app if `grouping`.
    /// `index` counts in this order.
    func visible(_ items: [ClipItem]) -> [ClipItem] {
        let words = query.split(whereSeparator: \.isWhitespace)
        var matching = items.filter { item in
            filter.includes(item) && (filter == .favorites || showsFavoritesInOtherTabs || !item.isFavorite)
                && words.allSatisfy { item.matches(String($0)) }
        }
        if sort == .mostPasted {
            // Equally pasted cards stay most recent first.
            matching = matching.enumerated().sorted { a, b in
                a.element.pasteCount != b.element.pasteCount ? a.element.pasteCount > b.element.pasteCount : a.offset < b.offset
            }.map(\.element)
        }
        guard grouping == .app else { return matching }
        // Cards of one app together, the most used app first; equally used apps by their newest card.
        // Within an app, cards stay in `sort` order.
        var keys: [String] = []
        var members: [String: [ClipItem]] = [:]
        for item in matching {
            if members[item.sourceKey] == nil { keys.append(item.sourceKey) }
            members[item.sourceKey, default: []].append(item)
        }
        let counts = usage.apps
        return keys.enumerated().sorted { a, b in
            let (countA, countB) = (counts[a.element] ?? 0, counts[b.element] ?? 0)
            return countA != countB ? countA > countB : a.offset < b.offset
        }.flatMap { members[$0.element]! }
    }

    /// Index of the card one row above (`step` -1) or below (`step` 1) the card at `index` among `count` cards,
    /// in the same column or the last card of a shorter last row. Nil at the top or bottom.
    func verticalNeighbor(of index: Int, step: Int, count: Int) -> Int? {
        let columns = TrayView.columns
        let row = index / columns + step
        guard row >= 0, row < (count + columns - 1) / columns else { return nil }
        return min(row * columns + index % columns, count - 1)
    }

    /// All marked items, in marking order, if `item` is marked; otherwise only `item`. Used for drag, paste and copy.
    func group(for item: ClipItem, in items: [ClipItem]) -> [ClipItem] {
        marked.contains(item.id)
            ? marked.compactMap { id in items.first { $0.id == id } }
            : [item]
    }

    func clearMarks() {
        cancelPendingClear()
        marked = []
        rangeStart = nil
    }

    /// Clear after a plain click on a marked card, held back for the double-click interval so a double-click
    /// on that card still pastes the whole group.
    private var pendingClear: DispatchWorkItem?

    func clearMarksUnlessDoubleClicked() {
        cancelPendingClear()
        let work = DispatchWorkItem { [weak self] in self?.clearMarks() }
        pendingClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    func cancelPendingClear() {
        pendingClear?.cancel()
        pendingClear = nil
    }

    /// The footer shows the custom history size field; AppDelegate's key monitor leaves keys to it.
    @Published var isEditingCapacity = false
    /// The settings popover is open; AppDelegate's key monitor leaves keys to it, except Escape, which closes it.
    @Published var isShowingSettings = false
    /// The temporary tray is open.
    @Published var isTempTrayOpen = false

    func reset() {
        cancelPendingClear()
        isEditingCapacity = false
        isShowingSettings = false
        dropTargeted = false
        query = ""
        filter = .all
        sortFilterKinds()
        index = 0
        marked = []
        rangeStart = nil
        bandBase = []
    }
}

extension ClipItem.Kind {
    /// Color coding each type in the cards and the type filter.
    var color: Color {
        switch self {
        case .text: return .blue
        case .url: return .green
        case .image: return .purple
        case .files: return .orange
        case .other: return .gray
        }
    }

    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .url: return "link"
        case .image: return "photo"
        case .files: return "doc"
        case .other: return "questionmark"
        }
    }
}

extension ClipItem.Kind {
    /// Singular name, shown in a card's header bar.
    var label: String {
        switch self {
        case .text: return "Text"
        case .url: return "Link"
        case .image: return "Image"
        case .files: return "File"
        case .other: return "Other"
        }
    }
}

/// White type symbol on a disc of the type's color.
private struct KindBadge: View {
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

enum TrayFilter: Hashable {
    case all, favorites, kind(ClipItem.Kind)
    /// Saved temporary trays rather than cards.
    case savedTrays

    var label: String {
        switch self {
        case .all: return "All"
        case .favorites: return "Favorites"
        case .kind(let kind): return kind.name
        case .savedTrays: return "Saved"
        }
    }

    func includes(_ item: ClipItem) -> Bool {
        switch self {
        case .all: return true
        case .favorites: return item.isFavorite
        case .kind(let kind): return item.kind == kind
        case .savedTrays: return false
        }
    }
}

/// Card order: `recent` is most recently copied first, `mostPasted` is the Frequent toggle.
enum TraySort: String {
    case recent, mostPasted
}

enum TrayGrouping: String {
    case none, app
}

enum TileSize: String, CaseIterable {
    case small, medium, large, extraLarge

    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    /// Relative to small. Extra large keeps the preview within the 240-point thumbnails ClipItem makes.
    private var scale: CGFloat {
        switch self {
        case .small: return 1
        case .medium: return 1.2
        case .large: return 1.4
        case .extraLarge: return 1.6
        }
    }

    var cardWidth: CGFloat { (150 * scale).rounded() }
    var cardHeight: CGFloat { (168 * scale).rounded() }
    /// Height of the card's header bar.
    var headerHeight: CGFloat { 34 }
    /// The card's height less its header bar, detail line, spacing and padding.
    var previewHeight: CGFloat { cardHeight - headerHeight - 38 }
    var textSize: CGFloat { (13 * scale).rounded() }
}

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


/// Grid of recent clipboard items, newest first, scrolling vertically.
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
    private static let spacing: CGFloat = 10
    private static let padding: CGFloat = 12
    private static let visibleRows = 3
    /// Search field, filters and footer, kept on screen along with the grid.
    private static let chromeHeight: CGFloat = 140
    /// Pointer within this distance of the top or bottom of the grid scrolls it, faster nearer the edge.
    private static let edgeZone: CGFloat = 50
    private static let maxScrollSpeed: CGFloat = 900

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
                .overlay(
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            ForEach([ClipItem.Kind.text, .image, .files, .url], id: \.self) { KindBadge(kind: $0, side: 30) }
                        }
                        .opacity(0.8)
                        Text("Copy or drop something and it will appear here")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                )
            } else {
                controls
                    // The panel becomes key only after it is shown.
                    .onAppear { DispatchQueue.main.async { focus = .search } }
            }
            if selection.filter == .savedTrays {
                savedTraysGrid
            } else if store.items.isEmpty {
                if !savedTrays.trays.isEmpty { emptyGridMessage("Copy or drop something and it will appear here") }
            } else if items.isEmpty {
                // As tall as one row of cards, so the tray keeps the size it has with one card.
                Text(selection.filter == .favorites && selection.query.isEmpty ? "No favorites" : "No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: gridHeight(count: 1))
            } else {
                GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(selection.tileSize.cardWidth), spacing: Self.spacing), count: Self.columns),
                            spacing: Self.spacing
                        ) {
                            // Grouped or not, the cards fill the same grid; grouping by app only orders them.
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                card(item, index: index)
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
                .frame(height: gridHeight(count: items.count))
            }


            Divider()

            HStack {
                settingsMenu
                Spacer()
                if selection.isEditingCapacity {
                    Text("Keep the last")
                    TextField("", text: $footer.capacityText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                        .focused($focus, equals: .capacity)
                        .onSubmit(applyCapacity)
                    Text("items")
                    if let problem = footer.capacityProblem {
                        Text(problem).foregroundColor(.red)
                    }
                    Button("Set", action: applyCapacity)
                    Button("Cancel", action: endCapacityEditing)
                } else if !store.items.isEmpty {
                    Text(selection.marked.isEmpty ? "⌘-click or ⌘-drag selects · double-click pastes" : "\(selection.marked.count) selected · drag to an app")
                        .foregroundStyle(.tertiary)
                    if !selection.marked.isEmpty {
                        Button("Clear Selection") { selection.clearMarks() }
                    }
                    // Clears only the cards the search and tab show, and never favorites.
                    let clearable = items.filter { !$0.isFavorite }
                    if selection.filter != .favorites, selection.filter != .savedTrays {
                        Button("Clear") { remove(clearable) }
                            .disabled(clearable.isEmpty)
                            .help("Removes the shown cards except favorites")
                    }
                }
                Button("Quit", action: onQuit)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: width)
        // Also when Escape closes the custom history size field, via AppDelegate.
        .onChange(of: selection.isEditingCapacity) { editing in if !editing { focus = .search } }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: selection.dropTargeted ? 3 : 0)
        )
    }

    /// Search field and filters above the cards.
    private var controls: some View {
        VStack(spacing: 8) {
            searchField
            HStack {
                kindPicker
                Spacer()
                tempTrayToggle
                hideFavoritesToggle
                frequentToggle
                groupToggle
            }
        }
        .padding(.horizontal, Self.padding)
    }

    private var settingsMenu: some View {
        Button { selection.isShowingSettings.toggle() } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13))
                .foregroundStyle(selection.isShowingSettings ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(selection.isShowingSettings ? 0.12 : 0.06)))
        }
        .buttonStyle(.plain)
        .help("Settings")
        .popover(isPresented: $selection.isShowingSettings, arrowEdge: .top) {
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
                }
            )
        }
        .onChange(of: footer.launchAtLogin, perform: setLaunchAtLogin)
    }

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

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search", text: $selection.query)
                .textFieldStyle(.plain)
                .focused($focus, equals: .search)
            if !selection.query.isEmpty {
                Button { selection.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
    }

    private func emptyGridMessage(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: gridHeight(count: 1))
    }

    @ViewBuilder private var savedTraysGrid: some View {
        if savedTrays.trays.isEmpty {
            emptyGridMessage("No saved trays · Save one from the temporary tray")
        } else {
            ScrollView(.vertical) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(selection.tileSize.cardWidth), spacing: Self.spacing), count: Self.columns),
                    spacing: Self.spacing
                ) {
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

    private var kindPicker: some View {
        Picker("Type", selection: $selection.filter) {
            ForEach(selection.filters, id: \.self) { filter in
                if filter == .favorites {
                    Label(filter.label, systemImage: "star.fill").tag(filter)
                } else if filter == .savedTrays {
                    Label(filter.label, systemImage: "tray.2.fill").tag(filter)
                } else {
                    Text(filter.label).tag(filter)
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .font(.caption)
        .fixedSize()
        .help("Show one type or the favorites (⌘1–⌘\(selection.filters.count)); most used types come first")
    }

    private var tempTrayToggle: some View {
        Toggle(isOn: Binding(get: { selection.isTempTrayOpen }, set: { _ in onToggleTempTray() })) {
            Image(systemName: "tray.and.arrow.down")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .font(.caption)
        .fixedSize()
        .trayTooltip("Temporary Tray: a separate tray for collecting items; copies go there while it is open")
    }

    private var hideFavoritesToggle: some View {
        Toggle(isOn: Binding(get: { !selection.showsFavoritesInOtherTabs },
                             set: { selection.showsFavoritesInOtherTabs = !$0 })) {
            Image(systemName: selection.showsFavoritesInOtherTabs ? "star" : "star.slash")
        }
            .toggleStyle(.button)
            .controlSize(.small)
            .font(.caption)
            .fixedSize()
            .trayTooltip("Hide Favorites: show favorites only in the Favorites tab, not in All and the type tabs")
    }

    private var frequentToggle: some View {
        Toggle(isOn: Binding(get: { selection.sort == .mostPasted },
                             set: { selection.sort = $0 ? .mostPasted : .recent })) {
            Image(systemName: "flame")
        }
            .toggleStyle(.button)
            .controlSize(.small)
            .font(.caption)
            .fixedSize()
            .trayTooltip("Frequent: most pasted first; pastes from the tray and drops into apps count. Off: most recently copied first")
    }

    private var groupToggle: some View {
        Toggle(isOn: Binding(get: { selection.grouping == .app },
                             set: { selection.grouping = $0 ? .app : .none })) {
            Image(systemName: "square.stack.3d.up")
        }
            .toggleStyle(.button)
            .controlSize(.small)
            .font(.caption)
            .fixedSize()
            .trayTooltip("Group by App: cards of one app together, most used app first")
    }

    private func card(_ item: ClipItem, index: Int) -> some View {
        ClipCard(
            item: item,
            size: selection.tileSize,
            selected: index == selection.index,
            markNumber: selection.marked.firstIndex(of: item.id).map { $0 + 1 },
            onDelete: { delete(item) },
            onCopy: { copy(item) },
            onFavorite: { toggleFavorite(item) }
        )
            .id(item.id)
            .background(CardAnchor(itemID: item.id))
            .onTapGesture { tapped(item) }
            .contextMenu {
                Button("Paste") { onPaste(item) }
                Button("Copy to Clipboard") { copy(item) }
                Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites") { toggleFavorite(item) }
                Divider()
                Button("Delete") { delete(item) }
            }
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

    /// Puts the card, or the marked group it belongs to, on the clipboard without pasting; the tray stays open.
    private func copy(_ item: ClipItem) {
        store.copy(selection.group(for: item, in: store.items))
        selection.index = 0
        scrollToTop()
    }

    /// The card leaves the tab when it becomes a favorite while favorites show only in Favorites, or stops being one there.
    private func toggleFavorite(_ item: ClipItem) {
        store.setFavorite(selection.group(for: item, in: store.items), !item.isFavorite)
        selection.index = min(selection.index, max(selection.visible(store.items).count - 1, 0))
    }

    private func delete(_ item: ClipItem) {
        selection.marked.removeAll { $0 == item.id }
        store.remove(item)
        selection.index = min(selection.index, max(selection.visible(store.items).count - 1, 0))
    }

    private func remove(_ items: [ClipItem]) {
        store.remove(items)
        forgetRemovedMarks()
        selection.index = 0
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

    /// Grows with the shown cards up to `visibleRows` rows, then scrolls. The same grouped or not.
    /// Shorter if the tray would not fit on the screen.
    private func gridHeight(count: Int) -> CGFloat {
        let rows = CGFloat(min((count + Self.columns - 1) / Self.columns, Self.visibleRows))
        let height = rows * selection.tileSize.cardHeight + (rows - 1) * Self.spacing + 2 * Self.padding
        guard let screen = NSScreen.main else { return height }
        return min(height, screen.visibleFrame.height - Self.chromeHeight)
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

/// A saved temporary tray: up to four of its items, its date, and Open and Delete. Double-click opens it.
private struct SavedTrayCard: View {
    let tray: SavedTray
    let size: TileSize
    let onOpen: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let tint = Color.orange
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Tray")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("\(tray.items.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5)
                    .background(Capsule().fill(.white.opacity(0.9)))
                Spacer(minLength: 0)
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(.black.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help("Delete Saved Tray")
            }
            .padding(.horizontal, 8)
            .frame(height: size.headerHeight)
            .background(
                ZStack {
                    LinearGradient(colors: [.orange, .pink.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    LinearGradient(colors: [.white.opacity(0.25), .clear], startPoint: .top, endPoint: .center)
                }
            )
            mosaic
                .frame(height: size.previewHeight)
                .padding(.horizontal, 8)
                .padding(.top, 8)
            HStack(spacing: 4) {
                Text(tray.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Open", action: onOpen)
                    .buttonStyle(.borderless)
                    .font(.system(size: 10, weight: .semibold))
                    .help("Open in the temporary tray")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: size.cardWidth, height: size.cardHeight, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.14), tint.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onOpen)
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Delete", action: onDelete)
        }
    }

    /// Up to four items in a 2×2 grid.
    private var mosaic: some View {
        GeometryReader { geo in
            let side = min((geo.size.width - 6) / 2, (geo.size.height - 6) / 2)
            let shown = Array(tray.items.prefix(4))
            VStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(0..<2, id: \.self) { column in
                            let index = row * 2 + column
                            if index < shown.count {
                                TempTile(item: shown[index], side: side)
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                    .frame(width: side, height: side)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ClipCard: View {
    @ObservedObject var item: ClipItem
    let size: TileSize
    let selected: Bool
    /// Position in the marking order, if marked.
    let markNumber: Int?
    let onDelete: () -> Void
    let onCopy: () -> Void
    let onFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 6) {
            preview
                .frame(width: size.cardWidth - 16, height: size.previewHeight)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            HStack(spacing: 4) {
                Text(item.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Copy to Clipboard (⌘C)")
                Button(action: onFavorite) {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(item.isFavorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(item.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                if let markNumber {
                    Text("\(markNumber)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Capsule().fill(Color.accentColor))
                }
            }
            }
            .padding(8)
        }
        .frame(width: size.cardWidth, height: size.cardHeight, alignment: .top)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        // The selected card rises off the tray, as in app-tray: a light rim, a spreading shadow and a small lift.
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(selected ? 0.35 : 0), lineWidth: 1)
        )
        .shadow(color: .black.opacity(selected ? 0.35 : 0.12), radius: selected ? 8 : 2, y: selected ? 5 : 1)
        .scaleEffect(selected ? 1.03 : 1)
        .offset(y: selected ? -3 : 0)
        .animation(.spring(response: 0.25, dampingFraction: 0.65), value: selected)
        .contentShape(Rectangle())
        .help(item.sourceName.map { "Copied from \($0)" } ?? "")
    }

    private var tint: Color { markNumber != nil ? .accentColor : item.kind.color }

    /// Full-width bar in the type's color: source app icon, type name, and the title when it says more.
    private var header: some View {
        HStack(spacing: 7) {
            Group {
                if let icon = item.sourceIcon {
                    Image(nsImage: icon).resizable()
                } else {
                    KindBadge(kind: item.kind, side: 22)
                }
            }
            .frame(width: 22, height: 22)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.kind.label)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                if item.title != item.kind.label {
                    Text(item.title)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
            .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
            Spacer(minLength: 0)
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(.black.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .help("Delete")
        }
        .padding(.horizontal, 8)
        .frame(height: size.headerHeight)
        .background(
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // Large faint type symbol bleeding off the right edge.
                Image(systemName: item.kind.symbol)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white.opacity(0.13))
                    .rotationEffect(.degrees(-12))
                    .offset(x: 10)
                LinearGradient(colors: [.white.opacity(0.25), .clear], startPoint: .top, endPoint: .center)
            }
            .clipped()
        )
        .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.12)).frame(height: 0.5) }
    }

    /// Tinted with the type's color, or the accent color when marked, with a light top edge.
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape
            .fill(Color.primary.opacity(selected ? 0.1 : 0.05))
            .overlay(shape.fill(LinearGradient(colors: [tint.opacity(markNumber != nil ? 0.3 : 0.16), tint.opacity(markNumber != nil ? 0.2 : 0.04)],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.03)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
    }

    @ViewBuilder private var preview: some View {
        if let thumbnail = item.thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else if let text = item.text {
            Text(String(text.prefix(600)))
                .font(.system(size: size.textSize))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(6)
        } else {
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
        }
    }
}

/// Scrolls the grid's underlying NSScrollView continuously while the pointer rests near the top or bottom.
/// Ported from folio's Filmstrip.
private final class TrayScroller: ObservableObject {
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

/// Reports the pointer location over the view, from its top left, or nil once the pointer leaves.
/// Used instead of .onContinuousHover, which never fires in the non-activating tray panel.
private struct PointerTracker: NSViewRepresentable {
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

/// Tooltip bubble above the view after the pointer rests on it.
/// Used instead of .help, which does not show in the non-activating tray panel.
private final class TooltipState: ObservableObject {
    var hovered = false
    @Published var shown = false
}

private struct TrayTooltip: ViewModifier {
    let text: String
    @StateObject private var state = TooltipState()

    func body(content: Content) -> some View {
        content
            .background(PointerTracker { point in
                let inside = point != nil
                guard inside != state.hovered else { return }
                state.hovered = inside
                if inside {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [state] in if state.hovered { withAnimation(.easeOut(duration: 0.12)) { state.shown = true } } }
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { state.shown = false }
                }
            })
            .overlay(alignment: .topTrailing) {
                if state.shown {
                    Text(text)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.leading)
                        .frame(width: 220, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.regularMaterial))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                        .alignmentGuide(.top) { $0[.bottom] + 4 }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .zIndex(state.shown ? 1 : 0)
    }
}

private extension View {
    func trayTooltip(_ text: String) -> some View { modifier(TrayTooltip(text: text)) }
}

/// Pointer over the header's buttons or drag strip, and whether the tray is being dragged.
private final class HeaderState: ObservableObject {
    @Published var closeHovered = false
    @Published var resetHovered = false
    @Published var handleHovered = false
    @Published var dragging = false
}

/// Close button, the strip that moves the tray with a grabber in the middle, and, once moved, a button that puts it
/// back under the menu-bar icon.
private struct TrayHeader: View {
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
            .help("Close (Esc)")
            .padding(.horizontal, 10)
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
            .help("Reset Position")
            .padding(.horizontal, 10)
            .opacity(position.topLeft == nil ? 0 : 1)
            .disabled(position.topLeft == nil)
        }
        .overlay(grabber.allowsHitTesting(false))
        .frame(height: 24)
        // Clear of the tray's rounded top edge, and as far from the search field as from the top.
        .padding(.vertical, 6)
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

/// Hands over the AppKit scroll view that backs the SwiftUI ScrollView this is placed in.
private struct EnclosingScrollViewFinder: NSViewRepresentable {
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
