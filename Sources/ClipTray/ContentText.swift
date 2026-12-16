import AppKit
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Text inside an item's documents and images, for search: PDF text (OCR for scanned pages), Word and other
/// rich-text documents, any file whose bytes are text (whatever its extension), and OCR of images.
/// Also reads the text of ⌥⌥ captures. Slow; run off the main thread.
enum ContentText {
    /// Bumped when extraction finds more than before, so ClipHistory's saved text is extracted again.
    static let version = 2

    /// Longest text kept per item, so searching stays fast.
    private static let maxLength = 100_000
    private static let maxFiles = 20
    private static let maxFileBytes = 100 * 1024 * 1024
    /// Bytes read from a file that may be text; enough for `maxLength` characters.
    private static let maxTextBytes = 512 * 1024
    /// Pages of a PDF without a text layer that are run through OCR.
    private static let maxScannedPages = 5
    /// Longest side images are scaled to before OCR.
    private static let maxOCRPixels = 4096

    private static let wordTypes: [UTType] = [
        UTType("org.openxmlformats.wordprocessingml.document"), UTType("com.microsoft.word.doc"),
        UTType("org.oasis-open.opendocument.text"), .rtf, .rtfd,
    ].compactMap { $0 }

    static func isIndexable(_ item: ClipItem) -> Bool {
        item.kind == .files || item.kind == .image
    }

    /// Text found in the item, folded by `fold`; "" if there is none. `complete` is false when a file could not be
    /// opened (moved, deleted, or access not granted yet), so the result should not be saved as final.
    static func extract(from item: ClipItem) -> (text: String, complete: Bool) {
        var parts: [String] = []
        var complete = true
        switch item.kind {
        case .files:
            for url in item.fileURLs.prefix(maxFiles) {
                do {
                    if let text = try text(inFile: url) { parts.append(text) }
                } catch {
                    complete = false
                }
                if parts.reduce(0, { $0 + $1.count }) >= maxLength { break }
            }
        case .image:
            if let rep = item.representations.first?.first(where: { UTType($0.type.rawValue)?.conforms(to: .image) == true }) {
                if UTType(rep.type.rawValue)?.conforms(to: .pdf) == true {
                    if let document = PDFDocument(data: rep.data) { parts.append(text(in: document)) }
                } else if let source = CGImageSourceCreateWithData(rep.data as CFData, nil), let image = cgImage(from: source) {
                    parts.append(recognizeText(in: image))
                }
            }
        case .text, .url, .other:
            break
        }
        return (fold(String(parts.joined(separator: "\n").prefix(maxLength))), complete)
    }

    /// OCR of the image in `imageData` (e.g. PNG), one line per line of text; "" if there is none.
    static func recognizeText(in imageData: Data) -> String {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil), let image = cgImage(from: source) else { return "" }
        return recognizeText(in: image)
    }

    /// Case- and diacritic-insensitive form that search compares with.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Throws when the file can't be opened.
    private static func text(inFile reference: URL) throws -> String? {
        // Pasteboard file URLs can be file reference URLs (file:///.file/id=…); symlinks are read as their target.
        let url = ((reference as NSURL).filePathURL ?? reference).resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= maxFileBytes else { return nil }
        // Opened first so a file that can't be read throws rather than looking like one without text.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let type = values.contentType ?? .data
        if type.conforms(to: .pdf) {
            return PDFDocument(url: url).map(text(in:))
        }
        if wordTypes.contains(where: type.conforms(to:)) {
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        }
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = cgImage(from: source) else { return nil }
            return recognizeText(in: image)
        }
        return try sniffedText(handle)
    }

    /// The file's text if its bytes are text, whatever its type or extension: UTF-8, UTF-16 with a byte order
    /// mark, or Windows-1252. Binary data is told apart by NUL bytes, invalid UTF-8 and control characters.
    private static func sniffedText(_ handle: FileHandle) throws -> String? {
        guard let data = try handle.read(upToCount: maxTextBytes), !data.isEmpty else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).flatMap(textOrNil)
        }
        guard !data.prefix(8192).contains(0) else { return nil }
        // A read cut off at `maxTextBytes` can end inside a UTF-8 sequence.
        let trims = data.count == maxTextBytes ? 0...3 : 0...0
        for trim in trims {
            if let text = String(data: data.dropLast(trim), encoding: .utf8) { return textOrNil(text) }
        }
        return String(data: data, encoding: .windowsCP1252).flatMap(textOrNil)
    }

    /// `text` unless more than 1% of its first 8k characters are control characters other than whitespace.
    private static func textOrNil(_ text: String) -> String? {
        let sample = text.unicodeScalars.prefix(8192)
        let controls = sample.filter { $0.properties.generalCategory == .control && !"\t\n\r\u{0C}".unicodeScalars.contains($0) }
        return controls.count * 100 <= sample.count ? text : nil
    }

    /// The PDF's text layer, or OCR of its first pages when it has none (a scan).
    private static func text(in document: PDFDocument) -> String {
        if let string = document.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return string }
        return (0..<min(document.pageCount, maxScannedPages)).compactMap { index -> String? in
            guard let page = document.page(at: index) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            // About 200 dpi, enough for OCR of body text.
            let scale = 200.0 / 72
            let image = page.thumbnail(of: NSSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(recognizeText(in:))
        }.joined(separator: "\n")
    }

    private static func cgImage(from source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxOCRPixels,
        ] as CFDictionary)
    }

    private static func recognizeText(in image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
