import Foundation
import NaturalLanguage
import PDFKit
import Translation

/// What "Translate…" makes: the same file in another language.
public struct TranslateSpec: Codable, Sendable, Equatable, Hashable {
    /// The file's language ("en"), or nil to tell it from the text.
    public var source: String?
    /// The language to translate into ("de", "pt-PT").
    public var target: String

    public init(source: String? = nil, target: String) {
        self.source = source
        self.target = target
    }

    /// "German": goes in the new file's name.
    public var targetName: String { Translator.name(of: target) }
}

/// Translates on the Mac, with macOS's own translation (the Translate
/// app's): nothing is sent anywhere. Languages are downloaded once, from
/// the Translate window (macOS asks there); jobs use what's on the Mac.
public enum Translator {
    /// Turns texts into another language, in order, one for one.
    protocol Engine: Sendable {
        func translate(_ texts: [String]) async throws -> [String]
    }

    /// The kinds of file it can translate, and what each becomes.
    public static func outputExtension(for file: SourceFile) -> String? {
        let ext = file.url.pathExtension.lowercased()
        switch file.kind {
        case .subtitle: return ext
        case .document:
            switch ext {
            case "docx", "docm", "dotx": return "docx"
            case "md", "markdown", "mdown": return "md"
            case "txt", "text": return "txt"
            case "html", "htm", "xhtml": return "html"
            case "rtf", "rtfd": return "rtf"
            case "odt": return "odt"
            case "epub": return "epub"
            case "doc": return "docx"
            default: return nil  // Pages: export it as Word first
            }
        case .pdf: return "docx"
        case .image: return "txt"
        default: return nil
        }
    }

    /// Whether macOS can translate between two languages on this Mac.
    public enum Status: Sendable, Equatable {
        case installed
        /// It can, once the languages are downloaded.
        case needsDownload
        case unsupported
    }

    /// The languages macOS translates, as "en", "pt-PT".
    public static func supportedLanguages() async -> [String] {
        var seen = Set<String>()
        return await LanguageAvailability().supportedLanguages.map(\.minimalIdentifier).filter { seen.insert($0).inserted }
    }

    public static func status(from source: String, to target: String) async -> Status {
        switch await LanguageAvailability().status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target)) {
        case .installed: .installed
        case .supported: .needsDownload
        case .unsupported: .unsupported
        @unknown default: .unsupported
        }
    }

    /// "German", "Portuguese Portugal".
    public static func name(of language: String) -> String {
        let english = Locale(identifier: "en")
        let name = english.localizedString(forIdentifier: language) ?? language
        return name.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The language most of the text is in, if it can be told.
    public static func detectLanguage(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(5000)))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }

    /// A taste of the file's words, to tell its language before translating.
    public static func sample(_ file: SourceFile, recognition: TextRecognition = TextRecognition()) async -> String {
        do {
            switch file.kind {
            case .subtitle:
                return try Subtitles.read(file.url).prefix(60).map(\.text).joined(separator: " ")
            case .document:
                return String(try DocumentConverter.read(file.url).plainText.prefix(5000))
            case .pdf:
                let document = try PDFConverter.open(file.url)
                return (0..<min(document.pageCount, 3)).compactMap { document.page(at: $0)?.string }.joined(separator: " ")
            case .image:
                let image = try TextExtractor.picture(file.url)
                return try await TextRecognizer.recognizePicture(image, settings: recognition).string
            default:
                return ""
            }
        } catch {
            return ""
        }
    }

    // MARK: - Jobs

    /// Translates `file` into `destination` with macOS's translation.
    static func write(
        _ file: SourceFile, spec: TranslateSpec, destination: URL, options: ConversionOptions,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String? {
        progress(0.02)
        var source = spec.source
        if source == nil {
            source = detectLanguage(await sample(file, recognition: options.textRecognition))
        }
        guard let source else {
            throw ConversionError.failed("Couldn't tell what language \(file.url.lastPathComponent) is in: choose it in the Translate window.")
        }
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: spec.target)
        guard from.languageCode != to.languageCode || from.region != to.region else {
            throw NothingToDo(reason: "\(file.url.lastPathComponent) is already in \(name(of: spec.target)), so nothing was saved.")
        }
        let engine = try await MacEngine(from: from, to: to)
        return try await write(file, engine: engine, destination: destination, options: options, progress: progress)
    }

    /// The same, with any engine (tests use a pretend one).
    static func write(
        _ file: SourceFile, engine: any Engine, destination: URL, options: ConversionOptions,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String? {
        var note: String?
        switch file.kind {
        case .subtitle:
            var cues = try Subtitles.read(file.url)
            guard !cues.isEmpty else { throw NothingToDo(reason: "No subtitles were found, so nothing was saved.") }
            let texts = cues.map { plain(cueText: $0.text) }
            let translated = try await translate(texts, engine: engine, progress: progress)
            for index in cues.indices { cues[index].text = Transcriber.twoLines(translated[index]) }
            let text = destination.pathExtension.lowercased() == "vtt" ? Subtitles.vtt(cues) : Subtitles.srt(cues)
            try save(text, to: destination)
        case .document:
            let ext = file.url.pathExtension.lowercased()
            if ext == "txt" || ext == "text" {
                let text = try TextFile.read(file.url)
                try save(try await translatePlainText(text, engine: engine, progress: progress), to: destination)
            } else {
                let document = try DocumentConverter.read(file.url)
                let translated = try await translate(document, engine: engine, progress: progress)
                try await writeDocument(translated, like: destination)
            }
        case .pdf:
            let (read, scanned) = try await PDFStructure.document(file.url, recognition: options.textRecognition) { progress($0 * 0.3) }
            guard !read.isEmpty else { throw NothingToDo(reason: "No text was found, so nothing was saved.") }
            let translated = try await translate(read, engine: engine) { progress(0.3 + $0 * 0.7) }
            try await writeDocument(translated, like: destination)
            if scanned > 0 { note = scanned == 1 ? "1 scanned page was read with text recognition." : "\(scanned) scanned pages were read with text recognition." }
        case .image:
            let image = try await Blocking.run { _ in try TextExtractor.picture(file.url) }
            progress(0.1)
            let text = try await TextRecognizer.recognizePicture(image, settings: options.textRecognition).string
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NothingToDo(reason: "No text was found in the picture, so nothing was saved.")
            }
            try save(try await translatePlainText(text, engine: engine) { progress(0.1 + $0 * 0.9) }, to: destination)
        default:
            throw ConversionError.unsupported("Translating \(file.url.lastPathComponent)")
        }
        progress(1)
        return note
    }

    private static func writeDocument(_ document: Document, like destination: URL) async throws {
        guard let format = OutputFormat.matching(destination) else { throw ConversionError.unsupported(destination.lastPathComponent) }
        try await DocumentConverter.write(document, as: format, to: destination)
    }

    private static func save(_ text: String, to destination: URL) throws {
        do {
            try Data(text.utf8).write(to: destination, options: .withoutOverwriting)
        } catch {
            throw ConversionError.cannotWrite(destination.lastPathComponent)
        }
    }

    /// A subtitle's words without its tags, on one line.
    static func plain(cueText: String) -> String {
        cueText.replacing(/<[^>]+>/, with: "").replacing(/\{\\[^}]*\}/, with: "")
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Plain text, line by line; empty lines stay where they were.
    static func translatePlainText(_ text: String, engine: any Engine, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let lines = text.components(separatedBy: "\n")
        let wanted = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        let translated = try await translate(wanted.map { lines[$0] }, engine: engine, progress: progress)
        var result = lines
        for (index, line) in zip(wanted, translated) { result[index] = line }
        return result.joined(separator: "\n")
    }

    /// Every piece of text in the document; pictures, code and the layout
    /// stay as they were. A paragraph is translated as a whole (so the
    /// sentence comes out right), in the look of its first words.
    static func translate(_ document: Document, engine: any Engine, progress: @escaping @Sendable (Double) -> Void) async throws -> Document {
        var texts: [String] = []
        if let title = document.title { texts.append(title) }
        for block in document.blocks {
            switch block {
            case .heading(_, let runs), .paragraph(let runs), .listItem(_, _, let runs), .quote(let runs):
                texts.append(runs.map(\.text).joined())
            case .table(let rows):
                texts += rows.flatMap { $0 }
            case .code, .image, .pageBreak, .rule, .columns:
                break
            }
        }
        let wanted = texts.indices.filter { !texts[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let done = try await translate(wanted.map { texts[$0] }, engine: engine, progress: progress)
        var translated = texts
        for (index, text) in zip(wanted, done) { translated[index] = text }

        var next = 0
        func take() -> String {
            defer { next += 1 }
            return translated[next]
        }
        func runs(_ old: [Document.Run]) -> [Document.Run] {
            var run = old.first ?? Document.Run("")
            run.text = take()
            if old.contains(where: { $0.link != nil }), let link = old.first(where: { $0.link != nil })?.link, old.count == 1 {
                run.link = link
            } else if old.count > 1 {
                run.link = nil
            }
            return [run]
        }
        var result = document
        if document.title != nil { result.title = take() }
        result.blocks = document.blocks.map { block in
            switch block {
            case .heading(let level, let old): .heading(level, runs(old))
            case .paragraph(let old): .paragraph(runs(old))
            case .listItem(let ordered, let level, let old): .listItem(ordered: ordered, level: level, runs(old))
            case .quote(let old): .quote(runs(old))
            case .table(let rows): .table(rows.map { $0.map { _ in take() } })
            case .code, .image, .pageBreak, .rule, .columns: block
            }
        }
        return result
    }

    /// Texts translated a batch at a time (macOS's translation is quicker
    /// with many at once), with the progress between batches.
    static func translate(_ texts: [String], engine: any Engine, progress: @escaping @Sendable (Double) -> Void) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        var result: [String] = []
        result.reserveCapacity(texts.count)
        let size = 40
        for start in stride(from: 0, to: texts.count, by: size) {
            try Task.checkCancellation()
            let batch = Array(texts[start..<min(start + size, texts.count)])
            let translated = try await engine.translate(batch)
            guard translated.count == batch.count else { throw ConversionError.failed("The translation came back incomplete.") }
            result += translated
            progress(Double(result.count) / Double(texts.count))
        }
        return result
    }

    /// macOS's translation, with languages already on the Mac.
    struct MacEngine: Engine, @unchecked Sendable {
        let session: TranslationSession
        let from: Locale.Language
        let to: Locale.Language

        init(from: Locale.Language, to: Locale.Language) async throws {
            let status = await LanguageAvailability().status(from: from, to: to)
            let names = "\(Translator.name(of: from.minimalIdentifier)) to \(Translator.name(of: to.minimalIdentifier))"
            switch status {
            case .unsupported:
                throw ConversionError.failed("macOS can't translate \(names).")
            case .supported:
                throw ConversionError.failed("The languages for \(names) aren't on this Mac yet: use Translate… on the wheel once, and macOS downloads them.")
            case .installed:
                break
            @unknown default:
                break
            }
            self.from = from
            self.to = to
            session = TranslationSession(installedSource: from, target: to)
        }

        func translate(_ texts: [String]) async throws -> [String] {
            let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
            let responses = try await session.translations(from: requests)
            var byIndex: [Int: String] = [:]
            for response in responses {
                if let id = response.clientIdentifier, let index = Int(id) { byIndex[index] = response.targetText }
            }
            return texts.indices.map { byIndex[$0] ?? texts[$0] }
        }
    }
}
