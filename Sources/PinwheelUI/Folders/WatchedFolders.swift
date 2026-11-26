import AppKit
import PinwheelCore

/// A folder where new files are done by themselves: every picture that
/// lands in Downloads becomes a JPEG, every PDF in Scans gets searchable…
struct WatchedFolder: Codable, Equatable, Identifiable {
    var id = UUID()
    var path: String
    /// The kind of file it acts on; others are left alone.
    var kind: FileKind
    var action: WheelAction
    var isOn = true
    /// Once the new file is saved, the original goes to the Trash.
    var trashOriginals = false

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { url.lastPathComponent }

    /// What a watched folder can do with a kind of file: formats and the
    /// tools that need no window, and the custom actions made for it.
    static func choices(for kind: FileKind, recipes: [Recipe]) -> [WheelAction] {
        let formats = FormatCatalog.actions(for: kind, mode: .convert)
        let tools = FormatCatalog.actions(for: kind, mode: .tools).filter {
            if case .tool = $0 { return $0 != .tool(.merge) }
            return false
        }
        var seen = Set<WheelAction>()
        return (formats + tools + recipes.filter { $0.kind == kind }.map(WheelAction.recipe)).filter { seen.insert($0).inserted }
    }

    /// "Pictures → JPEG"
    var summary: String {
        "\(kind.pluralTitle) → \(action.title(in: .tools))"
    }
}

/// Watches the folders and starts their jobs. Only files that arrive while
/// Pinwheel runs count (what's already there is left as it is), and only
/// once they've stopped growing (a download in progress waits). What
/// Pinwheel itself makes is never done again.
final class FolderWatcher {
    /// Starts the jobs; returns their batch.
    var enqueue: (_ files: [SourceFile], _ action: WheelAction) -> UUID = { _, _ in UUID() }
    var availability: (WheelAction, [SourceFile]) -> Availability = { _, _ in .available }

    private var folders: [WatchedFolder] = []
    private var sources: [UUID: DispatchSourceFileSystemObject] = [:]
    /// Files seen in each folder (not to be done).
    private var known: [UUID: Set<String>] = [:]
    /// New files waiting to stop growing: their size, and since when.
    private var waiting: [String: (folder: UUID, size: Int64, since: Date)] = [:]
    /// Everything Pinwheel made from a watched folder.
    private var made: Set<String> = []
    /// Batches still running, and their folder.
    private var running: [UUID: UUID] = [:]
    private var timer: Timer?
    /// How long a new file has to stay the same size.
    var settleTime: TimeInterval = 2

    func apply(_ folders: [WatchedFolder]) {
        let wanted = folders.filter { $0.isOn && FileManager.default.fileExists(atPath: $0.path) }
        let ids = Set(wanted.map(\.id))
        for (id, source) in sources where !ids.contains(id) {
            source.cancel()
            sources[id] = nil
            known[id] = nil
        }
        for folder in wanted {
            let changedPlace = self.folders.first { $0.id == folder.id }?.path != folder.path
            if sources[folder.id] == nil || changedPlace {
                sources[folder.id]?.cancel()
                known[folder.id] = Set(Self.contents(of: folder.url).map(\.path))
                sources[folder.id] = watch(folder)
            }
        }
        self.folders = wanted
        waiting = waiting.filter { ids.contains($0.value.folder) }
    }

    func stop() {
        sources.values.forEach { $0.cancel() }
        sources.removeAll()
        timer?.invalidate()
        timer = nil
    }

    /// A batch ended: what it made is never done again, and (when asked)
    /// the originals go to the Trash.
    func batchFinished(_ jobs: [Job]) {
        guard let batch = jobs.first?.batch, let folderID = running.removeValue(forKey: batch) else { return }
        for job in jobs {
            made.formUnion(job.outputs.map { $0.standardizedFileURL.path })
        }
        guard folders.first(where: { $0.id == folderID })?.trashOriginals == true else { return }
        for job in jobs where job.state == .finished && !job.outputs.isEmpty
            && job.outputs.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
            for original in job.request.files.map(\.url) {
                try? FileManager.default.trashItem(at: original, resultingItemURL: nil)
            }
        }
    }

    /// Whether this batch came from a watched folder (it's then not shown in Finder).
    func owns(_ batch: UUID) -> Bool { running[batch] != nil }

    // MARK: - Watching

    private func watch(_ folder: WatchedFolder) -> DispatchSourceFileSystemObject? {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        let id = folder.id
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed(id) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    /// Something in the folder changed: new files start waiting.
    func changed(_ id: UUID) {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        var seen = known[id] ?? []
        for url in Self.contents(of: folder.url) where !seen.contains(url.path) && waiting[url.path] == nil {
            waiting[url.path] = (id, FileSize.of(url) ?? 0, Date())
        }
        // Gone files are forgotten (a file with the same name may come again).
        let present = Set(Self.contents(of: folder.url).map(\.path))
        seen.formIntersection(present)
        known[id] = seen
        startTimer()
    }

    private func startTimer() {
        guard timer == nil, !waiting.isEmpty else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// Files that stopped growing get done; the rest wait on.
    func check(now: Date = Date()) {
        var ready: [UUID: [URL]] = [:]
        for (path, entry) in waiting {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else {
                waiting[path] = nil
                continue
            }
            let size = FileSize.of(url) ?? 0
            if size != entry.size {
                waiting[path] = (entry.folder, size, now)
                continue
            }
            // While a job of this folder runs, what's appearing may be its result.
            guard now.timeIntervalSince(entry.since) >= settleTime, !running.values.contains(entry.folder) else { continue }
            waiting[path] = nil
            known[entry.folder, default: []].insert(path)
            if made.contains(url.standardizedFileURL.path) { continue }
            ready[entry.folder, default: []].append(url)
        }
        for (id, urls) in ready {
            guard let folder = folders.first(where: { $0.id == id }) else { continue }
            let files = urls.map(SourceFile.init).filter { $0.kind == folder.kind }
                .filter { availability(folder.action, [$0]) == .available }
                .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            guard !files.isEmpty else { continue }
            running[enqueue(files, folder.action)] = id
        }
        if waiting.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    /// The folder's own files: not hidden, not still downloading, not folders.
    static func contents(of folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isPackageKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let downloading: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "opdownload"]
        return items.filter { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return values?.isRegularFile == true && !downloading.contains(url.pathExtension.lowercased())
                && !url.lastPathComponent.hasPrefix(".pinwheel-")
        }.map(\.standardizedFileURL)
    }
}
