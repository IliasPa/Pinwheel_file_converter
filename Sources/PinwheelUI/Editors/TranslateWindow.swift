import AppKit
import Observation
import SwiftUI
import Translation
import PinwheelCore

/// "Translate…": from which language into which. macOS translates on the
/// Mac; a language it hasn't got yet is downloaded here (macOS asks first).
@Observable
final class TranslateModel {
    let files: [SourceFile]
    /// The languages macOS translates, as "en", "pt-PT".
    private(set) var languages: [String] = []
    /// "" for "tell from the text".
    var source = "" {
        didSet { Task { await checkStatus() } }
    }
    var target = "" {
        didSet { Task { await checkStatus() } }
    }
    /// What the text seems to be in.
    private(set) var detected: String?
    private(set) var status: Translator.Status?
    /// Asks macOS to get the languages ready (the window's translation task).
    var preparing: TranslationSession.Configuration?
    private(set) var error: String?
    /// Still finding the languages and reading the files.
    private(set) var isLoading = true

    var onSave: ((TranslateSpec) -> Void)?
    var onClose: (() -> Void)?
    private let recognition: TextRecognition

    init(files: [SourceFile], last: TranslateSpec?, recognition: TextRecognition) {
        self.files = files
        self.recognition = recognition
        source = last?.source ?? ""
        target = last?.target ?? ""
        Task { await load(last: last) }
    }

    private func load(last: TranslateSpec?) async {
        languages = await Translator.supportedLanguages()
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
        // What the files are in, from a taste of the first few.
        var sample = ""
        for file in files.prefix(3) { sample += await Translator.sample(file, recognition: recognition) + "\n" }
        detected = Translator.detectLanguage(sample).flatMap { found in
            languages.first { Locale.Language(identifier: $0).languageCode == Locale.Language(identifier: found).languageCode }
        }
        if target.isEmpty || !languages.contains(target) {
            target = preferredTarget()
        }
        await checkStatus()
        isLoading = false
    }

    /// The Mac's language, unless that's what the files are in (then English).
    private func preferredTarget() -> String {
        let code = { (id: String) in Locale.Language(identifier: id).languageCode }
        for preferred in Locale.preferredLanguages {
            if let match = languages.first(where: { code($0) == code(preferred) }), code(match) != detected.flatMap(code) { return match }
        }
        return languages.first { $0 == "en" && code($0) != detected.flatMap(code) } ?? languages.first { code($0) != detected.flatMap(code) } ?? ""
    }

    /// The language translated from: the one chosen, or the one detected.
    var from: String? { source.isEmpty ? detected : source }

    private func checkStatus() async {
        guard let from, !target.isEmpty else {
            status = nil
            return
        }
        let (chosenFrom, chosenTarget) = (from, target)
        let found = await Translator.status(from: chosenFrom, to: chosenTarget)
        if chosenFrom == self.from, chosenTarget == target { status = found }
    }

    func name(of id: String) -> String { Translator.name(of: id) }

    var sameLanguage: Bool {
        guard let from else { return false }
        return Locale.Language(identifier: from).languageCode == Locale.Language(identifier: target).languageCode
    }

    var canSave: Bool { !isLoading && from != nil && !target.isEmpty && !sameLanguage && status != .unsupported && preparing == nil }

    var explanation: String {
        if isLoading { return "Reading the text…" }
        if from == nil { return "The language couldn't be told from the text: choose it above." }
        if sameLanguage { return "Choose a language other than the one it's in." }
        switch status {
        case .unsupported?: return "macOS can't translate \(name(of: from ?? "")) into \(name(of: target)). Greek, for one, isn't among its languages yet."
        case .needsDownload?: return "macOS downloads \(name(of: from ?? "")) and \(name(of: target)) once, the first time (it asks first)."
        default: return "Translated on this Mac by macOS (the Translate app's languages): nothing is uploaded."
        }
    }

    func save() {
        guard canSave, let from else { return }
        error = nil
        // macOS gets the languages ready (downloading them if needed), then the jobs start.
        preparing = TranslationSession.Configuration(source: Locale.Language(identifier: from), target: Locale.Language(identifier: target))
    }

    /// Runs in the window's translation task.
    func prepare(_ session: TranslationSession) async {
        do {
            try await prepareLanguages(SessionBox(session: session))
            preparing = nil
            onSave?(TranslateSpec(source: source.isEmpty ? from : source, target: target))
            onClose?()
        } catch {
            preparing = nil
            self.error = "macOS couldn't get the languages ready: \(error.localizedDescription)"
            await checkStatus()
        }
    }
}

/// macOS's translation session, handed from the window's task to where
/// it's used (it's only ever used by one task at a time).
nonisolated private struct SessionBox: @unchecked Sendable {
    let session: TranslationSession
}

/// Downloads the languages if needed (macOS asks first, in the window).
private nonisolated func prepareLanguages(_ box: SessionBox) async throws {
    try await box.session.prepareTranslation()
}

struct TranslateView: View {
    @Bindable var model: TranslateModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(model.files.count == 1 ? "Translate “\(model.files[0].url.lastPathComponent)”" : "Translate \(model.files.count) Files")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: ToolAction.translate.symbolName).foregroundStyle(Brand.blue)
            }
            Form {
                Picker("From", selection: $model.source) {
                    Text(model.detected.map { "\(model.name(of: $0)) (as the text seems)" } ?? "Tell from the text").tag("")
                    Divider()
                    ForEach(model.languages, id: \.self) { Text(model.name(of: $0)).tag($0) }
                }
                Picker("Into", selection: $model.target) {
                    if model.languages.isEmpty { Text("Loading…").tag(model.target) }
                    ForEach(model.languages, id: \.self) { Text(model.name(of: $0)).tag($0) }
                }
            }
            .formStyle(.columns)
            Group {
                if model.preparing != nil {
                    ProgressView { Text("Getting the languages ready…") }.controlSize(.small)
                } else if let error = model.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(model.explanation).foregroundStyle(model.status == .unsupported ? .orange : .secondary)
                }
                Text(outputs).foregroundStyle(.secondary)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                Button("Translate", action: model.save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
        .translationTask(model.preparing) { session in
            await model.prepare(session)
        }
    }

    /// What comes out: subtitles stay subtitles, a PDF becomes Word…
    private var outputs: String {
        let kinds = Set(model.files.compactMap(\.kind))
        var parts: [String] = []
        if kinds.contains(.subtitle) { parts.append("subtitles keep their times") }
        if kinds.contains(.document) { parts.append("documents keep their format") }
        if kinds.contains(.pdf) { parts.append("PDFs become Word documents") }
        if kinds.contains(.image) { parts.append("a picture's text becomes a .txt file") }
        guard !parts.isEmpty else { return "" }
        return "Saved beside each file, named “… (\(model.target.isEmpty ? "German" : model.name(of: model.target)))”: " + parts.joined(separator: ", ") + "."
    }
}

final class TranslateWindowController: EditorWindowController {
    init(model: TranslateModel) {
        super.init(title: "Translate", size: NSSize(width: 440, height: 260), resizable: false, content: TranslateView(model: model))
        model.onClose = { [weak self] in self?.window?.close() }
    }
}
