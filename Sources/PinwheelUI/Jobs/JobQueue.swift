import AppKit
import Observation
import PinwheelCore

/// One conversion: usually one file, or several images becoming one PDF.
@Observable
final class Job: Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case finished
        /// Nothing useful to do (e.g. Compress couldn't make it smaller).
        case skipped(String)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    /// All files from one drop share a batch, so they're revealed together.
    let batch: UUID
    let request: ConversionRequest
    /// "photo.png", or "photo.png + 2 more" for a combined PDF.
    let title: String
    /// What's being done, e.g. "PNG" or "Resize 50%".
    let actionLabel: String
    let icon: NSImage
    let sourceSize: Int64?
    let created = Date()

    fileprivate(set) var state: State = .waiting
    fileprivate(set) var progress: Double = 0
    fileprivate(set) var outputs: [URL] = []
    fileprivate(set) var outputSize: Int64?
    /// Worth telling: where it was saved, what was left out, and so on.
    fileprivate(set) var note: String?
    /// True once the originals were moved to the Trash (when that's switched on).
    var originalTrashed: Bool { !trashedOriginals.isEmpty }
    /// Each original moved to the Trash, and where it is there (for Undo).
    fileprivate(set) var trashedOriginals: [(original: URL, inTrash: URL)] = []
    @ObservationIgnored fileprivate var task: Task<Void, Never>?

    init(batch: UUID, request: ConversionRequest, actionLabel: String) {
        self.batch = batch
        self.request = request
        self.actionLabel = actionLabel
        let urls = request.files.map(\.url)
        let first = urls.first?.lastPathComponent ?? "File"
        title = urls.count > 1 ? "\(first) + \(urls.count - 1) more" : first
        icon = NSWorkspace.shared.icon(forFile: urls.first?.path ?? "/")
        sourceSize = FileSize.total(urls)
    }

    var isDone: Bool {
        switch state {
        case .finished, .skipped, .failed, .cancelled: true
        case .waiting, .running: false
        }
    }

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    /// Nothing was saved, on purpose (e.g. no subject to cut out).
    var isSkipped: Bool {
        if case .skipped = state { return true }
        return false
    }

    var skipReason: String? {
        if case .skipped(let reason) = state { return reason }
        return nil
    }

    var failureReason: String? {
        if case .failed(let reason) = state { return reason }
        return nil
    }

    /// Video jobs share the Mac's video engines, so fewer run at once.
    var isVideo: Bool {
        request.files.contains { $0.kind == .video }
    }
}

#if DEBUG
extension Job {
    /// For tests: a job that finished and made these files.
    func finishForTests(outputs: [URL]) {
        self.outputs = outputs
        state = .finished
    }
}
#endif

/// How many jobs may run at the same time.
struct ConcurrencyLimit: Equatable {
    /// All jobs together.
    var total: Int
    /// Jobs with a video in them.
    var video: Int

    /// Images, PDFs and audio are done by the processor, so they get most of
    /// its cores (two are left for everything else). Videos are limited by
    /// the Mac's video engines, where more than two at once doesn't help.
    static var automatic: ConcurrencyLimit {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return ConcurrencyLimit(total: min(max(cores - 2, 2), 8), video: 2)
    }

    /// The same number for every kind of job.
    static func fixed(_ count: Int) -> ConcurrencyLimit {
        ConcurrencyLimit(total: max(count, 1), video: max(count, 1))
    }
}

/// Runs jobs in the background, several at a time.
@Observable
final class JobQueue {
    private(set) var jobs: [Job] = []

    @ObservationIgnored var concurrency: () -> ConcurrencyLimit = { .automatic }
    /// Where jobs run: the app uses a worker process per job; tests run
    /// them in this process.
    @ObservationIgnored var runner = ConversionRunner()
    @ObservationIgnored var optionsProvider: () -> ConversionOptions = { ConversionOptions() }
    /// Whether to move the originals to the Trash after a successful job.
    @ObservationIgnored var shouldTrashOriginals: () -> Bool = { false }
    /// Moves one file to the Trash and says where it went (tests swap this out).
    @ObservationIgnored var moveToTrash: (URL) throws -> URL = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
    }
    /// How an action is named in the progress window.
    @ObservationIgnored var actionLabel: (WheelAction) -> String = { $0.title(in: .tools) }
    /// Called when every job from one drop is done.
    @ObservationIgnored var onBatchFinished: (([Job]) -> Void)?
    /// Called whenever jobs are added, start, end, or are cleared.
    @ObservationIgnored var onChange: (() -> Void)?

    var isIdle: Bool { jobs.allSatisfy(\.isDone) }
    var hasFailures: Bool { jobs.contains(where: \.isFailed) }

    /// `parameters` is what an editor window chose; every file gets the same.
    /// Files that make one result together (a merge, a collage, organized
    /// pages, images into one PDF) are one job. Returns the batch, so
    /// whoever asked can follow it.
    @discardableResult
    func enqueue(files: [SourceFile], action: WheelAction, parameters: JobParameters? = nil) -> UUID {
        let combined = ConversionRequest(files: files, action: action, parameters: parameters)
        let requests = combined.isCombined || (combined.isCombinedPDF && optionsProvider().combineImagesIntoOnePDF)
            ? [combined]
            : files.map { ConversionRequest(file: $0, action: action, parameters: parameters) }
        return enqueue(requests, label: actionLabel(action))
    }

    /// Several jobs as one batch, each with its own choices (e.g. a size
    /// limit shared out between files).
    @discardableResult
    func enqueue(_ requests: [ConversionRequest], label: String? = nil) -> UUID {
        let batch = UUID()
        guard let first = requests.first else { return batch }
        let label = label ?? actionLabel(first.action)
        jobs.append(contentsOf: requests.map { Job(batch: batch, request: $0, actionLabel: label) })
        pump()
        onChange?()
        return batch
    }

    func cancel(_ job: Job) {
        switch job.state {
        case .waiting:
            job.state = .cancelled
            jobDidEnd(job)
        case .running:
            job.task?.cancel()
        default:
            break
        }
    }

    /// Removes finished, skipped, failed and cancelled jobs from the list.
    func clearFinished() {
        jobs.removeAll(where: \.isDone)
        onChange?()
    }

    // MARK: - Private

    /// Starts waiting jobs, in order, while there's room. A video waits for
    /// a video slot, but the images behind it can start meanwhile.
    private func pump() {
        let limit = concurrency()
        var running = jobs.filter { $0.state == .running }.count
        var runningVideos = jobs.filter { $0.state == .running && $0.isVideo }.count
        for job in jobs where job.state == .waiting {
            guard running < limit.total else { return }
            if job.isVideo {
                guard runningVideos < limit.video else { continue }
                runningVideos += 1
            }
            running += 1
            start(job)
        }
    }

    private func start(_ job: Job) {
        job.state = .running
        onChange?()
        let options = optionsProvider()
        let request = job.request
        let runner = runner
        let throttle = ProgressThrottle()

        job.task = Task { [weak self] in
            do {
                let result = try await runner.run(request, options: options) { value in
                    guard throttle.shouldReport(value) else { return }
                    Task { @MainActor in job.progress = max(job.progress, value) }
                }
                job.note = result.note
                if result.skipped {
                    job.state = .skipped(result.note ?? "Nothing to do.")
                } else {
                    job.outputs = result.outputs
                    job.outputSize = FileSize.total(result.outputs)
                    job.progress = 1
                    job.state = .finished
                    if request.replacesOriginal, self?.shouldTrashOriginals() == true {
                        self?.trashOriginals(of: job)
                    }
                }
            } catch {
                job.state = Task.isCancelled || error is CancellationError
                    ? .cancelled
                    : .failed(error.localizedDescription)
            }
            self?.jobDidEnd(job)
        }
    }

    /// Moves the originals to the Trash (you can put them back from there),
    /// but only once the new file exists and no other job still needs them.
    private func trashOriginals(of job: Job) {
        let outputsExist = !job.outputs.isEmpty && job.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        guard outputsExist else { return }
        for source in job.request.files.map(\.url) {
            let stillNeeded = jobs.contains { other in
                other !== job && !other.isDone && other.request.files.contains { $0.url == source }
            }
            if !stillNeeded, let inTrash = try? moveToTrash(source) {
                job.trashedOriginals.append((source, inTrash))
            }
        }
    }

    private func jobDidEnd(_ job: Job) {
        pump()
        let batchJobs = jobs.filter { $0.batch == job.batch }
        if batchJobs.allSatisfy(\.isDone) {
            onBatchFinished?(batchJobs)
        }
        onChange?()
    }
}
