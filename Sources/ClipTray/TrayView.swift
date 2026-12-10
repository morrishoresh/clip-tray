import AppKit
import ServiceManagement
import SwiftUI

// View state uses ObservableObjects: @State is a macro whose plugin ships only with Xcode,
// not the Command Line Tools that build.sh uses.

/// Selected card: follows the pointer, or the arrow keys via AppDelegate's key monitor.
final class TraySelection: ObservableObject {
    /// Orders the groups.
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

    /// Only cards of this type are shown; nil shows all.
    @Published var kindFilter: ClipItem.Kind? {
        didSet { if kindFilter != oldValue { index = 0 } }
    }

    /// Types offered by the type filter, in its order: most used first, then in `defaultFilterKinds` order.
    /// ⌘2…⌘5 pick them, ⌘1 shows all. Sorted when the tray opens and when the learning is reset, not on every use,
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

    /// Cards shown, in display order: matching `query`, then sorted into groups. `index` counts in this order.
    func visible(_ items: [ClipItem]) -> [ClipItem] {
        groups(items).flatMap(\.items)
    }

    /// Items of `kindFilter` matching `query`, split by `grouping`. Groups are ordered by how often their app
    /// was used, then by their newest item; items stay newest first.
    func groups(_ items: [ClipItem]) -> [TrayGroup] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let matching = items.filter { item in
            (kindFilter == nil || item.kind == kindFilter) && words.allSatisfy { item.matches(String($0)) }
        }
        guard grouping != .none else { return [TrayGroup(id: "", title: nil, icon: nil, start: 0, items: matching)] }

        var keys: [String] = []
        var members: [String: [ClipItem]] = [:]
        for item in matching {
            let key = item.sourceKey
            if members[key] == nil { keys.append(key) }
            members[key, default: []].append(item)
        }
        let counts = usage.apps
        // Stable: equally used groups keep the newest-item order.
        keys = keys.enumerated().sorted { a, b in
            let (countA, countB) = (counts[a.element] ?? 0, counts[b.element] ?? 0)
            return countA != countB ? countA > countB : a.offset < b.offset
        }.map(\.element)
        var start = 0
        return keys.map { key in
            let items = members[key]!
            defer { start += items.count }
            return TrayGroup(id: key, title: items[0].sourceName ?? "Unknown App", icon: items[0].sourceIcon, start: start, items: items)
        }
    }

    /// Index of the card one row above (`step` -1) or below (`step` 1) the card at `index`, in the same column or
    /// the last card of a shorter row. Rows don't continue across groups. Nil at the top or bottom.
    func verticalNeighbor(of index: Int, step: Int, in groups: [TrayGroup]) -> Int? {
        let columns = TrayView.columns
        let rows = groups.flatMap { group in
            stride(from: group.start, to: group.end, by: columns).map { $0..<min($0 + columns, group.end) }
        }
        guard let row = rows.firstIndex(where: { $0.contains(index) }), rows.indices.contains(row + step) else { return nil }
        let target = rows[row + step]
        return min(target.lowerBound + index - rows[row].lowerBound, target.upperBound - 1)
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

    func reset() {
        cancelPendingClear()
        dropTargeted = false
        query = ""
        kindFilter = nil
        sortFilterKinds()
        index = 0
        marked = []
        rangeStart = nil
        bandBase = []
    }
}

enum TrayGrouping: String, CaseIterable {
    case none, app

    var label: String {
        switch self {
        case .none: return "None"
        case .app: return "App"
        }
    }
}

/// One section of the tray. `title` is nil when cards are not grouped.
struct TrayGroup: Identifiable {
    let id: String
    let title: String?
    let icon: NSImage?
    /// Index of the first item among all shown cards.
    let start: Int
    let items: [ClipItem]

    var end: Int { start + items.count }
}

private final class FooterState: ObservableObject {
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
}


/// Grid of recent clipboard items, newest first, scrolling vertically.
struct TrayView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var selection: TraySelection
    /// Observed so the groups re-sort when the learned usage is reset.
    @ObservedObject var usage: UsageStats
    let onPaste: (ClipItem) -> Void

    @StateObject private var footer = FooterState()
    @StateObject private var scroller = TrayScroller()
    @FocusState private var searchFocused: Bool

    static let cardWidth: CGFloat = 150
    static let cardHeight: CGFloat = 156
    static let columns = 4
    private static let spacing: CGFloat = 10
    private static let padding: CGFloat = 12
    private static let visibleRows = 3
    private static let headerHeight: CGFloat = 18
    /// Pointer within this distance of the top or bottom of the grid scrolls it, faster nearer the edge.
    private static let edgeZone: CGFloat = 50
    private static let maxScrollSpeed: CGFloat = 900

    var body: some View {
        let groups = selection.groups(store.items)
        let items = groups.flatMap(\.items)
        VStack(spacing: 0) {
            if !store.items.isEmpty {
                VStack(spacing: 8) {
                    searchField
                    HStack {
                        kindPicker
                        Spacer()
                        groupPicker
                    }
                }
                .padding([.horizontal, .top], Self.padding)
                // The panel becomes key only after it is shown.
                .onAppear { DispatchQueue.main.async { searchFocused = true } }
            }
            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("Copy or drop something and it will appear here")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 170)
            } else if items.isEmpty {
                Text("No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 80)
            } else {
                GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(Self.cardWidth), spacing: Self.spacing), count: Self.columns),
                            spacing: Self.spacing
                        ) {
                            ForEach(groups) { group in
                                if let title = group.title {
                                    Section {
                                        cards(group)
                                    } header: {
                                        header(title, icon: group.icon, count: group.items.count)
                                    }
                                } else {
                                    cards(group)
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
                    .onChange(of: selection.kindFilter) { _ in scrollToTop() }
                }
                }
                .frame(height: gridHeight(groups))
            }


            Divider()

            HStack {
                settingsMenu
                Spacer()
                if !store.items.isEmpty {
                    Text(selection.marked.isEmpty ? "⌘-click or ⌘-drag selects · double-click pastes" : "\(selection.marked.count) selected · drag to an app")
                        .foregroundStyle(.tertiary)
                    if !selection.marked.isEmpty {
                        Button("Clear Selection") { selection.clearMarks() }
                    }
                    // Clears only the cards the search and type filter show.
                    Button(items.count == store.items.count ? "Clear" : "Clear \(items.count) Shown") { remove(items) }
                        .disabled(items.isEmpty)
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: width)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: selection.dropTargeted ? 3 : 0)
        )
    }

    private var settingsMenu: some View {
        Menu {
            Toggle("Launch at Login", isOn: $footer.launchAtLogin)
            Picker("History Size", selection: Binding(get: { store.capacity }, set: { capacity in
                store.capacity = capacity
                forgetRemovedMarks()
            })) {
                ForEach(ClipboardStore.capacityChoices, id: \.self) { Text("\($0) items").tag($0) }
            }
            Divider()
            Button("Reset Learning") {
                usage.reset()
                selection.sortFilterKinds()
            }
            .disabled(usage.isEmpty)
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
        .onChange(of: footer.launchAtLogin, perform: setLaunchAtLogin)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search", text: $selection.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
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

    private var kindPicker: some View {
        Picker("Type", selection: $selection.kindFilter) {
            Text("All").tag(ClipItem.Kind?.none)
            ForEach(selection.filterKinds, id: \.self) { kind in
                Text(kind.name).tag(ClipItem.Kind?.some(kind))
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .font(.caption)
        .fixedSize()
        .help("Show one type (⌘1–⌘\(selection.filterKinds.count + 1)); most used types come first")
    }

    private var groupPicker: some View {
        Picker("Group by", selection: $selection.grouping) {
            ForEach(TrayGrouping.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .font(.caption)
        .fixedSize()
    }

    @ViewBuilder private func cards(_ group: TrayGroup) -> some View {
        ForEach(Array(group.items.enumerated()), id: \.element.id) { offset, item in
            ClipCard(
                item: item,
                selected: group.start + offset == selection.index,
                markNumber: selection.marked.firstIndex(of: item.id).map { $0 + 1 },
                onDelete: { delete(item) }
            )
                .id(item.id)
                .background(CardAnchor(itemID: item.id))
                .onTapGesture { tapped(item) }
                .contextMenu {
                    Button("Paste") { onPaste(item) }
                    Button("Copy") { store.copy(selection.group(for: item, in: store.items)) }
                    Divider()
                    Button("Delete") { delete(item) }
                }
        }
    }

    private func header(_ title: String, icon: NSImage?, count: Int) -> some View {
        HStack(spacing: 5) {
            if let icon {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: 14, height: 14)
            }
            Text(title).font(.system(size: 11, weight: .semibold))
            Text("\(count)").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .frame(height: Self.headerHeight)
    }

    /// Scrolls to the top, so the first group's header shows too, after the grid has laid out its new cards.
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
        return columns * Self.cardWidth + (columns - 1) * Self.spacing + 2 * Self.padding
    }

    /// Grows with the shown cards and group headers up to `visibleRows` rows (plus a header when grouped), then scrolls.
    private func gridHeight(_ groups: [TrayGroup]) -> CGFloat {
        let headed = groups.first?.title != nil
        let header = headed ? Self.headerHeight + Self.spacing : 0
        var content = -Self.spacing
        for group in groups where !group.items.isEmpty {
            let rows = CGFloat((group.items.count + Self.columns - 1) / Self.columns)
            content += header + rows * (Self.cardHeight + Self.spacing)
        }
        let rows = CGFloat(Self.visibleRows)
        let cap = header + rows * Self.cardHeight + (rows - 1) * Self.spacing
        return min(content, cap) + 2 * Self.padding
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

private struct ClipCard: View {
    @ObservedObject var item: ClipItem
    let selected: Bool
    /// Position in the marking order, if marked.
    let markNumber: Int?
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if let icon = item.sourceIcon {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // Keeps the title clear of the delete button.
            .padding(.trailing, 12)
            preview
                .frame(width: TrayView.cardWidth - 16, height: 96)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 4) {
                Text(item.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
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
        .frame(width: TrayView.cardWidth, height: TrayView.cardHeight, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(markNumber != nil ? Color.accentColor.opacity(0.25) : Color.primary.opacity(selected ? 0.12 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0)
        )
        .overlay(alignment: .topTrailing) {
            Button(action: onDelete) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Delete")
            .padding(5)
        }
        .contentShape(Rectangle())
        .help(item.sourceName.map { "Copied from \($0)" } ?? "")
    }

    @ViewBuilder private var preview: some View {
        if let thumbnail = item.thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else if let text = item.text {
            Text(String(text.prefix(300)))
                .font(.system(size: 13))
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
