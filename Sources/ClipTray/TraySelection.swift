import AppKit
import SwiftUI

// View state uses ObservableObjects: @State is a macro whose plugin ships only with Xcode, not the Command Line Tools
// that build.sh uses.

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

    /// Cards marked with their selection circle / ⌘-click / ⇧-click / a selection rectangle (⌘-drag) / ⌘A, in the order
    /// they were marked; dragging a marked card drags all of them in that order.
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

    /// Marks, or with all of `ids` marked already unmarks, those cards: a section's Select All.
    func toggleMarks(_ ids: [UUID]) {
        if ids.allSatisfy(marked.contains) {
            marked.removeAll { ids.contains($0) }
        } else {
            marked.append(contentsOf: ids.filter { !marked.contains($0) })
        }
        rangeStart = ids.last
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

    /// Tabs in order, for ⌘1…⌘7.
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

    /// `items` (from `visible`) cut into the sections the grid shows: one headed section per app when grouping by app,
    /// otherwise a single section without a header. Every card carries its `index`.
    func sections(of items: [ClipItem]) -> [TraySection] {
        guard grouping == .app else {
            return [TraySection(id: "all", title: nil, icon: nil, cards: items.enumerated().map { TraySection.Card(index: $0.offset, item: $0.element) })]
        }
        var sections: [TraySection] = []
        for (index, item) in items.enumerated() {
            let card = TraySection.Card(index: index, item: item)
            if let last = sections.last, last.id == item.sourceKey {
                sections[sections.count - 1].cards.append(card)
            } else {
                sections.append(TraySection(id: item.sourceKey, title: item.sourceName ?? "Other", icon: item.sourceIcon, cards: [card]))
            }
        }
        return sections
    }

    /// Index of the card one row above (`step` -1) or below (`step` 1) the card at `index`, in the same column or the
    /// last card of a shorter row. Nil at the top or bottom.
    func verticalNeighbor(of index: Int, step: Int, in items: [ClipItem]) -> Int? {
        GridMap(columns: TrayView.columns, sizes: sections(of: items).map { $0.cards.count }).neighbor(of: index, step: step)
    }

    /// All marked items, in marking order, if `item` is marked; otherwise only `item`. Used for drag, paste and copy.
    func group(for item: ClipItem, in items: [ClipItem]) -> [ClipItem] {
        marked.contains(item.id) ? markedItems(in: items) : [item]
    }

    /// Marked items, in marking order, including those the search or tab hides.
    func markedItems(in items: [ClipItem]) -> [ClipItem] {
        marked.compactMap { id in items.first { $0.id == id } }
    }

    /// Adds `ids` (in grid order) to the marks; ⌘A and Select All.
    func markAll(_ ids: [UUID]) {
        cancelPendingClear()
        marked.append(contentsOf: ids.filter { !marked.contains($0) })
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

    // MARK: - Removing

    /// Removes `group` from the history and from the marks, keeps the highlighted card in range, and offers to undo it.
    /// `verb` starts the message: "Deleted 3 cards".
    func delete(_ group: [ClipItem], from store: ClipboardStore, verb: String = "Deleted") {
        guard !group.isEmpty else { return }
        let ids = Set(group.map(\.id))
        var removed: [ClipItem] = []
        withAnimation(.easeOut(duration: 0.18)) {
            removed = store.remove(group)
            marked.removeAll { ids.contains($0) }
        }
        if marked.isEmpty { rangeStart = nil }
        index = min(index, max(visible(store.items).count - 1, 0))
        guard !removed.isEmpty else { return }
        showToast(TrayToast(symbol: "trash", message: "\(verb) \(removed.count) \(removed.count == 1 ? "card" : "cards")",
                            actionTitle: "Undo") { [weak self, weak store] in
            guard let store else { return }
            withAnimation(.easeOut(duration: 0.18)) { store.restore(removed) }
            self?.toast = nil
        })
    }

    /// Puts `group` on the clipboard, which moves it to the front, and says so. The tray stays open.
    func copy(_ group: [ClipItem], to store: ClipboardStore) {
        guard !group.isEmpty else { return }
        store.copy(group)
        moveByKeyboard(to: 0)
        showToast(TrayToast(symbol: "checkmark.circle.fill",
                            message: group.count == 1 ? "Copied to the clipboard" : "Copied \(group.count) cards to the clipboard"),
                  lifetime: 2)
    }

    /// Message in the footer in place of its hints, until `lifetime` has passed or another replaces it.
    @Published private(set) var toast: TrayToast?
    private var toastWork: DispatchWorkItem?

    func showToast(_ toast: TrayToast, lifetime: TimeInterval = 6) {
        toastWork?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { self.toast = toast }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.15)) { self?.toast = nil }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    func dismissToast() {
        toastWork?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { toast = nil }
    }

    /// Takes back the last removal, if its message is still showing.
    @discardableResult
    func undoLastRemoval() -> Bool {
        guard let action = toast?.action else { return false }
        action()
        return true
    }

    // MARK: - Overlays

    /// The footer shows the custom history size field; AppDelegate's key monitor leaves keys to it.
    @Published var isEditingCapacity = false
    /// The settings popover is open; AppDelegate's key monitor leaves keys to it, except Escape, which closes it.
    @Published var isShowingSettings = false
    /// The view-options popover (sort, grouping, card size) is open; handled like the settings popover.
    @Published var isShowingView = false
    /// The temporary tray is open.
    @Published var isTempTrayOpen = false

    var isShowingPopover: Bool { isShowingSettings || isShowingView }

    func closePopovers() {
        isShowingSettings = false
        isShowingView = false
    }

    func reset() {
        cancelPendingClear()
        toastWork?.cancel()
        toast = nil
        isEditingCapacity = false
        closePopovers()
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

/// A message with an optional action, shown in the tray's footer.
struct TrayToast: Identifiable {
    let id = UUID()
    let symbol: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(symbol: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }
}

/// The cards of one app (or all cards, ungrouped), in the order the grid lays them out.
struct TraySection: Identifiable {
    struct Card: Identifiable {
        /// Position among all shown cards, which `TraySelection.index` counts in.
        let index: Int
        let item: ClipItem
        var id: UUID { item.id }
    }

    let id: String
    /// The app's name; nil for the single section of an ungrouped tray, which has no header.
    let title: String?
    let icon: NSImage?
    var cards: [Card]
}

/// Moving between cards laid out in sections of `columns` columns, each section starting a new row.
struct GridMap {
    let columns: Int
    /// Cards per section, in order.
    let sizes: [Int]

    /// The card one row above (`step` -1) or below (`step` 1) `index`, in the same column, or the last card of a shorter
    /// row. Past a section's last row it continues in the next section. Nil at the top or bottom.
    func neighbor(of index: Int, step: Int) -> Int? {
        guard index >= 0 else { return nil }
        var start = 0
        for (section, size) in sizes.enumerated() {
            guard index < start + size else {
                start += size
                continue
            }
            let offset = index - start
            let row = offset / columns, column = offset % columns
            let rows = (size + columns - 1) / columns
            if step > 0 {
                if row + 1 < rows { return start + min((row + 1) * columns + column, size - 1) }
                guard section + 1 < sizes.count, sizes[section + 1] > 0 else { return nil }
                return start + size + min(column, sizes[section + 1] - 1)
            }
            if row > 0 { return start + (row - 1) * columns + column }
            guard section > 0, sizes[section - 1] > 0 else { return nil }
            let previous = sizes[section - 1]
            let lastRow = (previous + columns - 1) / columns - 1
            return start - previous + min(lastRow * columns + column, previous - 1)
        }
        return nil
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

    /// Singular name, for a card without a source app.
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
    /// Height of the card's header: source app, time, and the actions under the pointer.
    var headerHeight: CGFloat { 32 }
    /// Height of the card's footer: type and size.
    var footerHeight: CGFloat { 24 }
    private var previewInset: CGFloat { 6 }
    /// The preview's size: what the card leaves between its header and footer.
    var previewWidth: CGFloat { cardWidth - 2 * previewInset }
    var previewHeight: CGFloat { cardHeight - headerHeight - footerHeight - previewInset }
    var textSize: CGFloat { (12 * scale).rounded() }
}
