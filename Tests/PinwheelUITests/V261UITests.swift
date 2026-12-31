import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PinwheelUI

private func freshStore() -> SettingsStore {
    let name = "PinwheelTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return SettingsStore(defaults: defaults)
}

/// ⌃ with a screenshot's keys opens the editor; without it, it's just taken.
struct EditingShortcutTests {
    @Test func controlIsAddedToTheSameKeys() {
        #expect(ScreenshotMode.area.editingShortcut(for: ScreenshotMode.area.defaultShortcut)?.title == "⌃⌥⌘3")
        #expect(ScreenshotMode.again.editingShortcut(for: ScreenshotMode.again.defaultShortcut)?.title == "⌃⌥⌘4")
        #expect(ScreenshotMode.record.editingShortcut(for: ScreenshotMode.record.defaultShortcut)?.title == "⌃⌥⌘9")
        #expect(ScreenshotMode.text.editingShortcut(for: ScreenshotMode.text.defaultShortcut) == nil, "copied text has no editor")
        let own = KeyShortcut(keyCode: 0, modifiers: [.control, .option], key: "A")
        #expect(ScreenshotMode.area.editingShortcut(for: own) == nil, "⌃ is taken already")
    }

    @Test func withoutControlNoWindowOpens() {
        let store = freshStore()
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: false) == .nothing)
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: true) == .edit)
        store.screenshotAfter = .pin
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: false) == .pin)
        #expect(ScreenshotAfter.chosen(store.screenshotAfter, editing: true) == .edit)
    }
}

/// The recording's control bar, clicked for real in a window off the screen.
@Suite(.serialized)
struct RecordingBarTests {
    private final class Bar {
        let status = RecordingStatus()
        var log: [String] = []
        let panel: NSPanel
        let hosting: NSHostingView<RecordingControls>

        init() {
            var note: (String) -> Void = { _ in }
            hosting = NSHostingView(rootView: RecordingControls(status: status, stop: { note("stop") }, cancel: { note("cancel") }))
            let size = hosting.fittingSize
            hosting.frame = NSRect(origin: .zero, size: size)
            panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = hosting
            panel.orderFrontRegardless()
            note = { [unowned self] in self.log.append($0) }
            status.onClear = { [unowned self] in self.log.append("erase") }
        }

        func click(_ x: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: hosting.frame.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                panel.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func everyButtonAnswersAndDoesItsOwnThing() async throws {
        let bar = Bar()
        defer { bar.panel.orderOut(nil) }
        // It was 470 points wide, which cut Cancel and Stop down to "…".
        #expect(bar.hosting.fittingSize.width > 500)
        bar.status.hasLastingMarks = true
        try await Task.sleep(for: .milliseconds(200))
        var order: [String] = []
        var widths: [String: Int] = [:]
        for x in stride(from: CGFloat(3), to: bar.hosting.frame.width, by: 3) {
            bar.status.tool = .pointer
            bar.status.colorIndex = 99
            bar.status.fades = true
            bar.log = []
            try await bar.click(x)
            var hit = bar.log
            if bar.status.tool != .pointer { hit.append(bar.status.tool.rawValue) }
            if bar.status.colorIndex != 99 { hit.append("color\(bar.status.colorIndex)") }
            if !bar.status.fades { hit.append("fades") }
            #expect(hit.count <= 1)
            guard let what = hit.first else { continue }
            if order.last != what { order.append(what) }
            widths[what, default: 0] += 3
        }
        #expect(order == ["pen", "arrow", "box", "highlight", "color0", "color1", "color2", "color3", "color4", "fades", "erase", "cancel", "stop"])
        #expect(widths.values.allSatisfy { $0 >= 15 }, "no button is hard to hit: \(widths)")
        #expect(widths["cancel", default: 0] >= 40 && widths["stop", default: 0] >= 30, "their words fit: \(widths)")
    }

    @Test func theBinShowsOnlyWhileAMarkStays() throws {
        let status = RecordingStatus()
        let view = LiveCanvasView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), status: status)
        status.tool = .pen
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        view.mouseDown(with: down)
        view.mouseUp(with: down)
        #expect(!status.hasLastingMarks, "this one goes by itself")
        status.fades = false
        view.mouseDown(with: down)
        view.mouseUp(with: down)
        #expect(status.hasLastingMarks)
        #expect(view.marks.map(\.fades) == [true, false], "each keeps what was chosen when it was drawn")
        status.fades = true
        #expect(view.marks.map(\.fades) == [true, false])
        view.clear()
        #expect(!status.hasLastingMarks)
    }

    @Test func soundIsRecordedUnlessSwitchedOff() {
        let store = freshStore()
        #expect(store.recordingSound)
        #expect(!store.recordingMicrophone, "your voice only when you ask")
    }
}

/// A corner's app opens once per visit, even when the pointer bounces.
struct HotCornerBounceTests {
    @Test func bouncingInTheCornerDoesNotOpenItAgain() {
        let monitor = HotCornerMonitor()
        monitor.isFullScreenInFront = { false }
        var apps = HotCornerApps()
        apps[.bottomLeft] = URL(fileURLWithPath: "/Applications/Launchie.app")
        monitor.apps = { apps }
        monitor.delay = { .instant }
        var opened = 0
        monitor.open = { _ in opened += 1 }

        monitor.update(corner: .bottomLeft, near: .bottomLeft, buttonsDown: false)
        #expect(opened == 1)
        monitor.update(corner: nil, near: .bottomLeft, buttonsDown: false)  // a few points out
        monitor.update(corner: .bottomLeft, near: .bottomLeft, buttonsDown: false)  // and back
        monitor.update(corner: .bottomLeft, near: .bottomLeft, buttonsDown: true)  // a click there
        monitor.update(corner: .bottomLeft, near: .bottomLeft, buttonsDown: false)
        #expect(opened == 1)
        monitor.update(corner: nil, near: nil, buttonsDown: false)  // really away
        monitor.update(corner: .bottomLeft, near: .bottomLeft, buttonsDown: false)
        #expect(opened == 2)
    }

    @Test func nearReachesFurtherThanTheCorner() {
        let frames = [NSRect(x: 0, y: 0, width: 1000, height: 600)]
        let point = NSPoint(x: 20, y: 15)
        #expect(ScreenCorner.corner(at: point, in: frames) == nil)
        #expect(ScreenCorner.corner(at: point, in: frames, within: ScreenCorner.leave) == .bottomLeft)
        #expect(ScreenCorner.corner(at: NSPoint(x: 80, y: 15), in: frames, within: ScreenCorner.leave) == nil)
    }
}
