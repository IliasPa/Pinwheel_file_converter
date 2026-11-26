import AppKit
import Observation
import SwiftUI
import PinwheelCore

/// "Transcribe…": which language is spoken, and what to make (text or
/// subtitles). A language's speech model is downloaded the first time.
@Observable
final class TranscribeModel {
    let files: [SourceFile]
    private(set) var languages: [Locale] = []
    var language = "" {
        didSet { Task { await checkInstalled() } }
    }
    var output: TranscribeSpec.Output
    /// Downloading the language's model: how far (0…1).
    private(set) var downloading: Double?
    private(set) var isInstalled = true
    private(set) var error: String?

    var onSave: ((TranscribeSpec) -> Void)?
    var onClose: (() -> Void)?

    init(files: [SourceFile], last: TranscribeSpec?) {
        self.files = files
        output = last?.output ?? .srt
        language = last?.language ?? ""
        Task { await load(last: last?.language) }
    }

    private func load(last: String?) async {
        let found = await Transcriber.languages()
        languages = found
        if let preferred = Transcriber.preferredLanguage(among: found, last: last) {
            language = preferred.identifier(.bcp47)
        }
    }

    private func checkInstalled() async {
        guard !language.isEmpty else { return }
        let chosen = language
        let installed = await Transcriber.isInstalled(Locale(identifier: chosen))
        if chosen == language { isInstalled = installed }
    }

    func name(of id: String) -> String { Transcriber.name(of: Locale(identifier: id)) }

    var canSave: Bool { !language.isEmpty && downloading == nil }

    func save() {
        guard canSave else { return }
        let spec = TranscribeSpec(language: language, output: output)
        guard !isInstalled else {
            onSave?(spec)
            onClose?()
            return
        }
        // The model first, here, where it can be seen.
        downloading = 0
        error = nil
        Task {
            do {
                try await Transcriber.install(Locale(identifier: spec.language)) { value in
                    Task { @MainActor in self.downloading = max(self.downloading ?? 0, value) }
                }
                downloading = nil
                isInstalled = true
                onSave?(spec)
                onClose?()
            } catch {
                downloading = nil
                self.error = "Couldn't download \(name(of: spec.language)): \(error.localizedDescription)"
            }
        }
    }
}

struct TranscribeView: View {
    @Bindable var model: TranscribeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(model.files.count == 1 ? "Transcribe “\(model.files[0].url.lastPathComponent)”" : "Transcribe \(model.files.count) Files")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: ToolAction.transcribe.symbolName).foregroundStyle(Brand.blue)
            }
            Form {
                Picker("Spoken in", selection: $model.language) {
                    if model.languages.isEmpty { Text("Loading…").tag(model.language) }
                    ForEach(model.languages, id: \.self) { locale in
                        Text(Transcriber.name(of: locale)).tag(locale.identifier(.bcp47))
                    }
                }
                Picker("Make", selection: $model.output) {
                    ForEach(TranscribeSpec.Output.allCases, id: \.self) { output in
                        Text(output.title).tag(output)
                    }
                }
                Text(model.output.detail).font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.columns)
            Group {
                if let downloading = model.downloading {
                    ProgressView(value: downloading) { Text("Downloading \(model.name(of: model.language))…") }
                } else if let error = model.error {
                    Text(error).foregroundStyle(.red)
                } else if !model.isInstalled {
                    Text("\(model.name(of: model.language)) is downloaded once, the first time (macOS's own speech recognition).")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Done on this Mac with macOS's speech recognition: nothing is uploaded. A new file is saved beside each one.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                Button(model.isInstalled ? "Transcribe" : "Download and Transcribe", action: model.save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

final class TranscribeWindowController: EditorWindowController {
    init(model: TranscribeModel) {
        super.init(title: "Transcribe", size: NSSize(width: 440, height: 260), resizable: false, content: TranscribeView(model: model))
        model.onClose = { [weak self] in self?.window?.close() }
    }
}
