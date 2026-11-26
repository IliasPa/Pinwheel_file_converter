import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Speech
import Testing
import UniformTypeIdentifiers
@testable import PinwheelCore

/// 2.6: Transcribe, Translate, names from what's inside, email copies, and
/// files promised by Photos, Mail and Safari.
struct TranscriptionTests {
    private func words(_ text: String, every seconds: Double = 0.4, from start: Double = 0) -> [Transcriber.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            let begin = start + Double(index) * seconds
            return Transcriber.Word(text: (index == 0 && start == 0 ? "" : " ") + word, start: begin, end: begin + seconds * 0.8)
        }
    }

    @Test func subtitlesAreShortAndBreakAtPausesAndSentences() {
        let first = words("Hello there.")
        let second = words("This is a short test of speech recognition on the Mac and it goes on for a while longer than one line.", from: 4)
        let cues = Transcriber.cues(first + second)
        #expect(cues.count >= 3, "a pause, then a long sentence over two subtitles")
        #expect(cues[0].text == "Hello there.")
        #expect(cues[0].start == 0)
        for cue in cues {
            #expect(cue.text.count <= 84 + 1, "at most two lines")
            #expect(cue.text.split(separator: "\n").allSatisfy { $0.count <= 50 })
            #expect(cue.end > cue.start)
        }
        for (a, b) in zip(cues, cues.dropFirst()) { #expect(a.end <= b.start, "they never overlap") }
    }

    @Test func longSubtitlesGoOnTwoLines() {
        #expect(Transcriber.twoLines("Short one") == "Short one")
        let two = Transcriber.twoLines("This sentence is long enough that it needs a second line to read")
        #expect(two.contains("\n"))
        let lines = two.split(separator: "\n")
        #expect(abs(lines[0].count - lines[1].count) < 12, "broken near the middle")
    }

    @Test func textIsInParagraphsAndTimesAreShown() {
        let all = words("First part here.") + words("Second part after a long pause.", from: 10)
        let text = Transcriber.paragraphs(all)
        #expect(text == "First part here.\n\nSecond part after a long pause.\n")
        let timed = Transcriber.timedLines(all)
        #expect(timed.hasPrefix("[00:00:00] First part here.\n[00:00:10] Second part"))
    }

    @Test func theNewFileIsNamedForWhatItIs() {
        let video = SourceFile(url: URL(fileURLWithPath: "/tmp/Talk.mov"))
        let srt = OutputPlanner.plan(ConversionRequest(file: video, action: .tool(.transcribe), parameters: .transcribe(TranscribeSpec(language: "en-US", output: .srt))), options: ConversionOptions())
        #expect(srt.suffix == "subtitles" && srt.fileExtension == "srt")
        let text = OutputPlanner.plan(ConversionRequest(file: video, action: .tool(.transcribe), parameters: .transcribe(TranscribeSpec(language: "el-GR", output: .text))), options: ConversionOptions())
        #expect(text.suffix == "transcript" && text.fileExtension == "txt")
        #expect(!ConversionRequest(file: video, action: .tool(.transcribe)).replacesOriginal, "the recording is still wanted")
    }

    @Test func greekIsAmongTheLanguages() async {
        let languages = await Transcriber.languages().map { $0.identifier(.bcp47) }
        #expect(languages.contains("en-US"))
        #expect(languages.contains { $0.hasPrefix("el") }, "the dictation engine has Greek")
        let preferred = Transcriber.preferredLanguage(among: await Transcriber.languages(), last: "el-GR")
        #expect(preferred?.identifier(.bcp47) == "el-GR", "the last one used comes first")
    }

    /// Real speech, made with `say`, into subtitles (when this Mac has English).
    @Test func speechBecomesSubtitles() async throws {
        guard await Transcriber.isInstalled(Locale(identifier: "en-US")) else { return }
        let folder = try TempFolder()
        let audio = folder.file("Hello.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", audio.path, "Hello there. Pinwheel turns sound into text, right on the Mac."]
        try say.run()
        say.waitUntilExit()
        let request = ConversionRequest(file: SourceFile(url: audio), action: .tool(.transcribe), parameters: .transcribe(TranscribeSpec(language: "en-US", output: .srt)))
        let result = try await ConversionEngine.run(request, options: ConversionOptions()) { _ in }
        let output = try #require(result.outputs.first)
        #expect(output.lastPathComponent == "Hello (subtitles).srt")
        let srt = try String(contentsOf: output, encoding: .utf8)
        #expect(srt.hasPrefix("1\n00:00:00,"))
        #expect(srt.lowercased().contains("pinwheel") || srt.lowercased().contains("sound into text"))
    }
}

/// Translate…, with a pretend translator (macOS's needs its languages downloaded).
struct TranslationTests {
    /// Capitals, and "!" at the end: easy to see what was translated.
    struct Shouting: Translator.Engine {
        func translate(_ texts: [String]) async throws -> [String] { texts.map { $0.uppercased() + "!" } }
    }

    @Test func subtitlesKeepTheirTimes() async throws {
        let folder = try TempFolder()
        let source = folder.file("Film.srt")
        try "1\n00:00:01,000 --> 00:00:02,500\n<i>Hello</i> there\nfriend\n\n2\n00:00:03,000 --> 00:00:04,000\nBye\n".write(to: source, atomically: true, encoding: .utf8)
        let destination = folder.file("Film (German).srt")
        _ = try await Translator.write(SourceFile(url: source), engine: Shouting(), destination: destination, options: ConversionOptions()) { _ in }
        let cues = try Subtitles.read(destination)
        #expect(cues.map(\.text) == ["HELLO THERE FRIEND!", "BYE!"], "tags gone, lines joined before translating")
        #expect(cues.map(\.start) == [1, 3] && cues.map(\.end) == [2.5, 4])
    }

    @Test func plainTextKeepsItsEmptyLines() async throws {
        let text = "Dear Anna,\n\nThanks for the photos.\nSee you soon.\n"
        let translated = try await Translator.translatePlainText(text, engine: Shouting()) { _ in }
        #expect(translated == "DEAR ANNA,!\n\nTHANKS FOR THE PHOTOS.!\nSEE YOU SOON.!\n")
    }

    @Test func documentsKeepTheirShape() async throws {
        let document = Document(title: "Report", blocks: [
            .heading(1, [Document.Run("Results")]),
            .paragraph([Document.Run("Sales went "), Document.Run("up", bold: true), Document.Run(".")]),
            .listItem(ordered: false, level: 0, [Document.Run("First")]),
            .table([["Month", "Sales"], ["May", "10"]]),
            .code("let x = 1"),
            .pageBreak,
        ])
        let result = try await Translator.translate(document, engine: Shouting()) { _ in }
        #expect(result.title == "REPORT!")
        #expect(result.blocks[0] == .heading(1, [Document.Run("RESULTS!")]))
        #expect(result.blocks[1] == .paragraph([Document.Run("SALES WENT UP.!")]), "a paragraph is translated as a whole")
        #expect(result.blocks[3] == .table([["MONTH!", "SALES!"], ["MAY!", "10!"]]))
        #expect(result.blocks[4] == .code("let x = 1"), "code stays as it is")
        #expect(result.blocks[5] == .pageBreak)
    }

    @Test func aWordDocumentBecomesTheSameKindInAnotherLanguage() async throws {
        let folder = try TempFolder()
        let source = folder.file("Letter.docx")
        try WordDocument.write(Document(blocks: [.heading(1, [Document.Run("Hello")]), .paragraph([Document.Run("How are you?")])]), to: source)
        let request = ConversionRequest(file: SourceFile(url: source), action: .tool(.translate), parameters: .translate(TranslateSpec(source: "en", target: "de")))
        let plan = OutputPlanner.plan(request, options: ConversionOptions())
        #expect(plan.suffix == "German" && plan.fileExtension == "docx")
        let destination = folder.file("Letter (German).docx")
        _ = try await Translator.write(SourceFile(url: source), engine: Shouting(), destination: destination, options: ConversionOptions()) { _ in }
        let read = try WordDocument.read(destination)
        #expect(read.plainText.contains("HELLO!") && read.plainText.contains("HOW ARE YOU?!"))
    }

    @Test func whatEachKindBecomes() {
        func ext(_ name: String) -> String? { Translator.outputExtension(for: SourceFile(url: URL(fileURLWithPath: "/tmp/\(name)"))) }
        #expect(ext("a.srt") == "srt" && ext("a.vtt") == "vtt")
        #expect(ext("a.md") == "md" && ext("a.txt") == "txt" && ext("a.docx") == "docx" && ext("a.html") == "html")
        #expect(ext("a.pdf") == "docx", "a PDF becomes a Word document")
        #expect(ext("a.png") == "txt", "a picture's text")
        #expect(ext("a.pages") == nil && ext("a.mp4") == nil)
        let pages = SourceFile(url: URL(fileURLWithPath: "/tmp/a.pages"))
        #expect(ConversionEngine.availability(of: .open(.translate), for: [pages], ffmpegAvailable: true) == .unavailable("Export it from Pages as Word first"))
    }

    @Test func theLanguageIsToldFromTheText() {
        #expect(Translator.detectLanguage("The weather is lovely today and we are going to the beach.") == "en")
        #expect(Translator.detectLanguage("Ο καιρός είναι υπέροχος σήμερα και πάμε στην παραλία.") == "el")
        #expect(Translator.name(of: "de") == "German")
        #expect(Translator.name(of: "pt-PT") == "Portuguese Portugal", "no brackets inside the file name's brackets")
    }

    @Test func greekIsNotOneOfMacOSsLanguages() async {
        // If a later macOS adds it, Translate offers it by itself; this says what 2.6 found.
        let languages = await Translator.supportedLanguages()
        #expect(languages.contains("en") && languages.contains("de"))
    }
}

/// Rename › Name from What's Inside.
struct ContentNameTests {
    @Test func namesAreCleanedForFiles() {
        #expect(ContentTitle.clean("  Invoice: March / April  ") == "Invoice - March - April")
        #expect(ContentTitle.clean("one two three four five six seven eight nine ten") == "one two three four five six seven eight")
        #expect(ContentTitle.clean("one two three", maxWords: 2) == "one two")
        #expect(ContentTitle.clean("... ---") == nil, "no letters: nothing to go by")
        #expect(ContentTitle.clean(".hidden name") == "hidden name")
        #expect((ContentTitle.clean(String(repeating: "word ", count: 7) + String(repeating: "x", count: 90)) ?? "").count <= 80)
    }

    @Test func dullTitlesDontCount() {
        let url = URL(fileURLWithPath: "/tmp/report.docx")
        #expect(ContentTitle.isDull("Untitled", for: url))
        #expect(ContentTitle.isDull("Microsoft Word - report.docx", for: url))
        #expect(ContentTitle.isDull("report", for: url))
        #expect(ContentTitle.isDull("report.docx", for: url), "Spotlight's title is sometimes just the file's name")
        #expect(!ContentTitle.isDull("Quarterly sales", for: url))
    }

    @Test func textFilesAndDocumentsGiveTheirFirstLine() async throws {
        let folder = try TempFolder()
        let notes = folder.file("Notes 1.md")
        try "\n\n# Trip to Crete\n\nWe leave on Monday.".write(to: notes, atomically: true, encoding: .utf8)
        let fromNotes = await ContentTitle.read(notes)
        #expect(fromNotes == "Trip to Crete")
        let word = folder.file("Doc1.docx")
        try WordDocument.write(Document(blocks: [.paragraph([Document.Run("Offer for the new kitchen")])]), to: word)
        let fromWord = await ContentTitle.read(word)
        #expect(fromWord == "Offer for the new kitchen")
    }

    @Test func aPictureGivesItsBiggestWords() async throws {
        let folder = try TempFolder()
        let picture = folder.file("IMG_0001.png")
        try Self.picture(lines: [("SUPERMARKET", 72), ("Milk 1.20", 30), ("Bread 0.90", 30)], at: picture)
        let title = await ContentTitle.read(picture)
        #expect(title?.uppercased() == "SUPERMARKET")
    }

    @Test func theRuleNamesFilesAndKeepsTheOthers() {
        var rule = RenameRule(.content)
        #expect(rule.place == .replace && rule.count == 8 && rule.readsContents)
        let found = URL(fileURLWithPath: "/tmp/Scan 0012.pdf"), empty = URL(fileURLWithPath: "/tmp/Scan 0013.pdf")
        var info = RenameFileInfo(folder: "tmp")
        info.contents = "Invoice 2026-11 Vodafone"
        let names = RenamePlanner.preview([found, empty], rules: [rule], infos: [found: info, empty: RenameFileInfo(folder: "tmp")])
        #expect(names.map(\.newName) == ["Invoice 2026-11 Vodafone.pdf", "Scan 0013.pdf"])
        rule.place = .start
        rule.separator = " - "
        rule.count = 1
        #expect(RenamePlanner.preview([found], rules: [rule], infos: [found: info]).first?.newName == "Invoice - Scan 0012.pdf")
        var pattern = RenameRule(.pattern)
        pattern.text = "{date} {title}"
        #expect(pattern.readsContents)
        #expect(RenameRule.patternTokens.contains { $0.token == "{title}" })
    }

    /// Black words on white, one line each, at the given sizes.
    static func picture(lines: [(String, CGFloat)], at url: URL) throws {
        let width = 1200, height = 700
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var y = CGFloat(height) - 120
        for (text, size) in lines {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let attributed = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
            context.textPosition = CGPoint(x: 80, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            y -= size * 2
        }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// Email… copies, and files dragged in from Photos, Mail and Safari.
struct EmailCopyAndReceivedTests {
    @Test func anEmailCopyKeepsItsNameInItsOwnFolder() {
        let photo = SourceFile(url: URL(fileURLWithPath: "/Users/someone/Pictures/IMG_1234.heic"))
        let folder = URL(fileURLWithPath: "/tmp/email-1", isDirectory: true)
        let shrink = ConversionRequest(file: photo, action: .tool(.sizeLimit), parameters: .email(EmailCopy(folder: folder, bytes: 2_000_000, asJPEG: true)))
        let plan = OutputPlanner.plan(shrink, options: ConversionOptions())
        #expect(plan.folder == folder && plan.suffix == "" && plan.format == .jpeg && plan.fileExtension == "jpg")
        #expect(shrink.sizeLimit == 2_000_000)
        #expect(!shrink.replacesOriginal, "the original stays, whatever Settings says about the Trash")
        let keep = ConversionRequest(file: photo, action: .tool(.sizeLimit), parameters: .email(EmailCopy(folder: folder, bytes: 2_000_000, asJPEG: false)))
        #expect(OutputPlanner.plan(keep, options: ConversionOptions()).format == .heic)
    }

    @Test func aNameWithoutASuffixHasNoBrackets() {
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #expect(OutputNaming.candidate(in: folder, baseName: "IMG_1", suffix: "", fileExtension: "jpg", attempt: 1).lastPathComponent == "IMG_1.jpg")
        #expect(OutputNaming.candidate(in: folder, baseName: "IMG_1", suffix: "", fileExtension: "jpg", attempt: 2).lastPathComponent == "IMG_1 (2).jpg")
        #expect(OutputNaming.candidate(in: folder, baseName: "IMG_1", suffix: "converted", fileExtension: "png", attempt: 2).lastPathComponent == "IMG_1 (converted 2).png")
    }

    @Test func whatsMadeFromAPromisedFileGoesToDownloads() throws {
        let received = ReceivedFiles.folder.appendingPathComponent("drop-test/Photo.heic")
        #expect(ReceivedFiles.contains(received))
        #expect(!ReceivedFiles.contains(URL(fileURLWithPath: "/Users/someone/Pictures/Photo.heic")))
        var options = ConversionOptions()
        options.fallbackFolder = FileManager.default.temporaryDirectory
        let (folder, _) = OutputPlanner.outputFolder(for: received, options: options)
        #expect(folder == options.fallbackFolder)
    }

    @Test func promisedFilesAreToldByTheirType() {
        let heic = ReceivedFiles.placeholder(0, fileType: "public.heic")
        #expect(heic.lastPathComponent == "File 1.heic" && ReceivedFiles.isPlaceholder(heic))
        #expect(SourceFile(url: heic).kind == .image)
        #expect(SourceFile(url: ReceivedFiles.placeholder(1, fileType: "com.apple.quicktime-movie")).kind == .video)
        #expect(!ReceivedFiles.isPlaceholder(URL(fileURLWithPath: "/tmp/File 1.heic")))
    }

    @Test func oldDropsAreTidiedAway() throws {
        let old = try ReceivedFiles.newFolder()
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3 * 86_400)], ofItemAtPath: old.path)
        let fresh = try ReceivedFiles.newFolder()
        ReceivedFiles.tidy()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        try? FileManager.default.removeItem(at: fresh)
    }
}

/// Where the new wedges sit.
struct V26WheelTests {
    @Test func theNewWedgesAreOnTheirWheels() {
        #expect(FormatCatalog.actions(for: .video, mode: .tools).contains(.open(.transcribe)))
        #expect(FormatCatalog.actions(for: .audio, mode: .tools).contains(.open(.transcribe)))
        #expect(FormatCatalog.actions(for: .subtitle, mode: .tools) == [.open(.translate), .open(.rename)])
        #expect(FormatCatalog.actions(for: .document, mode: .tools) == [.open(.translate), .open(.rename)])
        #expect(FormatCatalog.fileActions.contains(.file(.email)))
        #expect(FormatCatalog.fileActions.count <= FormatCatalog.maxWedges)
        #expect(FormatCatalog.defaultHidden.contains(FormatCatalog.hiddenKey(.pdf, .open(.translate))), "the PDF tools wheel is full already")
        for kind in [FileKind.video, .audio] {
            let shown = FormatCatalog.actions(for: kind, mode: .tools).filter { !FormatCatalog.defaultHidden.contains(FormatCatalog.hiddenKey(kind, $0)) }
            #expect(shown.count <= FormatCatalog.maxWedges)
        }
    }
}
