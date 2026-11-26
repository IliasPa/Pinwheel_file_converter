import AVFoundation
import Foundation
import Speech

/// What "Transcribe…" makes: the words said in a recording, as text or as
/// subtitles with their times.
public struct TranscribeSpec: Codable, Sendable, Equatable, Hashable {
    public enum Output: String, Codable, Sendable, CaseIterable {
        case text, textWithTimes, srt, vtt

        public var title: String {
            switch self {
            case .text: "Text"
            case .textWithTimes: "Text with times"
            case .srt: "Subtitles (SRT)"
            case .vtt: "Subtitles (WebVTT)"
            }
        }

        public var detail: String {
            switch self {
            case .text: "The words, in paragraphs, as a .txt file"
            case .textWithTimes: "Each sentence with the time it's said: [00:01:05]"
            case .srt: "For most video players, and to add to a video"
            case .vtt: "For websites and YouTube"
            }
        }

        public var fileExtension: String {
            switch self {
            case .text, .textWithTimes: "txt"
            case .srt: "srt"
            case .vtt: "vtt"
            }
        }

        var isSubtitles: Bool { self == .srt || self == .vtt }
    }

    /// The language spoken, as "en-US".
    public var language: String
    public var output: Output

    public init(language: String, output: Output = .srt) {
        self.language = language
        self.output = output
    }
}

/// Speech into text on the Mac, with macOS's own speech recognition. The
/// newer engine (`SpeechTranscriber`) is used where it knows the language;
/// the dictation engine covers the rest (Greek among them). A language's
/// model is downloaded once, the first time it's needed.
public enum Transcriber {
    /// One word (or a few) and when it's said, in seconds from the start.
    struct Word: Sendable, Equatable {
        var text: String
        var start: Double
        var end: Double
    }

    /// The languages this Mac can transcribe, by name.
    public static func languages() async -> [Locale] {
        var seen = Set<String>()
        var all: [Locale] = []
        for locale in await SpeechTranscriber.supportedLocales + DictationTranscriber.supportedLocales {
            let id = locale.identifier(.bcp47)
            if seen.insert(id).inserted { all.append(locale) }
        }
        let english = Locale(identifier: "en")
        return all.sorted { name(of: $0, in: english).localizedStandardCompare(name(of: $1, in: english)) == .orderedAscending }
    }

    /// "English (United States)".
    public static func name(of locale: Locale, in display: Locale = Locale(identifier: "en")) -> String {
        display.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// The language to offer first: the one last used, else the Mac's own
    /// (when it can be transcribed), else US English.
    public static func preferredLanguage(among languages: [Locale], last: String?) -> Locale? {
        let ids = languages.map { $0.identifier(.bcp47) }
        if let last, let index = ids.firstIndex(of: last) { return languages[index] }
        for preferred in Locale.preferredLanguages {
            if let index = ids.firstIndex(of: preferred) { return languages[index] }
            let code = Locale(identifier: preferred).language.languageCode?.identifier
            if let index = languages.firstIndex(where: { $0.language.languageCode?.identifier == code }) { return languages[index] }
        }
        return ids.firstIndex(of: "en-US").map { languages[$0] } ?? languages.first
    }

    /// Whether the language's model is already on the Mac.
    public static func isInstalled(_ locale: Locale) async -> Bool {
        let installed = await SpeechTranscriber.installedLocales + DictationTranscriber.installedLocales
        let id = locale.identifier(.bcp47)
        return installed.contains { $0.identifier(.bcp47) == id }
    }

    /// Downloads the language's model, if it isn't on the Mac yet.
    public static func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let module = await module(for: locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module.speechModule]) else { return }
        let watch = Task {
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watch.cancel() }
        try await request.downloadAndInstall()
        progress(1)
    }

    /// The engine for a language, and how to read what it hears.
    private struct Module: @unchecked Sendable {
        let speechModule: any SpeechModule
        let words: () -> AsyncThrowingStream<[Word], Error>
    }

    private static func module(for locale: Locale) async -> Module {
        if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let transcriber = SpeechTranscriber(
                locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
            )
            return Module(speechModule: transcriber) {
                AsyncThrowingStream { continuation in
                    let task = Task {
                        do {
                            for try await result in transcriber.results { continuation.yield(words(in: result.text)) }
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            }
        }
        let dictation = DictationTranscriber(
            locale: await DictationTranscriber.supportedLocale(equivalentTo: locale) ?? locale,
            contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        return Module(speechModule: dictation) {
            AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await result in dictation.results { continuation.yield(words(in: result.text)) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// The pieces of a result, each with its time.
    private static func words(in text: AttributedString) -> [Word] {
        var words: [Word] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            guard let range = run.audioTimeRange else {
                // No time of its own (punctuation, mostly): it goes with the word before.
                if !words.isEmpty { words[words.count - 1].text += piece } else if !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                    words.append(Word(text: piece, start: 0, end: 0))
                }
                continue
            }
            words.append(Word(text: piece, start: range.start.seconds, end: range.end.seconds))
        }
        return words
    }

    /// Everything said in the file, word by word.
    static func transcribe(
        _ audio: URL, locale: Locale, duration: Double?, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [Word] {
        let modern = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        let dictation = await DictationTranscriber.supportedLocale(equivalentTo: locale)
        guard modern != nil || dictation != nil else {
            throw ConversionError.failed("macOS can't transcribe \(name(of: locale)).")
        }
        let module = await module(for: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module.speechModule]) {
            try await request.downloadAndInstall()
        }
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: audio)
        } catch {
            throw ConversionError.failed("macOS can't read the sound in \(audio.lastPathComponent).")
        }
        let length = duration ?? Double(file.length) / max(file.processingFormat.sampleRate, 1)
        let analyzer = SpeechAnalyzer(modules: [module.speechModule])
        let stream = module.words()
        let collect = Task {
            var all: [Word] = []
            for try await words in stream {
                all += words
                if let last = words.last, length > 0 { progress(min(0.05 + 0.9 * last.end / length, 0.95)) }
            }
            return all
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collect.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await withTaskCancellationHandler {
            try await collect.value
        } onCancel: {
            collect.cancel()
        }
    }

    // MARK: - Writing it out

    /// Transcribes `file` and writes what `spec` asks for to `destination`.
    static func write(
        _ file: SourceFile, spec: TranscribeSpec, destination: URL, options: ConversionOptions,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String? {
        progress(0.02)
        // macOS reads the sound of most files itself; the rest go through ffmpeg first.
        var audio = file.url
        var temporary: URL?
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        if file.needsFFmpegToRead {
            guard let ffmpeg = options.ffmpegURL else { throw ConversionError.needsFFmpeg }
            let wav = FileManager.default.temporaryDirectory.appendingPathComponent("pinwheel-\(UUID().uuidString).wav")
            try await FFmpeg.convert(
                ffmpeg: ffmpeg, input: file.url, output: wav, arguments: ["-vn", "-ac", "1", "-ar", "16000"], duration: nil,
                progress: { progress($0 * 0.05) }
            )
            temporary = wav
            audio = wav
        }
        let locale = Locale(identifier: spec.language)
        let words = try await transcribe(audio, locale: locale, duration: await MediaLength.of(file.url, ffmpeg: options.ffmpegURL), progress: progress)
        guard words.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NothingToDo(reason: "No speech was heard in \(file.url.lastPathComponent) (in \(name(of: locale))), so nothing was saved.")
        }
        let text: String = switch spec.output {
        case .text: paragraphs(words)
        case .textWithTimes: timedLines(words)
        case .srt: Subtitles.srt(cues(words))
        case .vtt: Subtitles.vtt(cues(words))
        }
        do {
            try Data(text.utf8).write(to: destination, options: .withoutOverwriting)
        } catch {
            throw ConversionError.cannotWrite(destination.lastPathComponent)
        }
        progress(1)
        return spec.output.isSubtitles ? "\(cues(words).count) subtitles, in \(name(of: locale))." : nil
    }

    /// Subtitles of at most two lines and a few seconds each, broken where
    /// the speaker pauses or a sentence ends.
    static func cues(_ words: [Word], maxCharacters: Int = 84, maxSeconds: Double = 6) -> [Subtitles.Cue] {
        var cues: [Subtitles.Cue] = []
        var current: [Word] = []

        func close() {
            let text = current.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = current.first, let last = current.last, !text.isEmpty {
                // At least a second on screen, but never over the next one.
                cues.append(Subtitles.Cue(start: first.start, end: max(last.end, first.start + 1), text: twoLines(text)))
            }
            current.removeAll()
        }

        for word in words {
            if let last = current.last, let first = current.first {
                let length = current.map(\.text).joined().count + word.text.count
                let pause = word.start - last.end
                let sentenceEnded = last.text.trimmingCharacters(in: .whitespaces).last.map { ".?!;…".contains($0) } ?? false
                if length > maxCharacters || word.end - first.start > maxSeconds || pause > 1.2
                    || (sentenceEnded && length > maxCharacters / 3) {
                    close()
                }
            }
            current.append(word)
        }
        close()
        // A subtitle ends before the next one starts.
        for index in cues.indices.dropLast() where cues[index].end > cues[index + 1].start {
            cues[index].end = max(cues[index].start + 0.3, cues[index + 1].start - 0.05)
        }
        return cues
    }

    /// Long subtitles in two lines, broken at the space nearest the middle.
    static func twoLines(_ text: String, longest: Int = 42) -> String {
        guard text.count > longest else { return text }
        let middle = text.count / 2
        let spaces = text.indices.filter { text[$0] == " " }
        guard let split = spaces.min(by: { abs(text.distance(from: text.startIndex, to: $0) - middle) < abs(text.distance(from: text.startIndex, to: $1) - middle) }) else {
            return text
        }
        return text[..<split].trimmingCharacters(in: .whitespaces) + "\n" + text[text.index(after: split)...].trimmingCharacters(in: .whitespaces)
    }

    /// The words as running text, a new paragraph after a long pause.
    static func paragraphs(_ words: [Word]) -> String {
        var paragraphs: [String] = []
        var current = ""
        var lastEnd: Double?
        for word in words {
            if let lastEnd, word.start - lastEnd > 2.5, !current.isEmpty {
                paragraphs.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
            current += word.text
            lastEnd = word.end
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { paragraphs.append(current.trimmingCharacters(in: .whitespaces)) }
        return paragraphs.joined(separator: "\n\n") + "\n"
    }

    /// A line for each subtitle-sized piece, with when it's said: "[00:01:05] …".
    static func timedLines(_ words: [Word]) -> String {
        cues(words).map { cue in
            "[\(Subtitles.timestamp(cue.start, separator: ".").prefix(8))] \(cue.text.replacingOccurrences(of: "\n", with: " "))"
        }.joined(separator: "\n") + "\n"
    }
}
