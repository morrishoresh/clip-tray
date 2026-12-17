import Foundation

/// Saves the clipboard history in Application Support so it survives restarts. Each item's data goes in its own
/// file, written once; the order and dates go in index.plist, rewritten on every change. The text ContentText
/// found in an item goes in a .txt file, so it isn't extracted again. Disk writes run on a serial background queue.
final class ClipHistory {
    struct Entry: Codable {
        let id: UUID
        let date: Date
        /// Optional so indexes saved before favorites existed still load.
        let favorite: Bool?
        /// Optional, like `favorite`, for indexes saved before paste counts existed.
        let pasteCount: Int?
    }

    struct Representation: Codable {
        let type: String
        let data: Data
    }

    struct StoredItem: Codable {
        let sourceName: String?
        let sourceBundleURL: URL?
        let representations: [[Representation]]
    }

    private let directory: URL
    private let queue = DispatchQueue(label: "ClipHistory")
    /// Items with a file on disk, or one queued to be written.
    private var savedIDs: Set<UUID> = []

    /// Keeps the history in `directory`, Application Support's ClipTray/History by default.
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipTray/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private var indexURL: URL { directory.appendingPathComponent("index.plist") }

    private func itemURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).plist") }

    /// Named with ContentText.version, so text saved by an older version is not used and gets deleted by `load`.
    private func textURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).v\(ContentText.version).txt")
    }

    /// Text saved by `saveText`; nil if the item has not been indexed. Safe to call from any thread.
    func loadText(_ id: UUID) -> String? {
        try? String(contentsOf: textURL(id), encoding: .utf8)
    }

    func saveText(_ text: String, id: UUID) {
        queue.async { [self] in try? text.write(to: textURL(id), atomically: true, encoding: .utf8) }
    }

    /// Items in the saved order. Item files missing from the index are deleted.
    func load() -> [ClipItem] {
        let decoder = PropertyListDecoder()
        let entries = (try? Data(contentsOf: indexURL)).flatMap { try? decoder.decode([Entry].self, from: $0) } ?? []
        let items = entries.compactMap { entry -> ClipItem? in
            guard let data = try? Data(contentsOf: itemURL(entry.id)),
                  let stored = try? decoder.decode(StoredItem.self, from: data) else { return nil }
            let item = ClipItem(restoring: stored, id: entry.id, date: entry.date)
            item?.isFavorite = entry.favorite ?? false
            item?.pasteCount = entry.pasteCount ?? 0
            return item
        }
        savedIDs = Set(items.map(\.id))
        let keep = Set(savedIDs.flatMap { [itemURL($0).lastPathComponent, textURL($0).lastPathComponent] }
            + [indexURL.lastPathComponent])
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        return items
    }

    func save(_ items: [ClipItem]) {
        let entries = items.map { Entry(id: $0.id, date: $0.date, favorite: $0.isFavorite ? true : nil,
                                               pasteCount: $0.pasteCount > 0 ? $0.pasteCount : nil) }
        let added = items.filter { !savedIDs.contains($0.id) }.map { ($0.id, $0.stored) }
        let ids = Set(items.map(\.id))
        let removed = savedIDs.subtracting(ids)
        savedIDs = ids
        queue.async { [self] in
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            // Item files first, so the index never names an item that isn't on disk.
            for (id, stored) in added {
                try? encoder.encode(stored).write(to: itemURL(id), options: .atomic)
            }
            try? encoder.encode(entries).write(to: indexURL, options: .atomic)
            for id in removed {
                try? FileManager.default.removeItem(at: itemURL(id))
                try? FileManager.default.removeItem(at: textURL(id))
            }
        }
    }
}
