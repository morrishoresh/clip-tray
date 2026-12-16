import Foundation

/// A temporary tray kept with its Save button.
struct SavedTray: Identifiable {
    let id: UUID
    let date: Date
    let items: [ClipItem]
}

/// Saved temporary trays, newest first, shown in the main tray's Saved tab. Each is one file in Application Support.
final class SavedTrayStore: ObservableObject {
    @Published private(set) var trays: [SavedTray] = []

    private struct Stored: Codable {
        let date: Date
        let items: [ClipHistory.StoredItem]
    }

    private let directory: URL
    private let queue = DispatchQueue(label: "SavedTrays")

    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipTray/SavedTrays", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        trays = load()
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).plist") }

    private func load() -> [SavedTray] {
        let decoder = PropertyListDecoder()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file -> SavedTray? in
            guard file.pathExtension == "plist", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file), let stored = try? decoder.decode(Stored.self, from: data)
            else { return nil }
            let items = stored.items.compactMap { ClipItem(restoring: $0, id: UUID(), date: stored.date) }
            return SavedTray(id: id, date: stored.date, items: items)
        }
        .sorted { $0.date > $1.date }
    }

    /// Saves `items` as the tray `id`, or as a new one when `id` is nil, and moves it to the front.
    /// Returns the tray's id.
    @discardableResult
    func save(_ items: [ClipItem], as id: UUID?) -> UUID {
        let tray = SavedTray(id: id ?? UUID(), date: Date(), items: items)
        trays.removeAll { $0.id == tray.id }
        trays.insert(tray, at: 0)
        let stored = Stored(date: tray.date, items: items.map(\.stored))
        let url = url(tray.id)
        queue.async {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? encoder.encode(stored).write(to: url, options: .atomic)
        }
        return tray.id
    }

    /// Called with the id of a deleted tray.
    var onDelete: ((UUID) -> Void)?

    func delete(_ tray: SavedTray) {
        delete(id: tray.id)
    }

    func delete(id: UUID) {
        trays.removeAll { $0.id == id }
        let url = url(id)
        queue.async { try? FileManager.default.removeItem(at: url) }
        onDelete?(id)
    }
}
