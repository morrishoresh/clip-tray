import AppKit
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Text inside an item's documents and images, for search: PDF text (OCR for scanned pages), Word and other
/// rich-text documents, plain-text files, and OCR of images. Slow; run off the main thread.
enum ContentText {
    /// Longest text kept per item, so searching stays fast.
    private static let maxLength = 100_000
    private static let maxFiles = 20
    private static let maxFileBytes = 100 * 1024 * 1024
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

    /// Text found in the item, folded by `fold`; "" if there is none.
    static func extract(from item: ClipItem) -> String {
        var parts: [String] = []
        switch item.kind {
        case .files:
            for url in item.fileURLs.prefix(maxFiles) {
                if let text = text(inFile: url) { parts.append(text) }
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
        return fold(String(parts.joined(separator: "\n").prefix(maxLength)))
    }

    /// Case- and diacritic-insensitive form that search compares with.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func text(inFile url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) <= maxFileBytes, let type = values.contentType
        else { return nil }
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
        if type.conforms(to: .plainText) {
            var encoding = String.Encoding.utf8
            return try? String(contentsOf: url, usedEncoding: &encoding)
        }
        return nil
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
