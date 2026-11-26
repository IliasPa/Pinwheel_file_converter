import CoreGraphics
import Foundation
import PDFKit

/// A name from what's inside a file, for Rename's "Name from What's
/// Inside": a document's or song's title, a PDF's first line, the biggest
/// words in a picture (a receipt's shop, a slide's heading).
public enum ContentTitle {
    /// The words, cleaned up for a file name, or nil when there's nothing to go by.
    public static func read(_ url: URL, recognition: TextRecognition = TextRecognition()) async -> String? {
        let kind = FileKind.of(url)
        if let title = spotlightTitle(url), let clean = clean(title), !isDull(clean, for: url) {
            // A title set on purpose wins (PDFs, documents, songs, videos).
            if kind != .image { return clean }
        }
        switch kind {
        case .pdf:
            if let document = PDFDocument(url: url) {
                if let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String,
                   let clean = clean(title), !isDull(clean, for: url) {
                    return clean
                }
                for index in 0..<min(document.pageCount, 2) {
                    if let text = document.page(at: index)?.string, let line = firstLine(text) { return line }
                }
                // A scan: its first page, read with text recognition.
                if let image = firstPagePicture(document), let text = try? await TextRecognizer.recognizePicture(image, settings: recognition) {
                    return biggestLine(text) ?? firstLine(text.string)
                }
            }
            return nil
        case .image:
            guard let image = try? TextExtractor.picture(url),
                  let text = try? await TextRecognizer.recognizePicture(image, settings: recognition) else { return nil }
            return biggestLine(text)
        case .document:
            guard let document = try? DocumentConverter.read(url) else { return nil }
            if let title = document.title, let clean = clean(title), !isDull(clean, for: url) { return clean }
            for block in document.blocks {
                switch block {
                case .heading(_, let runs), .paragraph(let runs), .quote(let runs), .listItem(_, _, let runs):
                    if let line = firstLine(runs.map(\.text).joined()) { return line }
                default:
                    continue
                }
            }
            return nil
        case .subtitle:
            return (try? Subtitles.read(url)).flatMap { cues in cues.lazy.compactMap { firstLine(Translator.plain(cueText: $0.text)) }.first }
        default:
            return nil
        }
    }

    /// What Spotlight knows the file is called (set by its app or its tags).
    static func spotlightTitle(_ url: URL) -> String? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemTitle) as? String
    }

    /// Titles that say nothing: "Untitled", "Microsoft Word - report.docx",
    /// or the file's own name.
    static func isDull(_ title: String, for url: URL) -> Bool {
        let lower = title.lowercased()
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let dull = ["untitled", "document", "title", "slide 1", "presentation", "microsoft word", "powerpoint presentation", "pdf"]
        let ext = url.pathExtension.lowercased()
        // Spotlight often says a file is called what its name says ("Notes 1.md").
        return dull.contains(where: { lower == $0 || lower.hasPrefix("microsoft word -") || lower.hasPrefix("untitled ") })
            || lower == name || lower == url.lastPathComponent.lowercased() || (!ext.isEmpty && lower.hasSuffix("." + ext))
            || lower.hasSuffix(".doc") || lower.hasSuffix(".docx") || lower.hasSuffix(".pdf")
    }

    /// The first line with real words in it.
    static func firstLine(_ text: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let stripped = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#>*-•· \t"))
            if stripped.filter(\.isLetter).count >= 3, let clean = clean(stripped) { return clean }
        }
        return nil
    }

    /// The line in the biggest letters, nearer the top when two are alike:
    /// a picture's heading, a receipt's shop.
    static func biggestLine(_ text: RecognizedText) -> String? {
        let candidates = text.lines.filter { $0.text.filter(\.isLetter).count >= 3 }
        func height(_ line: RecognizedLine) -> CGFloat {
            let heights = line.words.map(\.box.height).sorted()
            return heights.isEmpty ? 0 : heights[heights.count / 2]
        }
        func top(_ line: RecognizedLine) -> CGFloat { line.words.map(\.box.minY).min() ?? 0 }
        let best = candidates.max { a, b in
            let (ha, hb) = (height(a), height(b))
            if abs(ha - hb) > max(ha, hb) * 0.1 { return ha < hb }
            return top(a) > top(b)  // the same size: the higher one
        }
        return best.flatMap { clean($0.text) }
    }

    /// Fit for a file name: one line, no slashes or colons, at most
    /// `maxWords` words and 80 characters.
    public static func clean(_ text: String, maxWords: Int = 8) -> String? {
        var words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        if words.count > maxWords { words = Array(words.prefix(maxWords)) }
        var result = words.joined(separator: " ")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;-–—_|"))
        if result.count > 80 {
            result = String(result.prefix(80))
            if let space = result.lastIndex(of: " ") { result = String(result[..<space]) }
        }
        while result.hasPrefix(".") { result.removeFirst() }
        return result.filter(\.isLetter).isEmpty ? nil : result
    }

    private static func firstPagePicture(_ document: PDFDocument) -> CGImage? {
        guard let page = document.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        let scale = 2.0
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}
