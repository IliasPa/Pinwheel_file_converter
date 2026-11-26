import AppKit
import Carbon.HIToolbox
import SwiftUI
import PinwheelCore

extension KeyShortcut {
    /// Pinwheel's own key, ⌥§: the key left of 1 with Option (on keyboards
    /// without §, the ` key in that place).
    static var pinwheel: KeyShortcut {
        let iso = KBGetLayoutType(Int16(LMGetKbdType())) == UInt32(kKeyboardISO)
        return iso
            ? KeyShortcut(keyCode: UInt16(kVK_ISO_Section), modifiers: [.option], key: "§")
            : KeyShortcut(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.option], key: "`")
    }
}

/// What ⌥§ is doing: nothing, waiting for the next keys (the hint card
/// shows if you pause), or showing a wheel it opened.
enum PinwheelKeyState: Equatable {
    case idle
    case waiting
    case wheel(WheelMode)
}

/// ⌥§, then a wheel's keys: the wheel for the files selected in Finder (or
/// the document in front), without dragging. ⌥§ then 1–9 runs that custom
/// action; ⌥§ twice does the last thing again.
@Observable
final class PinwheelKeyModel {
    /// Shown on the hint card.
    struct Entry: Identifiable, Equatable {
        enum Choice: Equatable {
            case wheel(WheelMode)
            case recipe(Recipe)
            case again(WheelAction)
        }

        var keys: String
        var title: String
        var symbol: String
        var choice: Choice
        /// Why it can't be used on these files (grayed out).
        var problem: String?

        var id: String { keys + title }
    }

    var headline = ""
    var symbol = "doc.on.doc"
    var entries: [Entry] = []
    /// Said instead of the choices when there's nothing to work on.
    var message: String?
    var detail: String?
    var onChoose: (Entry.Choice) -> Void = { _ in }
}

final class PinwheelKeyController {
    /// Opens a wheel for the files, to click (it stays until a choice or Esc).
    var showWheel: (_ files: [SourceFile], _ mode: WheelMode) -> Void = { _, _ in }
    /// Switches the open wheel.
    var switchWheel: (_ mode: WheelMode) -> Void = { _ in }
    /// Hands a key (arrows, Return, Tab, Esc) to the open wheel.
    var wheelKey: (_ code: UInt16) -> Void = { _ in }
    var closeWheel: () -> Void = {}
    /// Does an action on the files, as a drop on its wedge would.
    var perform: (_ files: [SourceFile], _ action: WheelAction) -> Void = { _, _ in }
    var availability: (WheelAction, [SourceFile]) -> Availability = { _, _ in .available }
    /// Finds the files; tests hand theirs in.
    var findFiles: () -> Result<FrontFiles.Found, FrontFiles.MissingError> = { FrontFiles.current() }
    /// False in tests, which check the choices without windows or keys.
    var showsOnScreen = true

    private let settings: SettingsStore
    private let hotKey = GlobalHotKey()
    private(set) var state = PinwheelKeyState.idle
    private(set) var files: [SourceFile] = []
    let model = PinwheelKeyModel()
    private var temporaryKeys: [GlobalHotKey] = []
    private var flagMonitors: [Any] = []
    /// Modifier keys still held from ⌥§ itself (they don't count until let go).
    private var carried: ModifierKeys = []
    private var held: ModifierKeys = []
    private var generation = 0
    private lazy var card = HintCard(model: model, settings: settings)

    init(settings: SettingsStore) {
        self.settings = settings
        model.onChoose = { [weak self] choice in self?.choose(choice) }
    }

    /// Why the key doesn't work (another app has it), for Settings.
    private(set) var problem: String?

    /// Follows Settings: the key on or off, and which keys.
    @discardableResult
    func apply() -> Bool {
        hotKey.unregister()
        problem = nil
        guard settings.pinwheelKeyEnabled else { return true }
        let registered = hotKey.register(settings.pinwheelKey) { [weak self] in self?.pressed() }
        if !registered { problem = "Another app already uses \(settings.pinwheelKey.title). Choose other keys." }
        return registered
    }

    /// Lets Settings record new keys without ⌥§ answering meanwhile.
    func suspend(_ suspended: Bool) {
        if suspended { hotKey.unregister() } else { apply() }
    }

    // MARK: - The key

    /// ⌥§ pressed: start, or (pressed again) do the last thing again.
    func pressed() {
        switch state {
        case .waiting, .wheel:
            again()
        case .idle:
            start()
        }
    }

    private func start() {
        switch findFiles() {
        case .failure(let missing):
            showProblem(missing.reason)
        case .success(let found):
            files = found.urls.map(SourceFile.init)
            state = .waiting
            generation += 1
            carried = ModifierKeys(NSEvent.modifierFlags).intersection(settings.pinwheelKey.modifiers)
            held = ModifierKeys(NSEvent.modifierFlags)
            fillCard(app: found.app)
            listenWhileWaiting()
            // Quick keys open the wheel straight away; a pause shows the hint.
            let current = generation
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard current == self.generation, self.state == .waiting else { return }
                self.showCard()
                try? await Task.sleep(for: .seconds(6))
                guard current == self.generation, self.state == .waiting else { return }
                self.finish()
            }
        }
    }

    /// The modifier keys changed while waiting or while the wheel shows.
    func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        let now = ModifierKeys(flags)
        let added = !now.subtracting(held).isEmpty
        held = now
        carried.formIntersection(now)  // once let go, ⌥ is just ⌥ again
        guard added, state != .idle else { return }
        let keys = settings.wheelKeys
        guard let mode = keys.mode(for: now) ?? keys.mode(for: now.subtracting(carried)) else { return }
        open(mode)
    }

    func open(_ mode: WheelMode) {
        switch state {
        case .idle:
            return
        case .wheel(let shown):
            guard shown != mode else { return }
            state = .wheel(mode)
            switchWheel(mode)
        case .waiting:
            generation += 1
            hideCard()
            state = .wheel(mode)
            listenWhileWheel()
            showWheel(files, mode)
        }
    }

    /// The wheel went away (a choice, Esc, a click elsewhere).
    func wheelClosed() {
        guard case .wheel = state else { return }
        finish()
    }

    /// 1–9: that custom action, of the ones made for these files' kind.
    func number(_ number: Int) {
        guard state == .waiting else { return }
        let recipes = Self.recipes(for: files, in: settings.recipes)
        guard recipes.indices.contains(number - 1) else {
            model.message = recipes.isEmpty
                ? "No custom actions for \(kindName) yet"
                : "There's no custom action \(number) for \(kindName)"
            model.detail = "Make them in Settings › Wheels › Tools."
            showCard()
            return
        }
        choose(.recipe(recipes[number - 1]))
    }

    /// Does the last action again, on these files.
    func again() {
        guard let action = settings.lastAction else {
            if state == .waiting {
                model.message = "Nothing to do again yet"
                model.detail = "After you use a wedge, ⌥§ twice does it again."
                showCard()
            }
            return
        }
        if case .wheel = state {
            // From the open wheel: only when the last action suits these files.
            guard availability(action, files) == .available else { return }
            closeWheel()
            finish()
            run(action)
            return
        }
        guard state == .waiting else { return }
        if case .unavailable(let reason) = availability(action, files) {
            model.message = "\(title(of: action)) can't be used here"
            model.detail = reason
            showCard()
            return
        }
        finish()
        run(action)
    }

    func cancel() {
        if case .wheel = state { closeWheel() }
        finish()
    }

    private func choose(_ choice: PinwheelKeyModel.Entry.Choice) {
        switch choice {
        case .wheel(let mode):
            open(mode)
        case .recipe(let recipe):
            let action = WheelAction.recipe(recipe)
            if case .unavailable(let reason) = availability(action, files) {
                model.message = "\(recipe.name) can't be used here"
                model.detail = reason
                showCard()
                return
            }
            finish()
            run(action)
        case .again:
            again()
        }
    }

    private func run(_ action: WheelAction) {
        let chosen = files
        perform(chosen, action)
    }

    private func finish() {
        generation += 1
        state = .idle
        stopListening()
        hideCard()
        model.message = nil
        model.detail = nil
    }

    // MARK: - Keys while it waits

    /// The digits, § and Esc are taken while ⌥§ waits, so they don't type
    /// in Finder (where a digit would select a file).
    private func listenWhileWaiting() {
        stopListening()
        guard showsOnScreen else { return }
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (index, code) in digits.enumerated() {
            for modifiers in [ModifierKeys(), settings.pinwheelKey.modifiers] {
                take(KeyShortcut(keyCode: UInt16(code), modifiers: modifiers, key: "\(index + 1)")) { [weak self] in self?.number(index + 1) }
            }
        }
        let own = settings.pinwheelKey
        take(KeyShortcut(keyCode: own.keyCode, modifiers: [], key: own.key)) { [weak self] in self?.again() }
        take(KeyShortcut(keyCode: UInt16(kVK_Escape), modifiers: [], key: "Esc")) { [weak self] in self?.cancel() }
        watchFlags()
        // A click in another app gives up (a click on the card is Pinwheel's own, so it isn't seen here).
        if let click = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { if self?.state == .waiting { self?.cancel() } }
        }) { flagMonitors.append(click) }
    }

    /// While its wheel shows, the arrows, Return, Tab and Esc go to the wheel only.
    private func listenWhileWheel() {
        stopListening()
        guard showsOnScreen else { return }
        let codes = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape]
        for code in codes {
            take(KeyShortcut(keyCode: UInt16(code), modifiers: [], key: "")) { [weak self] in self?.wheelKey(UInt16(code)) }
        }
        let own = settings.pinwheelKey
        take(KeyShortcut(keyCode: own.keyCode, modifiers: [], key: own.key)) { [weak self] in self?.again() }
        watchFlags()
    }

    private func take(_ shortcut: KeyShortcut, _ action: @escaping () -> Void) {
        let key = GlobalHotKey()
        if key.register(shortcut, action: action) { temporaryKeys.append(key) }
    }

    private func watchFlags() {
        let handler: (NSEvent) -> Void = { [weak self] event in self?.flagsChanged(event.modifierFlags) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { event in
            MainActor.assumeIsolated { handler(event) }
        }) { flagMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            handler(event)
            return event
        }) { flagMonitors.append(local) }
    }

    private func stopListening() {
        temporaryKeys.forEach { $0.unregister() }
        temporaryKeys.removeAll()
        flagMonitors.forEach(NSEvent.removeMonitor)
        flagMonitors.removeAll()
    }

    // MARK: - The hint card

    /// The custom actions for these files, in Settings' order: ⌥§ 1 is the first.
    static func recipes(for files: [SourceFile], in recipes: [Recipe]) -> [Recipe] {
        let kinds = Set(files.map(\.kind))
        guard kinds.count == 1, let kind = kinds.first ?? nil else { return [] }
        return Array(recipes.filter { $0.kind == kind }.prefix(9))
    }

    private var kindName: String {
        let kinds = Set(files.map(\.kind))
        guard kinds.count == 1, let kind = kinds.first ?? nil else { return "these files" }
        return kind.pluralTitle.lowercased()
    }

    private func title(of action: WheelAction) -> String {
        action.title(in: .tools, options: settings.conversionOptions)
    }

    private func fillCard(app: String) {
        model.message = nil
        model.detail = nil
        model.headline = "\(FormatCatalog.summary(for: files)) from \(app)"
        model.symbol = FormatCatalog.symbolName(for: files)
        var entries: [PinwheelKeyModel.Entry] = [
            .init(keys: settings.wheelKeys[.convert].symbols, title: "Formats", symbol: "arrow.triangle.2.circlepath", choice: .wheel(.convert)),
            .init(keys: settings.wheelKeys[.tools].symbols, title: "Tools", symbol: "wrench.and.screwdriver", choice: .wheel(.tools)),
            .init(keys: settings.wheelKeys[.actions].symbols, title: "File actions", symbol: "folder", choice: .wheel(.actions)),
        ]
        for (index, recipe) in Self.recipes(for: files, in: settings.recipes).enumerated() {
            var problem: String?
            if case .unavailable(let reason) = availability(.recipe(recipe), files) { problem = reason }
            entries.append(.init(keys: "\(index + 1)", title: recipe.name, symbol: recipe.symbol, choice: .recipe(recipe), problem: problem))
        }
        if let last = settings.lastAction {
            var problem: String?
            if case .unavailable(let reason) = availability(last, files) { problem = reason }
            entries.append(.init(
                keys: settings.pinwheelKey.title, title: "Again: \(title(of: last))", symbol: "arrow.clockwise",
                choice: .again(last), problem: problem
            ))
        }
        model.entries = entries
    }

    private func showProblem(_ missing: FrontFiles.Missing) {
        model.entries = []
        model.headline = "Pinwheel"
        model.symbol = "questionmark.circle"
        switch missing {
        case .nothingSelected:
            model.message = "Select files in Finder first"
            model.detail = "Then \(settings.pinwheelKey.title), and a wheel's keys."
        case .noDocument(let app):
            model.message = "\(app) has no file open"
            model.detail = "Select files in Finder, or open a document, then \(settings.pinwheelKey.title)."
        case .finderNotAllowed:
            model.message = "Pinwheel may not ask Finder"
            model.detail = "Allow it in System Settings › Privacy & Security › Automation › Pinwheel › Finder."
        }
        showCard()
        generation += 1
        let current = generation
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard current == self.generation, self.state == .idle else { return }
            self.hideCard()
        }
    }

    private func showCard() {
        guard showsOnScreen else { return }
        card.show(at: NSEvent.mouseLocation)
    }

    private func hideCard() {
        guard showsOnScreen else { return }
        card.hide()
    }
}

/// The small card ⌥§ shows when you pause: the keys for each wheel, the
/// custom actions' numbers, and "again".
final class HintCard {
    private let model: PinwheelKeyModel
    private let settings: SettingsStore
    private var panel: GlassPanel?
    /// Counts shows and hides, so a late hide doesn't take away a new card.
    private var shown = 0

    init(model: PinwheelKeyModel, settings: SettingsStore) {
        self.model = model
        self.settings = settings
    }

    func show(at point: NSPoint) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        shown += 1
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 280, height: 200)
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        if let bounds = screen?.visibleFrame.insetBy(dx: 8, dy: 8) {
            origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
            origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        shown += 1
        let current = shown
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 0 }
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard current == self.shown else { return }  // shown again meanwhile
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> GlassPanel {
        let panel = HintPanel(size: NSSize(width: 280, height: 200), defer: true)
        let hosting = NSHostingView(rootView: HintCardView(model: model, settings: settings))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        return panel
    }
}

private final class HintPanel: GlassPanel {
    override init(size: NSSize, defer flag: Bool) {
        super.init(size: size, defer: flag)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct HintCardView: View {
    var model: PinwheelKeyModel
    var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.headline, systemImage: model.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let message = model.message {
                VStack(alignment: .leading, spacing: 3) {
                    Text(message).font(.system(size: 14, weight: .semibold))
                    if let detail = model.detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !model.entries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.entries) { entry in
                        Button { model.onChoose(entry.choice) } label: {
                            HStack(spacing: 10) {
                                Text(entry.keys)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .frame(minWidth: 34, alignment: .center)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                                Image(systemName: entry.symbol).frame(width: 16)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(entry.title).lineLimit(1)
                                    if let problem = entry.problem {
                                        Text(problem).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 13))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(entry.problem == nil ? 1 : 0.5)
                        .disabled(entry.problem != nil)
                    }
                }
                Text("Hold the keys, or click. Esc closes.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .glassSurface(settings.glassLevel, cornerRadius: 16)
    }
}
