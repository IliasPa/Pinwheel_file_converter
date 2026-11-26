import AppKit
import PinwheelCore

/// Receives the files an app promised on a drop (Photos, Mail, Safari):
/// each is written into a new folder of Pinwheel's own, then handed on.
enum PromisedFiles {
    @MainActor
    final class Collector {
        var remaining: Int
        var received: [URL] = []
        let done: ([URL]) -> Void
        var finished = false

        init(remaining: Int, done: @escaping ([URL]) -> Void) {
            self.remaining = remaining
            self.done = done
        }

        func arrived(_ url: URL?) {
            guard !finished else { return }
            if let url { received.append(url.standardizedFileURL) }
            remaining -= 1
            if remaining <= 0 { finish() }
        }

        func finish() {
            guard !finished else { return }
            finished = true
            done(received.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        }
    }

    static func receive(_ receivers: [NSFilePromiseReceiver], done: @escaping ([URL]) -> Void) {
        guard let folder = try? ReceivedFiles.newFolder() else {
            done([])
            return
        }
        ReceivedFiles.tidy()
        let collector = Collector(remaining: receivers.reduce(0) { $0 + max($1.fileTypes.count, 1) }, done: done)
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                let arrived: URL? = error == nil ? url : nil
                Task { @MainActor in collector.arrived(arrived) }
            }
        }
        // Whatever has arrived after a minute goes ahead (a promise that never came).
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            collector.finish()
        }
    }
}
