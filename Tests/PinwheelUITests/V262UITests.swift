import AppKit
import Foundation
import Testing
@testable import PinwheelUI

/// A click outside a pinned screenshot closes it.
struct PinClickTests {
    private func controller() -> ScreenshotController {
        let name = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return ScreenshotController(settings: SettingsStore(defaults: defaults))
    }

    private var picture: NSImage { NSImage(size: NSSize(width: 20, height: 20)) }

    private func pins(_ before: Set<ObjectIdentifier>) -> [PinnedPicture] {
        NSApplication.shared.windows.compactMap { $0 as? PinnedPicture }.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
    }

    @Test func aClickOutsideClosesThemAndOneOnAPinDoesNot() throws {
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        let shots = controller()
        shots.pin(picture, file: nil)
        shots.pin(picture, file: nil)
        let shown = pins(before)
        #expect(shown.count == 2)
        shots.clicked(in: try #require(shown.first))
        #expect(shots.pinCount == 2, "moving or resizing a pin keeps them all")
        shots.clicked(in: nil)  // another app, or the desktop
        #expect(shots.pinCount == 0)
        #expect(shown.allSatisfy { !$0.isVisible })
    }

    @Test func aClickInOurOwnWindowsClosesThemToo() {
        let shots = controller()
        shots.pin(picture, file: nil)
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        shots.clicked(in: settings)
        #expect(shots.pinCount == 0)
        shots.pin(picture, file: nil)
        #expect(shots.pinCount == 1, "a new one can be pinned afterwards")
        shots.closePins()
    }
}

/// "Don't save it", with "Also copy it" on.
struct UnsavedTests {
    @Test func theChoiceIsKeptAndControlStillOpensTheEditor() {
        let name = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        SettingsStore(defaults: defaults).screenshotAfter = .unsaved
        let store = SettingsStore(defaults: defaults)
        #expect(store.screenshotAfter == .unsaved)
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: false) == .unsaved)
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: true) == .edit)
    }

    @Test func thePictureCanBePastedAfterItsFileIsGone() throws {
        let context = try #require(CGContext(
            data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        #expect(ScreenshotController.writePNG(try #require(context.makeImage()), to: file))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(ScreenshotController.copyPicture(at: file, to: pasteboard))
        try FileManager.default.removeItem(at: file)
        let pasted = try #require(NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(pasted.width == 30 && pasted.height == 20)
        #expect(!ScreenshotController.copyPicture(at: file, to: pasteboard), "no file, nothing copied")
    }
}

struct ScreenshotNumberTests {
    private func shortcut(_ code: UInt16, _ key: String, _ modifiers: ModifierKeys = [.option, .command]) -> KeyShortcut {
        KeyShortcut(keyCode: code, modifiers: modifiers, key: key)
    }

    @Test func theNumbersFollowTheOrder() {
        #expect(ScreenshotMode.allCases == [.area, .again, .window, .screen, .scrolling, .text, .record])
        #expect(ScreenshotMode.allCases.map(\.defaultShortcut.title) == (3...9).map { "⌥⌘\($0)" })
        #expect(ScreenshotMode.allCases.map(\.defaultShortcut.keyCode) == [20, 21, 23, 22, 26, 28, 25])
    }

    @Test func savedOldNumbersMoveOnceAndOwnKeysStay() {
        let name = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        // As 2.6.1 saved them, with the text key changed by hand.
        let old: [String: KeyShortcut] = [
            "screen": shortcut(20, "3"), "area": shortcut(21, "4"), "window": shortcut(23, "5"), "again": shortcut(22, "6"),
            "text": shortcut(17, "T", [.control, .option]), "scrolling": shortcut(28, "8"), "record": shortcut(25, "9"),
        ]
        defaults.set(old.mapValues(\.stored), forKey: "screenshotShortcuts")
        let store = SettingsStore(defaults: defaults)
        for mode in ScreenshotMode.allCases where mode != .text {
            #expect(store.screenshotShortcuts[mode] == mode.defaultShortcut)
        }
        #expect(store.screenshotShortcuts[.text]?.title == "⌃⌥T")
        // Choosing an old number afterwards is a choice, and stays.
        store.screenshotShortcuts[.screen] = shortcut(20, "3")
        #expect(SettingsStore(defaults: defaults).screenshotShortcuts[.screen]?.title == "⌥⌘3")
    }
}

@Suite(.serialized)
struct RecordingCountdownTests {
    private func session(countdown: Int) -> RecordingSession {
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        return RecordingSession(area: NSRect(x: frame.minX + 40, y: frame.minY + 80, width: 160, height: 140),
                                options: RecordingOptions(countdown: countdown))
    }

    @Test func givingUpDuringTheCountdownRecordsNothing() async throws {
        for useStop in [false, true] {
            let session = session(countdown: 10)
            var results: [URL?] = []
            session.onFinish = { results.append($0) }
            session.begin()
            for _ in 0..<100 where session.status.countdown == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(session.status.countdown == 10)
            if useStop { session.stop() } else { session.cancel() }
            for _ in 0..<100 where results.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            #expect(results == [nil])
        }
    }

    @Test func theCountdownIsKeptAndIsOffAtFirst() {
        let name = "PinwheelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let store = SettingsStore(defaults: defaults)
        #expect(store.recordingCountdown == 0)
        store.recordingCountdown = 5
        let again = SettingsStore(defaults: defaults)
        #expect(again.recordingCountdown == 5)
        again.resetToDefaults()
        #expect(again.recordingCountdown == 0)
    }
}
