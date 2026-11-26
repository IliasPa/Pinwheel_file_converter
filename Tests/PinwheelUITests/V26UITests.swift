import AppKit
import Foundation
import Testing
@testable import PinwheelCore
@testable import PinwheelUI

private func freshSettings() -> SettingsStore {
    let suite = "PinwheelTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return SettingsStore(defaults: defaults)
}

/// ⌥§, then a wheel's keys; ⌥§ then a number; ⌥§ twice.
struct PinwheelKeyTests {
    private let photos = [URL(fileURLWithPath: "/tmp/a.jpg"), URL(fileURLWithPath: "/tmp/b.jpg")]

    private func controller(_ settings: SettingsStore, files: [URL]? = nil) -> (PinwheelKeyController, Calls) {
        let calls = Calls()
        let key = PinwheelKeyController(settings: settings)
        key.showsOnScreen = false
        let found = files ?? photos
        key.findFiles = { found.isEmpty ? .failure(.init(.nothingSelected)) : .success(.init(urls: found, app: "Finder")) }
        key.showWheel = { files, mode in calls.shown.append((files.map(\.url), mode)) }
        key.switchWheel = { calls.switched.append($0) }
        key.perform = { files, action in calls.done.append((files.map(\.url), action)) }
        key.closeWheel = { calls.closed += 1 }
        return (key, calls)
    }

    final class Calls {
        var shown: [([URL], WheelMode)] = []
        var switched: [WheelMode] = []
        var done: [([URL], WheelAction)] = []
        var closed = 0
    }

    @Test func aWheelsKeysOpenItForTheSelectedFiles() {
        let settings = freshSettings()
        let (key, calls) = controller(settings)
        key.pressed()
        #expect(key.state == .waiting)
        key.flagsChanged([])  // ⌥ let go
        key.flagsChanged(.shift)
        #expect(key.state == .wheel(.convert))
        #expect(calls.shown.count == 1 && calls.shown[0].0 == photos && calls.shown[0].1 == .convert)
        key.flagsChanged([.shift, .control])
        #expect(calls.switched == [.actions], "adding ⌃ switches, as while dragging")
        key.flagsChanged(.control)
        key.flagsChanged([])
        #expect(calls.switched == [.actions], "letting go never switches")
        key.wheelClosed()
        #expect(key.state == .idle)
    }

    @Test func optionStillHeldFromTheKeyMeansTools() {
        let settings = freshSettings()
        let (key, calls) = controller(settings)
        // ⌥ is held from ⌥§ (the test can't hold keys: pressed() sees none, so say so).
        key.pressed()
        key.flagsChanged(.option)
        key.flagsChanged([.option, .shift])
        #expect(calls.shown.last?.1 == .tools, "⌥ still down, then ⇧: ⌥⇧, the tools")
    }

    @Test func aNumberRunsThatCustomAction() {
        let settings = freshSettings()
        let video = Recipe(name: "Small video", kind: .video, steps: [.compress])
        let first = Recipe(name: "Instagram", kind: .image, steps: [.crop(AspectRatio(4, 5)), .convert(.jpeg)])
        let second = Recipe(name: "Web", kind: .image, steps: [.resize(.fit1920)])
        settings.recipes = [video, first, second]
        let (key, calls) = controller(settings)
        #expect(PinwheelKeyController.recipes(for: [SourceFile(url: photos[0])], in: settings.recipes) == [first, second], "numbered among the pictures' own")
        key.pressed()
        key.number(2)
        #expect(calls.done.count == 1 && calls.done[0].1 == .recipe(second))
        #expect(key.state == .idle)
        key.pressed()
        key.number(5)
        #expect(calls.done.count == 1, "no fifth one")
        #expect(key.model.message?.contains("no custom action 5") == true)
        key.cancel()
    }

    @Test func pressingItTwiceDoesTheLastThingAgain() {
        let settings = freshSettings()
        let (key, calls) = controller(settings)
        key.pressed()
        key.pressed()
        #expect(calls.done.isEmpty && key.model.message == "Nothing to do again yet")
        key.cancel()
        settings.lastAction = .convert(.png)
        key.pressed()
        #expect(key.model.entries.contains { $0.title == "Again: PNG" }, "the card says what it would do")
        key.pressed()
        #expect(calls.done.count == 1 && calls.done[0].1 == .convert(.png) && calls.done[0].0 == photos)
        #expect(key.state == .idle)
    }

    @Test func theCardListsTheWheelsWithTheirKeys() {
        let settings = freshSettings()
        let (key, _) = controller(settings)
        key.pressed()
        let entries = key.model.entries
        #expect(entries.prefix(3).map(\.title) == ["Formats", "Tools", "File actions"])
        #expect(entries.prefix(3).map(\.keys) == ["⇧", "⌥⇧", "⌃⇧"])
        #expect(key.model.headline == "2 images from Finder")
        key.cancel()
    }

    @Test func withNothingSelectedItSaysSo() {
        let settings = freshSettings()
        let (key, calls) = controller(settings, files: [])
        key.pressed()
        #expect(key.state == .idle && calls.shown.isEmpty)
        #expect(key.model.message == "Select files in Finder first")
    }

    @Test func theKeyIsKeptAndCanBeSwitchedOff() {
        let suite = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.pinwheelKeyEnabled && settings.pinwheelKey == .pinwheel)
        #expect(KeyShortcut.pinwheel.modifiers == [.option] && ["§", "`"].contains(KeyShortcut.pinwheel.key))
        settings.pinwheelKeyEnabled = false
        settings.lastAction = .tool(.compress)
        let again = SettingsStore(defaults: defaults)
        #expect(!again.pinwheelKeyEnabled && again.lastAction == .tool(.compress))
        again.resetToDefaults()
        #expect(again.pinwheelKeyEnabled)
    }
}

/// Email…: one email, smaller copies, or several emails.
struct EmailPlanTests {
    private func plan(_ files: [(String, Int64)], limit: Double = 20, asJPEG: Bool = true) -> EmailPlan {
        let sources = files.map { SourceFile(url: URL(fileURLWithPath: "/tmp/\($0.0)")) }
        let sizes = Dictionary(uniqueKeysWithValues: zip(sources.map(\.url), files.map(\.1)))
        return EmailPlan(files: sources, limit: SizeLimit.bytes(megabytes: limit), asJPEG: asJPEG, sizes: sizes)
    }

    @Test func filesThatFitGoAsTheyAre() {
        let small = plan([("a.jpg", 3_000_000), ("notes.docx", 200_000)])
        #expect(small.fits && small.requests(into: URL(fileURLWithPath: "/tmp/e")).isEmpty)
        #expect(small.losses.isEmpty && small.problem == nil)
    }

    @Test func heicPhotosBecomeJPEGEvenWhenTheyFit() {
        let photos = plan([("IMG_1.heic", 2_000_000), ("IMG_2.heic", 2_000_000)])
        #expect(photos.fits && photos.needsJPEG)
        let requests = photos.requests(into: URL(fileURLWithPath: "/tmp/e"))
        #expect(requests.count == 2 && requests.allSatisfy { $0.action == .convert(.jpeg) })
        #expect(plan([("IMG_1.heic", 2_000_000)], asJPEG: false).requests(into: URL(fileURLWithPath: "/tmp/e")).isEmpty)
    }

    @Test func tooBigFilesAreSharedOutTheRoom() {
        let big = plan([("trip.mov", 40_000_000), ("a.jpg", 8_000_000), ("notes.docx", 1_000_000)])
        #expect(!big.fits)
        let targets = big.targets
        #expect(targets.count == 2, "the document can't shrink")
        let total = targets.values.reduce(0, +) + 1_000_000
        #expect(total <= big.budget)
        #expect(targets[URL(fileURLWithPath: "/tmp/trip.mov")]! > targets[URL(fileURLWithPath: "/tmp/a.jpg")]!, "by size")
        #expect(big.losses.contains { $0.hasPrefix("Videos") } && big.losses.contains { $0.hasPrefix("Photos") })
        #expect(!big.losses.contains { $0.contains("PDF") })
        let requests = big.requests(into: URL(fileURLWithPath: "/tmp/e"))
        #expect(requests.count == 2 && requests.allSatisfy { $0.action == .tool(.sizeLimit) && $0.emailCopy != nil })
    }

    @Test func severalEmailsKeepEverythingAsItIs() {
        var three = plan([("a.mov", 15_000_000), ("b.mov", 15_000_000), ("c.mov", 15_000_000)])
        let groups = three.groups
        #expect(groups?.count == 3)
        three.choice = .split
        #expect(three.problem == nil && three.losses.isEmpty)
        #expect(three.requests(into: URL(fileURLWithPath: "/tmp/e")).isEmpty, "nothing made smaller")
        #expect(plan([("huge.mov", 30_000_000)]).groups == nil, "too big for any one email")
    }

    @Test func whatCantShrinkAndTakesTheWholeEmailIsSaid() {
        var stuck = plan([("backup.zip", 30_000_000), ("a.jpg", 5_000_000)])
        #expect(stuck.problem?.contains("backup.zip") == true)
        stuck.items[0].included = false
        #expect(stuck.problem == nil && stuck.fits, "left out, the rest fits")
    }
}

/// Watched folders: new files are done by themselves, once.
struct FolderWatcherTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pinwheel-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    @Test func newFilesAreDoneOnceTheyStopGrowing() throws {
        let place = try folder()
        defer { try? FileManager.default.removeItem(at: place) }
        try Data("old".utf8).write(to: place.appendingPathComponent("already.png"))
        var started: [[URL]] = []
        let watcher = FolderWatcher()
        watcher.enqueue = { files, _ in
            started.append(files.map(\.url))
            return UUID()
        }
        let watched = WatchedFolder(path: place.path, kind: .image, action: .convert(.jpeg))
        watcher.apply([watched])
        let photo = place.appendingPathComponent("IMG_1.png")
        try Data("new".utf8).write(to: photo)
        try Data("text".utf8).write(to: place.appendingPathComponent("notes.txt"))
        try Data("partial".utf8).write(to: place.appendingPathComponent("movie.mp4.download"))
        watcher.changed(watched.id)
        watcher.check(now: Date())
        #expect(started.isEmpty, "not until it has stayed the same size a moment")
        watcher.check(now: Date().addingTimeInterval(5))
        #expect(started == [[photo]], "only the new picture: not what was there, not the text, not a download")
        watcher.changed(watched.id)
        watcher.check(now: Date().addingTimeInterval(10))
        #expect(started.count == 1, "done once")
        watcher.stop()
    }

    @Test func whatPinwheelMakesIsNeverDoneAgain() throws {
        let place = try folder()
        defer { try? FileManager.default.removeItem(at: place) }
        var batches: [UUID] = []
        let watcher = FolderWatcher()
        watcher.enqueue = { _, _ in
            let batch = UUID()
            batches.append(batch)
            return batch
        }
        let watched = WatchedFolder(path: place.path, kind: .image, action: .tool(.compress))
        watcher.apply([watched])
        let photo = place.appendingPathComponent("a.png")
        try Data("new".utf8).write(to: photo)
        watcher.changed(watched.id)
        watcher.check(now: Date().addingTimeInterval(5))
        #expect(batches.count == 1)
        // Its result appears while the job runs: it waits until the job is done, then it's known.
        let result = place.appendingPathComponent("a (compressed).png")
        try Data("smaller".utf8).write(to: result)
        watcher.changed(watched.id)
        watcher.check(now: Date().addingTimeInterval(10))
        #expect(batches.count == 1, "it waits while the folder's job runs")
        let job = Job(batch: batches[0], request: ConversionRequest(file: SourceFile(url: photo), action: .tool(.compress)), actionLabel: "Compress")
        job.finishForTests(outputs: [result])
        #expect(watcher.owns(batches[0]))
        watcher.batchFinished([job])
        watcher.check(now: Date().addingTimeInterval(15))
        #expect(batches.count == 1, "the result isn't compressed again")
        watcher.stop()
    }

    @Test func eachKindGetsWhatNeedsNoWindow() {
        let choices = WatchedFolder.choices(for: .image, recipes: [Recipe(name: "Web", kind: .image, steps: [.resize(.fit1920)])])
        #expect(choices.contains(.convert(.jpeg)) && choices.contains(.tool(.compress)))
        #expect(!choices.contains { if case .open = $0 { return true } else { return false } }, "nothing that opens a window")
        #expect(choices.last?.title(in: .tools) == "Web")
        #expect(WatchedFolder.choices(for: .archive, recipes: []).contains(.tool(.extract)))
        #expect(WatchedFolder(path: "/Users/someone/Downloads", kind: .image, action: .convert(.jpeg)).summary == "Images → JPEG")
    }

    @Test func foldersAreKept() {
        let suite = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.watchedFolders.isEmpty && settings.emailLimit == 20 && settings.emailAsJPEG)
        settings.watchedFolders = [WatchedFolder(path: "/tmp/Scans", kind: .pdf, action: .tool(.makeSearchable), trashOriginals: true)]
        settings.emailLimit = 25
        let again = SettingsStore(defaults: defaults)
        #expect(again.watchedFolders.first?.action == .tool(.makeSearchable) && again.watchedFolders.first?.trashOriginals == true)
        #expect(again.emailLimit == 25)
    }
}

/// The `pinwheel` command: transcribe, subtitles, translate, email.
struct V26CommandTests {
    private func job(_ command: String, _ value: String? = nil) -> (action: WheelAction, parameters: JobParameters?)? {
        try? CommandCenter.job(for: .init(command: command, value: value, files: []), recipes: []).get()
    }

    @Test func theNewCommandsMakeTheirJobs() {
        #expect(job("subtitles", "el_GR")?.parameters == .transcribe(TranscribeSpec(language: "el-GR", output: .srt)))
        #expect(job("transcribe", "en-US")?.parameters == .transcribe(TranscribeSpec(language: "en-US", output: .text)))
        #expect(job("translate", "de")?.parameters == .translate(TranslateSpec(target: "de")))
        #expect(job("translate") == nil, "a language is needed")
        #expect(CommandCenter.editor(named: "transcribe") == .transcribe && CommandCenter.editor(named: "translate") == .translate)
    }

    @Test func emailHandsTheFilesOn() {
        let center = CommandCenter()
        var emailed: [URL] = []
        center.email = { emailed = $0 }
        center.receive(.init(command: "email", files: ["/tmp/a.jpg"]))
        #expect(emailed == [URL(fileURLWithPath: "/tmp/a.jpg")])
    }
}
