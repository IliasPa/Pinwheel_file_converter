import AppKit
import PinwheelCore

/// Connects the parts: drag detection → wheel → jobs → progress window,
/// plus the menu, Settings and notifications.
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = SettingsStore()
    private let recents = RecentsStore()
    private let launch = LaunchAtLogin()
    private let permission = AccessibilityPermission()
    private let dragMonitor = DragMonitor()
    private let hotCorners = HotCornerMonitor()
    private let jobs = JobQueue()
    private let history = UndoHistory()
    private let services = ServicesProvider()
    private let commands = CommandCenter()
    private let fileActions = FileActions()
    private lazy var wheel = WheelController(settings: settings)
    private lazy var progress = ProgressController(queue: jobs, settings: settings)
    private lazy var notifier = Notifier()
    private lazy var editors = EditorCoordinator(settings: settings)
    private lazy var shelf = ShelfController(settings: settings)
    private lazy var clipboard = ClipboardController(settings: settings)
    private lazy var screenshots = ScreenshotController(settings: settings)
    private let newFiles = NewFileService()
    private lazy var pinwheelKey = PinwheelKeyController(settings: settings)
    private lazy var emailer = Emailer(settings: settings)
    private let folderWatcher = FolderWatcher()
    private var settingsState: SettingsViewState?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    /// Counts closings of Settings, so only the latest one frees it.
    private var settingsClosings = 0
    private var feedbackWindow: FeedbackWindowController?

    override public init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        let permission = self.permission
        let settings = self.settings
        menuBar = MenuBarController(
            actions: .init(
                showSettings: { [weak self] in self?.showSettings() },
                showProgress: { [weak self] in self?.progress.show() },
                showFFmpegHelp: { [weak self] in self?.showFFmpegHelp() },
                showFeedback: { [weak self] in self?.showFeedback() },
                toggleShelf: { [weak self] in self?.shelf.toggle() },
                showClipboard: { [weak self] in self?.clipboard.show() },
                capture: { [weak self] mode, editing in self?.screenshots.capture(mode, editing: editing) },
                closePins: { [weak self] in self?.screenshots.closePins() },
                useScreenshot: { [weak self] entry in self?.clipboard.use(entry) },
                editScreenshot: { [weak self] entry in self?.editors.open(.markup, files: [SourceFile(url: entry.url)]) },
                quit: { NSApp.terminate(nil) }
            ),
            shelfCount: { [weak self] in self?.shelf.model.items.count ?? 0 },
            clipboardShortcut: { settings.clipboardEnabled ? settings.clipboardShortcut : nil },
            screenshotShortcuts: { settings.screenshotsEnabled ? settings.screenshotShortcuts : nil },
            pinCount: { [weak self] in self?.screenshots.pinCount ?? 0 },
            screenshotHistory: { [weak self] in self?.screenshots.history },
            recents: recents,
            history: history,
            launch: launch,
            isTrusted: {
                permission.refresh()
                return permission.isTrusted
            },
            hasFFmpeg: { settings.ffmpegURL != nil }
        )

        dragMonitor.onShow = { [weak self] urls, mode, location in
            self?.wheel.show(urls: urls, mode: mode, at: location)
        }
        dragMonitor.onModeChange = { [weak self] mode in
            self?.wheel.setMode(mode)
        }
        dragMonitor.onHide = { [weak self] dragEnded in
            // After a mouse-up, wait a moment so a drop on the wheel can land first.
            self?.wheel.hide(after: dragEnded ? 0.35 : 0)
        }
        dragMonitor.keys = { settings.wheelKeys }
        dragMonitor.keepsOpen = { settings.keepWheelOpen }
        dragMonitor.start()

        hotCorners.apps = { settings.hotCornerApps }
        hotCorners.isEnabled = { settings.hotCornersEnabled }
        hotCorners.delay = { settings.hotCornerDelay }
        hotCorners.skipsFullScreen = { settings.hotCornersSkipFullScreen }
        hotCorners.start()

        let availability: (WheelAction, [SourceFile]) -> Availability = { action, files in
            ConversionEngine.availability(
                of: action, for: files, ffmpegAvailable: settings.ffmpegURL != nil, cwebpAvailable: settings.cwebpURL != nil
            )
        }
        wheel.availability = availability
        wheel.onDismiss = { [weak self] in self?.dragMonitor.dismiss() }
        wheel.onDrop = { [weak self] files, action in
            self?.perform(action, on: files)
        }
        wheel.onClosed = { [weak self] in self?.pinwheelKey.wheelClosed() }

        // ⌥§: the wheels for the files selected in Finder, without dragging.
        pinwheelKey.showWheel = { [weak self] files, mode in
            self?.wheel.showForClick(urls: files.map(\.url), mode: mode, at: NSEvent.mouseLocation, keysTakenElsewhere: true)
        }
        pinwheelKey.switchWheel = { [weak self] mode in self?.wheel.setMode(mode) }
        pinwheelKey.wheelKey = { [weak self] code in self?.wheel.handleKey(code) }
        pinwheelKey.closeWheel = { [weak self] in self?.wheel.hide() }
        pinwheelKey.perform = { [weak self] files, action in self?.perform(action, on: files) }
        pinwheelKey.availability = availability
        settings.onPinwheelKeyChange = { [weak self] in self?.pinwheelKey.apply() }
        pinwheelKey.apply()

        // Email…: the copies are jobs; the email opens when they're done.
        emailer.enqueue = { [weak self] requests in self?.jobs.enqueue(requests, label: "Email") ?? UUID() }
        emailer.showWindow = { [weak self] controller in self?.editors.present(controller) }
        fileActions.onEmail = { [weak self] urls in self?.emailer.start(urls.map(SourceFile.init)) }
        EmailCopies.tidy()
        ReceivedFiles.tidy()

        // Watched folders: new files there are done by themselves.
        folderWatcher.enqueue = { [weak self] files, action in self?.jobs.enqueue(files: files, action: action) ?? UUID() }
        folderWatcher.availability = availability
        settings.onWatchedFoldersChange = { [weak self] in self?.folderWatcher.apply(settings.watchedFolders) }
        folderWatcher.apply(settings.watchedFolders)

        fileActions.terminalApp = { settings.terminalApp }
        fileActions.onMoved = { [weak self] moves in self?.history.recordMove(moves) }
        fileActions.onShelf = { [weak self] urls in self?.shelf.add(urls) }
        editors.enqueue = { [weak self] files, action, parameters in
            self?.jobs.enqueue(files: files, action: action, parameters: parameters)
        }
        editors.enqueueRequests = { [weak self] requests in
            self?.jobs.enqueue(requests)
        }
        editors.onRenamed = { [weak self] moves in
            self?.history.recordRename(moves)
        }

        // Finder's right-click menu ("Services"): the wheel, to click, or Rename.
        services.showWheel = { [weak self] urls, mode in
            self?.wheel.showForClick(urls: urls, mode: mode, at: NSEvent.mouseLocation)
        }
        services.openEditor = { [weak self] editor, urls in
            self?.editors.open(editor, files: urls.map(SourceFile.init))
        }
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()

        // The `pinwheel` command (Terminal, Shortcuts).
        commands.enqueue = { [weak self] files, action, parameters in
            self?.jobs.enqueue(files: files, action: action, parameters: parameters) ?? UUID()
        }
        commands.showWheel = { [weak self] urls, mode in
            self?.wheel.showForClick(urls: urls, mode: mode, at: NSEvent.mouseLocation)
        }
        commands.openEditor = { [weak self] editor, files in
            self?.editors.open(editor, files: files)
        }
        commands.addToShelf = { [weak self] urls in self?.shelf.add(urls) }
        commands.email = { [weak self] urls in self?.emailer.start(urls.map(SourceFile.init)) }

        // The clipboard history: kept as things are copied, shown with its shortcut.
        clipboard.onOpenSettings = { [weak self] in self?.showSettings(pane: .clipboard) }
        settings.onClipboardChange = { [weak self] in self?.clipboard.apply() }
        clipboard.apply()
        // Screenshots: the shortcuts, and the editor they open (the wheel's own).
        screenshots.onEdit = { [weak self] url in self?.editors.open(.markup, files: [SourceFile(url: url)]) }
        menuBar?.isRecording = { [weak self] in self?.screenshots.isRecording ?? false }
        screenshots.onEditRecording = { [weak self] url in self?.editors.open(.trim, files: [SourceFile(url: url)]) }
        clipboard.model.screenshots = screenshots.history
        clipboard.model.onEditScreenshot = { [weak self] entry in
            self?.clipboard.hide()
            self?.editors.open(.markup, files: [SourceFile(url: entry.url)])
        }
        screenshots.onNeedsPermission = { [weak self] in self?.showSettings(pane: .screenshots) }
        settings.onScreenshotChange = { [weak self] in self?.screenshots.apply() }
        screenshots.apply()
        // Finder's right-click › New File: the extension asks, Pinwheel makes the file.
        newFiles.entries = { settings.newFileMenu }
        newFiles.name = { settings.newFileName }
        settings.onNewFileMenuChange = { [weak self] in self?.newFiles.writeMenu() }
        newFiles.start()
        commands.recipes = { settings.recipes }
        commands.availability = availability
        commands.start()
        jobs.optionsProvider = { settings.conversionOptions }
        jobs.concurrency = { settings.concurrencyLimit }
        jobs.runner = .bundled
        jobs.shouldTrashOriginals = { settings.moveOriginalToTrash }
        jobs.actionLabel = { action in action.title(in: .tools, options: settings.conversionOptions) }
        jobs.onChange = { [weak self] in
            self?.progress.jobsChanged()
        }
        jobs.onBatchFinished = { [weak self] batch in
            self?.batchFinished(batch)
        }

        // Re-register the event monitors once macOS grants the permission.
        permission.onChange = { [weak self] trusted in
            if trusted { self?.dragMonitor.start() }
        }
        permission.startWatching()
        // First launch (or the permission went missing): Settings explains it.
        if !permission.isTrusted {
            showSettings()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        dragMonitor.stop()
        hotCorners.stop()
        newFiles.stop()
        folderWatcher.stop()
    }

    // MARK: - Private

    /// What a wedge does with the files (a drop, a click, ⌥§): a job, a
    /// window that asks first, or a Finder chore. ⌥§ twice does it again.
    private func perform(_ action: WheelAction, on files: [SourceFile]) {
        settings.lastAction = action
        switch action {
        case .open(let editor):
            // "Crop…", "Info…" and friends ask first, in a window.
            editors.open(editor, files: files)
        case .file(let fileAction):
            fileActions.perform(fileAction, on: files.map(\.url))
        default:
            jobs.enqueue(files: files, action: action)
        }
    }

    /// Remembers what worked, shows it in Finder, and sends a notification
    /// for long conversions. Failures stay listed in the progress window.
    private func batchFinished(_ batch: [Job]) {
        // An email's copies open in the email; a watched folder's results
        // stay quietly in their folder.
        let id = batch.first?.batch ?? UUID()
        let forEmail = emailer.owns(id)
        let watched = folderWatcher.owns(id)
        emailer.batchFinished(batch)
        folderWatcher.batchFinished(batch)
        guard !forEmail else {
            commands.batchFinished(batch)
            return
        }
        for job in batch where job.state == .finished {
            recents.add(job.outputs, action: job.actionLabel)
        }
        history.record(batch: batch)
        commands.batchFinished(batch)
        let outputs = batch.flatMap(\.outputs)
        if settings.revealInFinder && !outputs.isEmpty && !watched {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        if settings.notifyWhenDone {
            notifier.batchFinished(batch)
        }
    }

    private func showSettings(pane: SettingsPane? = nil) {
        if settingsWindow == nil {
            let state = SettingsViewState()
            settingsState = state
            let view = SettingsView(
                settings: settings,
                launch: launch,
                permission: permission,
                state: state,
                onShowDemo: { [weak self] in
                    self?.wheel.showDemo(avoiding: self?.settingsWindow?.window?.frame)
                },
                onShowFFmpegHelp: { [weak self] in self?.showFFmpegHelp() },
                clipboard: clipboard,
                screenshots: screenshots,
                pinwheelKey: pinwheelKey
            )
            settingsWindow = SettingsWindowController(view: view) { [weak self] in
                // Kept for a minute, so opening it again is instant, then
                // freed (its memory goes back to macOS).
                guard let self else { return }
                settingsClosings += 1
                let closing = settingsClosings
                Task {
                    try? await Task.sleep(for: .seconds(60))
                    // Reopened (and perhaps closed again) meanwhile: not yet.
                    guard closing == self.settingsClosings, self.settingsWindow?.window?.isVisible != true else { return }
                    self.settingsWindow = nil
                }
            }
        }
        if let pane { settingsState?.pane = pane }
        settingsWindow?.present()
    }

    private func showFeedback() {
        if feedbackWindow?.window?.isVisible != true {
            let model = FeedbackModel(email: settings.feedbackEmail)
            model.onSent = { [weak self] email in self?.settings.feedbackEmail = email }
            feedbackWindow = FeedbackWindowController(model: model)
        }
        feedbackWindow?.present()
    }

    private func showFFmpegHelp() {
        let alert = NSAlert()
        alert.messageText = "ffmpeg isn't installed"
        alert.informativeText = """
            Pinwheel uses the free tool ffmpeg for MP3 files, GIFs made from videos, \
            and MKV, WebM, AVI or OGG files. Everything else works without it.

            To install it:
            1. Open Terminal (Applications › Utilities).
            2. Paste the command below and press Return:
                  \(FFmpeg.installCommand)
            3. Wait until it finishes. Pinwheel finds it by itself, with no restart needed.

            No Homebrew yet? Get it first at brew.sh.
            """
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Close")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(FFmpeg.installCommand, forType: .string)
        }
    }
}
