import AppKit
import SwiftUI
import PinwheelCore

/// Settings › Watched Folders: a folder, the kind of file, what's done with it.
struct WatchedFoldersSettings: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Section {
            Text("New files in these folders are done by themselves while Pinwheel runs: every iPhone photo in Downloads becomes a JPEG, every scan gets searchable, every archive is extracted. Files already there are left as they are.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Folder…", action: add)
                if settings.watchedFolders.isEmpty {
                    Text("For example Downloads, or the folder your scanner saves to.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        ForEach($settings.watchedFolders) { $folder in
            WatchedFolderRow(folder: $folder, recipes: settings.recipes) {
                settings.watchedFolders.removeAll { $0.id == folder.id }
            }
        }
        if !settings.watchedFolders.isEmpty {
            Section {
            } footer: {
                Footnote("Only files that have finished arriving (a download that's still going waits), and only the kind chosen; what Pinwheel makes is never done again. New files go where Settings › General says. The progress window shows each one, and Undo in the menu bar takes it back.")
            }
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch"
        panel.message = "Choose a folder: new files in it will be done by themselves."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let kind: FileKind = .image
        let action = WatchedFolder.choices(for: kind, recipes: settings.recipes).first { $0 == .convert(.jpeg) } ?? .convert(.jpeg)
        settings.watchedFolders.append(WatchedFolder(path: url.standardizedFileURL.path, kind: kind, action: action))
    }
}

private struct WatchedFolderRow: View {
    @Binding var folder: WatchedFolder
    var recipes: [Recipe]
    var onDelete: () -> Void

    var body: some View {
        let choices = WatchedFolder.choices(for: folder.kind, recipes: recipes)
        let exists = FileManager.default.fileExists(atPath: folder.path)
        Section {
            Picker("Files", selection: Binding(get: { folder.kind }, set: { kind in
                folder.kind = kind
                folder.action = WatchedFolder.choices(for: kind, recipes: recipes).first ?? folder.action
            })) {
                ForEach(FileKind.allCases.filter { !WatchedFolder.choices(for: $0, recipes: recipes).isEmpty }, id: \.self) { kind in
                    Label(kind.pluralTitle, systemImage: kind.symbolName).tag(kind)
                }
            }
            Picker("Become", selection: $folder.action) {
                ForEach(choices, id: \.self) { action in
                    Label(action.title(in: .tools), systemImage: action.symbolName(in: .tools)).tag(action)
                }
            }
            Toggle("Then move the originals to the Trash", isOn: $folder.trashOriginals)
        } header: {
            HStack(spacing: 8) {
                Toggle("", isOn: $folder.isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 16, height: 16)
                Text(folder.name).font(.headline)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if !exists {
                    Label("Not found", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                    .controlSize(.small)
                    .disabled(!exists)
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Stop watching this folder")
            }
        }
    }
}
