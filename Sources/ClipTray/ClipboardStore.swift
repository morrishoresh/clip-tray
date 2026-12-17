import AppKit

/// Polls the general pasteboard and keeps the most recent items, newest first, saved by ClipHistory.
final class ClipboardStore: ObservableObject {
    @Published private(set) var items: [ClipItem] = []

    private let pasteboard: NSPasteboard
    /// Most items kept besides favorites; older ones are dropped. Kept across launches.
    @Published var capacity = UserDefaults.standard.object(forKey: "capacity") as? Int ?? 50 {
        didSet {
            UserDefaults.standard.set(capacity, forKey: "capacity")
            if trim() { history.save(items) }
        }
    }
    static let capacityChoices = [25, 50, 100, 200, 500]
    /// Allowed custom sizes. Every item stays in memory, so the top is kept modest.
    static let capacityRange = 1...5000
    private var lastChangeCount: Int
    private var timer: Timer?
    private let history: ClipHistory
    private let usage: UsageStats
    /// Extracts the text inside documents and images for search, one item at a time.
    private let indexQueue = DispatchQueue(label: "ContentText", qos: .utility)

    /// `pasteboard` and `history` are the general pasteboard and the saved history, except where a test or preview
    /// supplies its own.
    init(usage: UsageStats, pasteboard: NSPasteboard = .general, history: ClipHistory = ClipHistory()) {
        self.usage = usage
        self.pasteboard = pasteboard
        self.history = history
        items = history.load()
        lastChangeCount = pasteboard.changeCount
        items.forEach(indexContent)
        // The pasteboard has no change notification; polling changeCount is the standard approach.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // At launch the pasteboard usually holds an item already in the history; it stays where it is.
        add(from: pasteboard, movingExisting: false)
    }

    private func poll() {
        if pasteboard.changeCount != lastChangeCount {
            lastChangeCount = pasteboard.changeCount
            emptyPolls = 0
        } else if emptyPolls == 0 || emptyPolls >= Self.maxEmptyPolls {
            return
        }
        // Some apps (e.g. WhatsApp) clear the clipboard first and write to it only once the content is ready, which
        // does not change the count again; an empty clipboard is read again on the next polls.
        guard !(pasteboard.types ?? []).isEmpty else {
            emptyPolls += 1
            return
        }
        emptyPolls = 0
        if let copyTarget {
            if let item = ClipItem(pasteboard: pasteboard, source: NSWorkspace.shared.frontmostApplication) { copyTarget(item) }
        } else {
            add(from: pasteboard)
        }
    }

    /// While set, new copies and screen captures go here instead of the history (the temporary tray).
    var copyTarget: ((ClipItem) -> Void)?

    /// Polls in a row that found the changed clipboard still empty.
    private var emptyPolls = 0
    private static let maxEmptyPolls = 20

    /// Records the contents of `pasteboard` (the general one, or a drag's), crediting the frontmost app.
    /// Returns false when there is nothing recordable.
    @discardableResult
    func add(from pasteboard: NSPasteboard, movingExisting: Bool = true) -> Bool {
        add(ClipItem(pasteboard: pasteboard, source: NSWorkspace.shared.frontmostApplication), movingExisting: movingExisting)
    }

    /// Puts a screen-area capture on the clipboard and records it, credited to Screen Capture.
    /// Returns the recorded item, for the capture thumbnail.
    @discardableResult
    func addScreenCapture(_ png: Data) -> ClipItem? {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        return recordScreenCapture()
    }

    /// Puts the text read from a screen-area capture on the clipboard and records it, credited to Screen Capture.
    func addScreenCaptureText(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        recordScreenCapture()
    }

    @discardableResult
    private func recordScreenCapture() -> ClipItem? {
        lastChangeCount = pasteboard.changeCount
        let item = ClipItem(screenCapture: pasteboard)
        if let copyTarget, let item { copyTarget(item) } else { add(item) }
        return item
    }

    @discardableResult
    private func add(_ item: ClipItem?, movingExisting: Bool = true) -> Bool {
        guard let item else { return false }
        // The launch-time check finds a copy made before launch, usually counted already.
        if movingExisting { usage.record([item]) }

        // Recording something already in the history moves it to the front.
        if let existing = items.first(where: { $0.fingerprint == item.fingerprint }) {
            if movingExisting { moveToFront(existing) }
        } else {
            items.insert(item, at: 0)
            trim()
            history.save(items)
            indexContent(item)
        }
        return true
    }

    /// Sets the item's `contentText` from ClipHistory's copy, or extracts it and saves it there,
    /// then refreshes the tray so a search in progress takes it in.
    private func indexContent(_ item: ClipItem) {
        guard ContentText.isIndexable(item) else { return }
        let history = history
        indexQueue.async { [weak self] in
            let text = history.loadText(item.id) ?? {
                let (text, complete) = ContentText.extract(from: item)
                // Files that couldn't be opened are tried again on the next launch.
                if complete { history.saveText(text, id: item.id) }
                return text
            }()
            DispatchQueue.main.async {
                item.contentText = text
                self?.objectWillChange.send()
            }
        }
    }

    /// Puts `item` on the pasteboard and moves it to the front.
    func copy(_ item: ClipItem) {
        copy([item])
    }

    /// Puts all of `items` on the pasteboard, in order, and moves them to the front in that order.
    func copy(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        usage.record(items)
        pasteboard.clearContents()
        pasteboard.writeObjects(items.flatMap { $0.pasteboardItems() })
        lastChangeCount = pasteboard.changeCount
        for item in items.reversed() { moveToFront(item) }
    }

    /// Puts only the plain text of the clipboard on it, runs `paste` (which posts ⌘V), then puts the original contents
    /// back. Neither change is recorded as a new item. Returns false when the clipboard holds no text.
    @discardableResult
    func pastePlainText(_ paste: @escaping () -> Void) -> Bool {
        guard let text = pasteboard.string(forType: .string) else { return false }
        let saved: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastChangeCount = pasteboard.changeCount
        let plainChangeCount = lastChangeCount
        paste()
        // Gives the app time to read the clipboard; skipped if something else was copied meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.plainPasteRestoreDelay) { [weak self] in
            guard let self, pasteboard.changeCount == plainChangeCount else { return }
            pasteboard.clearContents()
            pasteboard.writeObjects(saved)
            lastChangeCount = pasteboard.changeCount
        }
        return true
    }

    private static let plainPasteRestoreDelay: TimeInterval = 0.5

    /// Drops the oldest items that are not favorites until at most `capacity` of them are left. Returns whether any were dropped.
    @discardableResult
    private func trim() -> Bool {
        var excess = items.filter { !$0.isFavorite }.count - capacity
        guard excess > 0 else { return false }
        for index in items.indices.reversed() where excess > 0 && !items[index].isFavorite {
            items.remove(at: index)
            excess -= 1
        }
        return true
    }

    func setFavorite(_ items: [ClipItem], _ favorite: Bool) {
        items.forEach { $0.isFavorite = favorite }
        // Unmarking favorites may leave more items than the history size.
        if !favorite { trim() }
        history.save(self.items)
        objectWillChange.send()
    }

    /// Counts a paste from the tray or a drop into an app.
    func recordPaste(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        items.forEach { $0.pasteCount += 1 }
        history.save(self.items)
        objectWillChange.send()
    }

    func remove(_ item: ClipItem) {
        remove([item])
    }

    /// Drops `removed` from the history and returns the ones that were in it, for `restore`.
    @discardableResult
    func remove(_ removed: [ClipItem]) -> [ClipItem] {
        let ids = Set(removed.map(\.id))
        let dropped = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        history.save(items)
        return dropped
    }

    /// Puts items dropped by `remove` back, each before the first item that is older, which is where it was
    /// unless something was copied since.
    func restore(_ restored: [ClipItem]) {
        for item in restored where !items.contains(where: { $0.id == item.id }) {
            items.insert(item, at: items.firstIndex { $0.date < item.date } ?? items.count)
        }
        trim()
        history.save(items)
    }

    /// Replaces the items without saving them; for previews and tests.
    func seed(_ seeded: [ClipItem]) {
        items = seeded
    }

    private func moveToFront(_ item: ClipItem) {
        item.touch()
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        history.save(items)
    }
}
