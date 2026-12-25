import AppKit
import CryptoKit

/// Files for attachments copied in Mail, which puts them on the pasteboard inside a web archive, without a file URL.
/// Each is written to Application Support's ClipTray/Attachments/<hash>/<name> and lives as long as an item refers to it.
enum MailAttachments {
    /// Keeps one attachment's folder on disk; the folder is deleted once its last token is gone.
    final class Token {
        fileprivate let folder: String

        fileprivate init(folder: String) {
            self.folder = folder
            lock.withLock { counts[folder, default: 0] += 1 }
        }

        deinit {
            let folder = folder
            lock.withLock { counts[folder, default: 1] -= 1 }
            // On the next pass, so an item that replaces this one can take the folder over.
            DispatchQueue.main.async { MailAttachments.removeIfUnused(folder) }
        }
    }

    private static let webArchiveType = NSPasteboard.PasteboardType("com.apple.webarchive")
    private static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClipTray/Attachments", isDirectory: true)
    private static let lock = NSLock()
    private static var counts: [String: Int] = [:]

    /// Writes the attachments on `pasteboard` to files and returns their URLs. Empty when there are none, when text was
    /// copied along with them, or when one can't be written.
    static func files(from pasteboard: NSPasteboard) -> [URL] {
        guard let items = pasteboard.pasteboardItems, !(pasteboard.types ?? []).contains(.fileURL) else { return [] }
        // An attachment stands in the text as an object replacement character, or not at all.
        let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))
        let text = pasteboard.string(forType: .string) ?? ""
        guard text.trimmingCharacters(in: blank).isEmpty else { return [] }
        let wrappers = items.compactMap { $0.data(forType: webArchiveType) }.flatMap(attachments(inWebArchive:))
        do {
            return try wrappers.map { try write($0.data, name: $0.name) }
        } catch {
            NSLog("Could not save a Mail attachment: %@", error.localizedDescription)
            return []
        }
    }

    /// Tokens for those of `urls` that are attachment files; other files need none.
    static func tokens(for urls: [URL]) -> [Token] {
        urls.compactMap { url in
            let folder = url.deletingLastPathComponent()
            guard folder.deletingLastPathComponent().path == directory.path else { return nil }
            return Token(folder: folder.lastPathComponent)
        }
    }

    /// Deletes files no item refers to, left by a previous run. Call once the saved items are loaded.
    static func removeUnused() {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        folders.forEach(removeIfUnused)
    }

    private static func removeIfUnused(_ folder: String) {
        let url = directory.appendingPathComponent(folder, isDirectory: true)
        // The clipboard may still hold the file of an item deleted from the tray; the next launch checks it again.
        let copied = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !copied.contains(where: { $0.deletingLastPathComponent().path == url.path }) else { return }
        lock.withLock {
            guard counts[folder, default: 0] == 0 else { return }
            counts[folder] = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Mail stores each attachment as a subresource holding an archived file wrapper, whose data is the wrapper's
    /// serialized representation. Read as a property list, so no archived classes are instantiated.
    private static func attachments(inWebArchive data: Data) -> [(name: String, data: Data)] {
        guard let archive = propertyList(data), let resources = archive["WebSubresources"] as? [[String: Any]] else { return [] }
        return resources.compactMap { resource in
            guard let data = resource["WebResourceData"] as? Data, data.starts(with: Data("bplist".utf8)),
                  let objects = propertyList(data)?["$objects"] as? [Any] else { return nil }
            for case let object as [String: Any] in objects {
                guard let serialized = object["NS.data"] as? Data,
                      let wrapper = FileWrapper(serializedRepresentation: serialized), wrapper.isRegularFile,
                      let contents = wrapper.regularFileContents else { continue }
                return (safeName(wrapper.preferredFilename ?? wrapper.filename), contents)
            }
            return nil
        }
    }

    private static func propertyList(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The sender chose the name, so it must not lead out of the attachment's folder.
    private static func safeName(_ name: String?) -> String {
        let name = (name ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
        return ["", ".", ".."].contains(name) ? "Attachment" : name
    }

    /// The folder is named by content and file name, so copying the same attachment again gives the same URL.
    private static func write(_ data: Data, name: String) throws -> URL {
        var hash = SHA256()
        hash.update(data: Data(name.utf8))
        hash.update(data: Data([0]))
        hash.update(data: data)
        let folder = hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        let folderURL = directory.appendingPathComponent(folder, isDirectory: true)
        var url = folderURL.appendingPathComponent(name, isDirectory: false)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            // Marked as Mail marks saved attachments, so Gatekeeper checks apps and scripts among them.
            var values = URLResourceValues()
            values.quarantineProperties = [
                kLSQuarantineAgentNameKey as String: "Mail",
                kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
            ]
            try url.setResourceValues(values)
        } catch {
            try? FileManager.default.removeItem(at: folderURL)
            throw error
        }
        return url
    }
}
