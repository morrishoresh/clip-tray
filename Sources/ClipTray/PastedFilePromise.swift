import AppKit
import UniformTypeIdentifiers

/// Drag item for an image or text card. Dropped in Finder it becomes a file named and formatted the way Finder's
/// own paste names and formats it: "Pasted <date> at <time>.png" for an image, "….textClipping" for text.
/// Other apps still receive the item's own representations.
final class PastedFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private let representations: [(type: NSPasteboard.PasteboardType, data: Data)]
    private let fileData: Data
    /// Written as the file's com.apple.ResourceFork attribute; text clippings have one.
    private let resourceFork: Data?
    private let fileExtension: String

    /// Writes run one at a time, so the check for a free file name and the write can't interleave.
    private static let writeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    /// Nil for items Finder wouldn't paste as a single file, e.g. files or links.
    init?(item: ClipItem) {
        guard item.representations.count == 1 else { return nil }
        let reps = item.representations[0]
        let types = reps.map(\.type)
        func data(_ type: NSPasteboard.PasteboardType) -> Data? { reps.first { $0.type == type }?.data }

        let promisedType: String
        switch item.kind {
        case .image:
            // PNG when there is one, otherwise the first image format, as is.
            let imageType = types.contains(.png) ? .png
                : types.first { UTType($0.rawValue)?.conforms(to: .image) == true }
            guard let imageType, let utType = UTType(imageType.rawValue), let ext = utType.preferredFilenameExtension,
                  let imageData = data(imageType) else { return nil }
            fileData = imageData
            resourceFork = nil
            fileExtension = ext
            promisedType = utType.identifier
        case .text, .url:
            // A link keeps its own drop behavior (a .webloc in Finder).
            guard !types.contains(.URL) else { return nil }
            guard let clipping = TextClipping(rtf: data(.rtf), plainText: item.text) else { return nil }
            fileData = clipping.dataFork
            resourceFork = clipping.resourceFork
            fileExtension = "textClipping"
            promisedType = "com.apple.finder.textclipping"
        case .files, .other:
            return nil
        }
        representations = reps
        super.init()
        fileType = promisedType
        delegate = self
    }

    // MARK: - Pasteboard

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + representations.map(\.type)
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType,
                                 pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        representations.contains { $0.type == type } ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        representations.first { $0.type == type }?.data ?? super.pasteboardPropertyList(forType: type)
    }

    // MARK: - NSFilePromiseProviderDelegate

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        "\(Self.baseName(for: Date())).\(fileExtension)"
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.writeQueue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            var destination = Self.unusedURL(like: url)
            try fileData.write(to: destination, options: .withoutOverwriting)
            if let resourceFork {
                let status = resourceFork.withUnsafeBytes {
                    setxattr(destination.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
                }
                if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            var values = URLResourceValues()
            values.hasHiddenExtension = true  // Finder hides the extension of the files it pastes.
            try destination.setResourceValues(values)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    /// "Pasted 03-12-2026 at 13.00.57": the short date and medium time of the user's locale, with the separators
    /// Finder uses in file names.
    private static func baseName(for date: Date) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .short
        dateFormatter.timeStyle = .none
        let timeFormatter = DateFormatter()
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .medium
        let day = dateFormatter.string(from: date)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let time = timeFormatter.string(from: date).replacingOccurrences(of: ":", with: ".")
        return "Pasted \(day) at \(time)"
    }

    /// `url`, or "<name> 2.<ext>", "<name> 3.<ext>", … when that is taken, e.g. by another card dropped in the same second.
    private static func unusedURL(like url: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let candidate = folder.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
