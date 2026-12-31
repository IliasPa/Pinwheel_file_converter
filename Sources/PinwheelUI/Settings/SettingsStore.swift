import Foundation
import Observation
import PinwheelCore

/// Where new files go, as chosen in Settings.
enum SaveLocationChoice: String, CaseIterable {
    case nextToOriginal, downloads, custom

    var title: String {
        switch self {
        case .nextToOriginal: "Next to the original"
        case .downloads: "In Downloads"
        case .custom: "In a folder I choose"
        }
    }
}

/// How firmly the trackpad taps when the pointer moves onto a wedge.
enum Vibration: String, CaseIterable {
    case off, low, high

    var title: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .high: "High"
        }
    }
}

/// Which engine reads text in pictures and scanned pages.
enum TextRecognitionChoice: String, CaseIterable {
    case automatic, apple, tesseract

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .apple: "Apple (built in)"
        case .tesseract: "Tesseract"
        }
    }
}

/// What opens a copy's preview in the clipboard history.
enum ClipPreviewTrigger: String, CaseIterable {
    case holdOrSpace, hold, space

    var title: String {
        switch self {
        case .holdOrSpace: "Press and hold, or Space"
        case .hold: "Press and hold"
        case .space: "Space"
        }
    }

    var byHolding: Bool { self != .space }
    var bySpace: Bool { self != .hold }
}

/// Saved rename rules, offered again in the Rename window.
struct RenamePreset: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var rules: [RenameRule]
}

/// Every setting, saved in the app's preferences as soon as it changes.
@Observable
final class SettingsStore {
    private enum Key: String {
        case glassLevel, vibration, hoverSound, hoverSoundName, hoverSoundVolume
        /// Before 1.3: vibration on or off.
        case hapticFeedback
        case showProgressWindow, revealInFinder, moveOriginalToTrash, notifyWhenDone
        case saveLocation, customFolderPath
        case jpegQuality, heicQuality, compressQuality, resize, combineImagesIntoOnePDF, pdfDPI, pdfPagesAsPictures
        case videoQuality, videoMaxSize, audioBitRate, gifWidth, gifFPS, gifMaxSeconds
        case maxConcurrentJobs, ffmpegPath
        case hiddenTools, knownTools, hiddenFormats
        case wheelKeys, keepWheelOpen, hiddenActions, terminalApp
        case webpQuality, avifQuality
        case textRecognition
        case clipboardEnabled, clipboardShortcut, clipboardLimit, clipboardPastes, clipboardPreview, clipboardActions
        case jpegBackground, subtitleTimes
        case hotCornersEnabled, hotCornerApps, hotCornerDelay, hotCornersSkipFullScreen
        case screenshotsEnabled, screenshotShortcuts, screenshotAfter, screenshotCopy, screenshotFormat, screenshotDelay, screenshotFolder, screenshotWindowShadow, screenshotCursor, screenshotFullResolution
        case recordingFramesPerSecond, recordingSound, recordingMicrophone, recordingShowsClicks, recordingCountdown
        case newFileName
        case pinwheelKeyEnabled, pinwheelKey, emailLimit, emailAsJPEG
    }

    @ObservationIgnored private let defaults: UserDefaults

    // Appearance and feedback
    var glassLevel: GlassLevel { didSet { save(glassLevel.rawValue, .glassLevel) } }
    var vibration: Vibration { didSet { save(vibration.rawValue, .vibration) } }
    var hoverSound: Bool { didSet { save(hoverSound, .hoverSound) } }
    var hoverSoundName: String { didSet { save(hoverSoundName, .hoverSoundName) } }
    /// 0...1
    var hoverSoundVolume: Double { didSet { save(hoverSoundVolume, .hoverSoundVolume) } }

    // After converting
    var showProgressWindow: Bool { didSet { save(showProgressWindow, .showProgressWindow) } }
    var revealInFinder: Bool { didSet { save(revealInFinder, .revealInFinder) } }
    /// After a successful conversion, put the original file in the Trash.
    var moveOriginalToTrash: Bool { didSet { save(moveOriginalToTrash, .moveOriginalToTrash) } }
    /// A macOS notification when a conversion took 10 seconds or more.
    var notifyWhenDone: Bool { didSet { save(notifyWhenDone, .notifyWhenDone) } }
    var saveLocation: SaveLocationChoice { didSet { save(saveLocation.rawValue, .saveLocation) } }
    var customFolderPath: String { didSet { save(customFolderPath, .customFolderPath) } }

    // Images and PDFs
    var jpegQuality: Double { didSet { save(jpegQuality, .jpegQuality) } }
    /// "#RRGGBB": what see-through parts become in a JPEG.
    var jpegBackground: String { didSet { save(jpegBackground, .jpegBackground) } }
    var heicQuality: Double { didSet { save(heicQuality, .heicQuality) } }
    var webpQuality: Double { didSet { save(webpQuality, .webpQuality) } }
    var avifQuality: Double { didSet { save(avifQuality, .avifQuality) } }
    var compressQuality: Double { didSet { save(compressQuality, .compressQuality) } }
    var resize: ResizeOption { didSet { save(resize.rawValue, .resize) } }
    var combineImagesIntoOnePDF: Bool { didSet { save(combineImagesIntoOnePDF, .combineImagesIntoOnePDF) } }
    /// PDFs into Word, Pages, EPUB and HTML: pages as pictures, not text.
    var pdfPagesAsPictures: Bool { didSet { save(pdfPagesAsPictures, .pdfPagesAsPictures) } }
    var pdfDPI: Int { didSet { save(pdfDPI, .pdfDPI) } }

    // Video and audio
    var videoQuality: VideoQuality { didSet { save(videoQuality.rawValue, .videoQuality) } }
    var videoMaxSize: VideoMaxSize { didSet { save(videoMaxSize.rawValue, .videoMaxSize) } }
    /// kbps
    var audioBitRate: Int { didSet { save(audioBitRate, .audioBitRate) } }
    var gifWidth: Int { didSet { save(gifWidth, .gifWidth) } }
    var gifFPS: Int { didSet { save(gifFPS, .gifFPS) } }
    /// 0 means no limit.
    var gifMaxSeconds: Int { didSet { save(gifMaxSeconds, .gifMaxSeconds) } }
    /// Subtitles into text keep each one's start time.
    var subtitleTimes: Bool { didSet { save(subtitleTimes, .subtitleTimes) } }

    // System
    /// Files converted at the same time; 0 means automatic.
    var maxConcurrentJobs: Int { didSet { save(maxConcurrentJobs, .maxConcurrentJobs) } }
    /// Empty means "find ffmpeg automatically".
    var ffmpegPath: String { didSet { save(ffmpegPath, .ffmpegPath) } }

    // The wheels
    /// Tools left off the Option+Shift wheel ("image:tool.stripMetadata").
    var hiddenTools: Set<String> { didSet { save(Array(hiddenTools).sorted(), .hiddenTools) } }
    /// Formats left off the Shift wheel ("image:convert.tiff").
    var hiddenFormats: Set<String> { didSet { save(Array(hiddenFormats).sorted(), .hiddenFormats) } }
    /// File actions left off their wheel ("file.airDrop").
    var hiddenActions: Set<String> { didSet { save(Array(hiddenActions).sorted(), .hiddenActions) } }
    /// The keys that open each wheel while dragging.
    var wheelKeys: WheelKeys { didSet { save(Self.stored(wheelKeys), .wheelKeys) } }
    /// The wheel stays open after the keys are let go, until a drop or Esc.
    var keepWheelOpen: Bool { didSet { save(keepWheelOpen, .keepWheelOpen) } }
    /// The app the "Terminal" file action opens (a bundle identifier).
    var terminalApp: String { didSet { save(terminalApp, .terminalApp) } }
    /// Custom actions, each on its kind's tools wheel.
    var recipes: [Recipe] { didSet { saveJSON(recipes, Self.recipesKey) } }
    /// Rename rules saved under a name.
    var renamePresets: [RenamePreset] { didSet { saveJSON(renamePresets, Self.renamePresetsKey) } }
    /// Finder's right-click › New File: what's in it, in order.
    var newFileMenu: [NewFileEntry] {
        didSet {
            saveJSON(newFileMenu, Self.newFileMenuKey)
            onNewFileMenuChange()
        }
    }
    @ObservationIgnored var onNewFileMenuChange: () -> Void = {}
    /// One name for every new file, as a Rename pattern ("Untitled",
    /// "{today} Notes"); empty: each kind's usual name.
    var newFileName: String { didSet { save(newFileName, .newFileName) } }

    // ⌥§, Pinwheel's own key
    /// ⌥§ then a wheel's keys opens that wheel for the files selected in Finder.
    var pinwheelKeyEnabled: Bool {
        didSet {
            save(pinwheelKeyEnabled, .pinwheelKeyEnabled)
            onPinwheelKeyChange()
        }
    }
    var pinwheelKey: KeyShortcut {
        didSet {
            save(pinwheelKey.stored, .pinwheelKey)
            onPinwheelKeyChange()
        }
    }
    @ObservationIgnored var onPinwheelKeyChange: () -> Void = {}

    // Email…
    /// How big an email may be, all attachments together, in megabytes.
    var emailLimit: Double { didSet { save(emailLimit, .emailLimit) } }
    static let emailLimits: [(megabytes: Double, hint: String)] = [(10, "Most work email"), (20, "Outlook, iCloud"), (25, "Gmail")]
    /// HEIC photos become JPEG in an email, so every computer opens them.
    var emailAsJPEG: Bool { didSet { save(emailAsJPEG, .emailAsJPEG) } }

    /// Folders where new files are done by themselves (a format, a tool or a custom action).
    var watchedFolders: [WatchedFolder] {
        didSet {
            saveJSON(watchedFolders, Self.watchedFoldersKey)
            onWatchedFoldersChange()
        }
    }
    @ObservationIgnored var onWatchedFoldersChange: () -> Void = {}

    // The clipboard history
    var clipboardEnabled: Bool {
        didSet {
            save(clipboardEnabled, .clipboardEnabled)
            onClipboardChange()
        }
    }
    /// Opens the history from any app.
    var clipboardShortcut: KeyShortcut {
        didSet {
            save(clipboardShortcut.stored, .clipboardShortcut)
            onClipboardChange()
        }
    }
    /// Copies kept besides the favorites.
    var clipboardLimit: Int {
        didSet {
            save(clipboardLimit, .clipboardLimit)
            onClipboardChange()
        }
    }
    static let clipboardLimits = [50, 100, 200, 500, 1000]
    /// Choosing a copy pastes it where you're typing (else it's only copied).
    var clipboardPastes: Bool { didSet { save(clipboardPastes, .clipboardPastes) } }
    /// What opens a copy's preview.
    var clipboardPreview: ClipPreviewTrigger { didSet { save(clipboardPreview.rawValue, .clipboardPreview) } }
    /// The small buttons under each copy (plain text, clean links…).
    var clipboardActions: Bool { didSet { save(clipboardActions, .clipboardActions) } }
    /// The clipboard history follows its settings at once.
    @ObservationIgnored var onClipboardChange: () -> Void = {}

    // Hot corners
    /// Resting the pointer in a screen corner opens its app.
    var hotCornersEnabled: Bool { didSet { save(hotCornersEnabled, .hotCornersEnabled) } }
    /// The app each corner opens.
    var hotCornerApps: HotCornerApps { didSet { save(hotCornerApps.stored, .hotCornerApps) } }
    var hotCornerDelay: HotCornerDelay { didSet { save(hotCornerDelay.rawValue, .hotCornerDelay) } }
    /// Corners do nothing while a game or a full-screen app is in front.
    var hotCornersSkipFullScreen: Bool { didSet { save(hotCornersSkipFullScreen, .hotCornersSkipFullScreen) } }

    // Screenshots
    var screenshotsEnabled: Bool {
        didSet {
            save(screenshotsEnabled, .screenshotsEnabled)
            onScreenshotChange()
        }
    }
    /// The keys for each way to take one.
    var screenshotShortcuts: [ScreenshotMode: KeyShortcut] {
        didSet {
            save(Self.stored(screenshotShortcuts), .screenshotShortcuts)
            onScreenshotChange()
        }
    }
    var screenshotAfter: ScreenshotAfter { didSet { save(screenshotAfter.rawValue, .screenshotAfter) } }
    /// PNG, JPEG or HEIC.
    var screenshotFormat: ScreenshotFormat { didSet { save(screenshotFormat.rawValue, .screenshotFormat) } }
    /// Every screenshot is also copied, ready to paste.
    var screenshotCopy: Bool { didSet { save(screenshotCopy, .screenshotCopy) } }
    /// Seconds to wait before the picture is taken: 0, 3, 5 or 10.
    var screenshotDelay: Int { didSet { save(screenshotDelay, .screenshotDelay) } }
    static let screenshotDelays = [0, 3, 5, 10]
    /// Empty: where macOS keeps its own screenshots (the Desktop, usually).
    var screenshotFolderPath: String { didSet { save(screenshotFolderPath, .screenshotFolder) } }
    /// A window's soft shadow comes along.
    var screenshotWindowShadow: Bool { didSet { save(screenshotWindowShadow, .screenshotWindowShadow) } }
    /// Draw the mouse pointer in screenshots.
    var screenshotCursor: Bool { didSet { save(screenshotCursor, .screenshotCursor) } }
    /// Keep a Retina screen's full pixels (off: 1×, the size you see on screen).
    var screenshotFullResolution: Bool { didSet { save(screenshotFullResolution, .screenshotFullResolution) } }
    /// Screen recordings: 30 or 60 frames a second.
    var recordingFramesPerSecond: Int { didSet { save(recordingFramesPerSecond, .recordingFramesPerSecond) } }
    /// Record the Mac's own sound.
    var recordingSound: Bool { didSet { save(recordingSound, .recordingSound) } }
    var recordingMicrophone: Bool { didSet { save(recordingMicrophone, .recordingMicrophone) } }
    /// A ring where you click.
    var recordingShowsClicks: Bool { didSet { save(recordingShowsClicks, .recordingShowsClicks) } }
    /// Seconds counted down before a recording starts (0: right away).
    var recordingCountdown: Int { didSet { save(recordingCountdown, .recordingCountdown) } }
    static let recordingCountdowns = [0, 3, 5, 10]
    /// Shortcuts follow their settings at once.
    @ObservationIgnored var onScreenshotChange: () -> Void = {}

    /// Where screenshots are saved.
    var screenshotFolder: URL {
        if !screenshotFolderPath.isEmpty { return URL(fileURLWithPath: screenshotFolderPath) }
        let system = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        if let system, !system.isEmpty { return URL(fileURLWithPath: (system as NSString).expandingTildeInPath) }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// The area last captured, so "again" can repeat it.
    var lastScreenshotArea: NSRect? {
        get {
            guard let numbers = defaults.array(forKey: Self.lastScreenshotAreaKey) as? [Double], numbers.count == 4 else { return nil }
            return NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
        set {
            defaults.set(newValue.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }, forKey: Self.lastScreenshotAreaKey)
        }
    }

    private static let lastScreenshotAreaKey = "lastScreenshotArea"

    private static func stored(_ shortcuts: [ScreenshotMode: KeyShortcut]) -> [String: [String: Any]] {
        Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value.stored) })
    }

    private static func screenshotShortcuts(from saved: [String: Any]?) -> [ScreenshotMode: KeyShortcut] {
        var shortcuts: [ScreenshotMode: KeyShortcut] = [:]
        for mode in ScreenshotMode.allCases {
            shortcuts[mode] = KeyShortcut(stored: saved?[mode.rawValue] as? [String: Any]) ?? mode.defaultShortcut
        }
        return shortcuts
    }

    /// Once: saved screenshot keys move to the numbers that came with 2.6.2.
    private static func renumberScreenshots(in defaults: UserDefaults) {
        let done = "screenshotNumbersInOrder"
        guard !defaults.bool(forKey: done) else { return }
        defaults.set(true, forKey: done)
        guard let saved = defaults.dictionary(forKey: Key.screenshotShortcuts.rawValue) else { return }
        // Only what was really saved: the defaults have the new numbers already.
        let keys = saved.reduce(into: [ScreenshotMode: KeyShortcut]()) { result, entry in
            if let mode = ScreenshotMode(rawValue: entry.key) { result[mode] = KeyShortcut(stored: entry.value as? [String: Any]) }
        }
        defaults.set(stored(ScreenshotMode.renumbered(keys)), forKey: Key.screenshotShortcuts.rawValue)
    }

    // Text recognition
    var textRecognition: TextRecognitionChoice { didSet { save(textRecognition.rawValue, .textRecognition) } }
    /// Bumped when a language file is added, so views showing what's installed refresh.
    var languagesChanged = 0

    private static let factory = ConversionOptions()

    private static var defaultValues: [Key: Any] {
        let factory = Self.factory
        return [
            .glassLevel: GlassLevel.defaultLevel.rawValue,
            .vibration: Vibration.high.rawValue,
            .hoverSound: true,
            .hoverSoundName: "Tink",
            .hoverSoundVolume: 0.5,
            .showProgressWindow: true,
            .revealInFinder: true,
            .moveOriginalToTrash: false,
            .notifyWhenDone: true,
            .saveLocation: SaveLocationChoice.nextToOriginal.rawValue,
            .customFolderPath: "",
            .jpegQuality: factory.jpegQuality,
            .jpegBackground: factory.jpegBackground,
            .subtitleTimes: factory.subtitleTimes,
            .heicQuality: factory.heicQuality,
            .webpQuality: factory.webpQuality,
            .avifQuality: factory.avifQuality,
            .compressQuality: factory.compressQuality,
            .resize: factory.resize.rawValue,
            .combineImagesIntoOnePDF: factory.combineImagesIntoOnePDF,
            .pdfPagesAsPictures: factory.pdfPagesAsPictures,
            .pdfDPI: Int(factory.pdfDPI),
            .videoQuality: factory.videoQuality.rawValue,
            .videoMaxSize: factory.videoMaxSize.rawValue,
            .audioBitRate: factory.audioBitRate / 1000,
            .gifWidth: factory.gifWidth,
            .gifFPS: factory.gifFPS,
            .gifMaxSeconds: factory.gifMaxSeconds ?? 0,
            .maxConcurrentJobs: 0,
            .ffmpegPath: "",
            .hiddenTools: Array(FormatCatalog.defaultHidden).sorted(),
            .hiddenFormats: [String](),
            .hiddenActions: [String](),
            .wheelKeys: stored(.standard),
            .keepWheelOpen: false,
            .terminalApp: TerminalApp.terminal.rawValue,
            .newFileName: "",
            .pinwheelKeyEnabled: true,
            .pinwheelKey: KeyShortcut.pinwheel.stored,
            .emailLimit: 20.0,
            .emailAsJPEG: true,
            .textRecognition: TextRecognitionChoice.automatic.rawValue,
            .clipboardEnabled: true,
            .clipboardShortcut: KeyShortcut.clipboard.stored,
            .clipboardLimit: 200,
            .clipboardPastes: true,
            .clipboardPreview: ClipPreviewTrigger.holdOrSpace.rawValue,
            .clipboardActions: true,
            .hotCornersEnabled: true,
            .hotCornerApps: [String: String](),
            .hotCornerDelay: HotCornerDelay.short.rawValue,
            .hotCornersSkipFullScreen: true,
            .screenshotsEnabled: true,
            .screenshotShortcuts: stored(Dictionary(uniqueKeysWithValues: ScreenshotMode.allCases.map { ($0, $0.defaultShortcut) })),
            .screenshotAfter: ScreenshotAfter.nothing.rawValue,
            .screenshotCopy: true,
            .screenshotFormat: ScreenshotFormat.png.rawValue,
            .screenshotDelay: 0,
            .screenshotFolder: "",
            .screenshotWindowShadow: false,
            .screenshotCursor: false,
            .screenshotFullResolution: true,
            .recordingFramesPerSecond: 30,
            .recordingSound: true,
            .recordingMicrophone: false,
            .recordingShowsClicks: true,
            .recordingCountdown: 0,
        ]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: Dictionary(uniqueKeysWithValues: Self.defaultValues.map { ($0.key.rawValue, $0.value) }))
        func string(_ key: Key) -> String { defaults.string(forKey: key.rawValue) ?? "" }

        glassLevel = GlassLevel(rawValue: defaults.integer(forKey: Key.glassLevel.rawValue)) ?? .defaultLevel
        if let wasOn = defaults.object(forKey: Key.hapticFeedback.rawValue) as? Bool {
            // The old switch: on felt like today's High.
            defaults.set((wasOn ? Vibration.high : .off).rawValue, forKey: Key.vibration.rawValue)
            defaults.removeObject(forKey: Key.hapticFeedback.rawValue)
        }
        vibration = Vibration(rawValue: string(.vibration)) ?? .high
        hoverSound = defaults.bool(forKey: Key.hoverSound.rawValue)
        hoverSoundName = string(.hoverSoundName)
        hoverSoundVolume = defaults.double(forKey: Key.hoverSoundVolume.rawValue)
        showProgressWindow = defaults.bool(forKey: Key.showProgressWindow.rawValue)
        revealInFinder = defaults.bool(forKey: Key.revealInFinder.rawValue)
        moveOriginalToTrash = defaults.bool(forKey: Key.moveOriginalToTrash.rawValue)
        notifyWhenDone = defaults.bool(forKey: Key.notifyWhenDone.rawValue)
        saveLocation = SaveLocationChoice(rawValue: string(.saveLocation)) ?? .nextToOriginal
        customFolderPath = string(.customFolderPath)
        jpegQuality = defaults.double(forKey: Key.jpegQuality.rawValue)
        jpegBackground = string(.jpegBackground)
        subtitleTimes = defaults.bool(forKey: Key.subtitleTimes.rawValue)
        heicQuality = defaults.double(forKey: Key.heicQuality.rawValue)
        webpQuality = defaults.double(forKey: Key.webpQuality.rawValue)
        avifQuality = defaults.double(forKey: Key.avifQuality.rawValue)
        compressQuality = defaults.double(forKey: Key.compressQuality.rawValue)
        resize = ResizeOption(rawValue: string(.resize)) ?? .half
        combineImagesIntoOnePDF = defaults.bool(forKey: Key.combineImagesIntoOnePDF.rawValue)
        pdfPagesAsPictures = defaults.bool(forKey: Key.pdfPagesAsPictures.rawValue)
        pdfDPI = defaults.integer(forKey: Key.pdfDPI.rawValue)
        videoQuality = VideoQuality(rawValue: string(.videoQuality)) ?? .balanced
        videoMaxSize = VideoMaxSize(rawValue: string(.videoMaxSize)) ?? .original
        audioBitRate = defaults.integer(forKey: Key.audioBitRate.rawValue)
        gifWidth = defaults.integer(forKey: Key.gifWidth.rawValue)
        gifFPS = defaults.integer(forKey: Key.gifFPS.rawValue)
        gifMaxSeconds = defaults.integer(forKey: Key.gifMaxSeconds.rawValue)
        maxConcurrentJobs = defaults.integer(forKey: Key.maxConcurrentJobs.rawValue)
        ffmpegPath = string(.ffmpegPath)
        hiddenTools = Set(defaults.stringArray(forKey: Key.hiddenTools.rawValue) ?? [])
        hiddenFormats = Set(defaults.stringArray(forKey: Key.hiddenFormats.rawValue) ?? [])
        hiddenActions = Set(defaults.stringArray(forKey: Key.hiddenActions.rawValue) ?? [])
        wheelKeys = Self.wheelKeys(from: defaults.dictionary(forKey: Key.wheelKeys.rawValue))
        keepWheelOpen = defaults.bool(forKey: Key.keepWheelOpen.rawValue)
        terminalApp = string(.terminalApp)
        recipes = Self.loadJSON(defaults, Self.recipesKey) ?? []
        renamePresets = Self.loadJSON(defaults, Self.renamePresetsKey) ?? []
        newFileMenu = (Self.loadJSON(defaults, Self.newFileMenuKey) as [NewFileEntry]?).map(NewFileEntry.completed) ?? NewFileEntry.starting
        newFileName = string(.newFileName)
        pinwheelKeyEnabled = defaults.bool(forKey: Key.pinwheelKeyEnabled.rawValue)
        pinwheelKey = KeyShortcut(stored: defaults.dictionary(forKey: Key.pinwheelKey.rawValue)) ?? .pinwheel
        emailLimit = defaults.double(forKey: Key.emailLimit.rawValue) > 0 ? defaults.double(forKey: Key.emailLimit.rawValue) : 20
        emailAsJPEG = defaults.bool(forKey: Key.emailAsJPEG.rawValue)
        watchedFolders = Self.loadJSON(defaults, Self.watchedFoldersKey) ?? []
        textRecognition = TextRecognitionChoice(rawValue: string(.textRecognition)) ?? .automatic
        clipboardEnabled = defaults.bool(forKey: Key.clipboardEnabled.rawValue)
        clipboardShortcut = KeyShortcut(stored: defaults.dictionary(forKey: Key.clipboardShortcut.rawValue)) ?? .clipboard
        clipboardLimit = defaults.integer(forKey: Key.clipboardLimit.rawValue)
        clipboardPastes = defaults.bool(forKey: Key.clipboardPastes.rawValue)
        clipboardPreview = ClipPreviewTrigger(rawValue: string(.clipboardPreview)) ?? .holdOrSpace
        clipboardActions = defaults.bool(forKey: Key.clipboardActions.rawValue)
        hotCornersEnabled = defaults.bool(forKey: Key.hotCornersEnabled.rawValue)
        hotCornerApps = HotCornerApps(stored: defaults.dictionary(forKey: Key.hotCornerApps.rawValue))
        hotCornerDelay = HotCornerDelay(rawValue: defaults.double(forKey: Key.hotCornerDelay.rawValue)) ?? .short
        hotCornersSkipFullScreen = defaults.bool(forKey: Key.hotCornersSkipFullScreen.rawValue)
        screenshotsEnabled = defaults.bool(forKey: Key.screenshotsEnabled.rawValue)
        Self.renumberScreenshots(in: defaults)
        screenshotShortcuts = Self.screenshotShortcuts(from: defaults.dictionary(forKey: Key.screenshotShortcuts.rawValue))
        screenshotAfter = ScreenshotAfter(rawValue: string(.screenshotAfter)) ?? .nothing
        screenshotCopy = defaults.bool(forKey: Key.screenshotCopy.rawValue)
        screenshotFormat = ScreenshotFormat(rawValue: string(.screenshotFormat)) ?? .png
        screenshotDelay = defaults.integer(forKey: Key.screenshotDelay.rawValue)
        screenshotFolderPath = string(.screenshotFolder)
        screenshotWindowShadow = defaults.bool(forKey: Key.screenshotWindowShadow.rawValue)
        screenshotCursor = defaults.bool(forKey: Key.screenshotCursor.rawValue)
        screenshotFullResolution = defaults.bool(forKey: Key.screenshotFullResolution.rawValue)
        recordingFramesPerSecond = [30, 60].contains(defaults.integer(forKey: Key.recordingFramesPerSecond.rawValue))
            ? defaults.integer(forKey: Key.recordingFramesPerSecond.rawValue) : 30
        recordingSound = defaults.bool(forKey: Key.recordingSound.rawValue)
        recordingMicrophone = defaults.bool(forKey: Key.recordingMicrophone.rawValue)
        recordingShowsClicks = defaults.bool(forKey: Key.recordingShowsClicks.rawValue)
        recordingCountdown = max(0, defaults.integer(forKey: Key.recordingCountdown.rawValue))
        placeNewTools()
    }

    /// Tools added by an update join the wheel where there's room. Where
    /// the wheel was arranged by hand and is full, they wait in Settings
    /// (switched off) instead of pushing out a tool that was chosen.
    private func placeNewTools() {
        let everyTool = FileKind.allCases.flatMap { kind in
            FormatCatalog.actions(for: kind, mode: .tools).map { FormatCatalog.hiddenKey(kind, $0) }
        }
        let stored = defaults.stringArray(forKey: Key.knownTools.rawValue)
        var known = Set(stored ?? [])
        if stored == nil {
            // First start of 0.9: a kind still hiding exactly what 0.8 hid by
            // default gets 0.9's choice; the tools before 0.9 are known.
            for kind in FileKind.allCases {
                let mine = hiddenTools.filter { $0.hasPrefix("\(kind.rawValue):") }
                let oldDefault = Self.defaultsBefore09.filter { $0.hasPrefix("\(kind.rawValue):") }
                if mine == oldDefault {
                    hiddenTools.subtract(mine)
                    hiddenTools.formUnion(FormatCatalog.defaultHidden.filter { $0.hasPrefix("\(kind.rawValue):") })
                }
            }
            known = Self.toolsBefore09
        }
        let fresh = everyTool.filter { !known.contains($0) }
        for kind in FileKind.allCases {
            let tools = FormatCatalog.actions(for: kind, mode: .tools).map { FormatCatalog.hiddenKey(kind, $0) }
            var shown = tools.filter { !hiddenTools.contains($0) }
            // The newest go first, so the wheel keeps what it had.
            for key in tools.reversed() where shown.count > FormatCatalog.maxWedges && fresh.contains(key) && shown.contains(key) {
                hiddenTools.insert(key)
                shown.removeAll { $0 == key }
            }
        }
        defaults.set(everyTool.sorted(), forKey: Key.knownTools.rawValue)
    }

    /// What 0.8 hid by default, and every tool it had.
    private static let defaultsBefore09: Set<String> = ["image:tool.stripMetadata", "image:tool.extractText"]
    private static let toolsBefore09: Set<String> = [
        "image:tool.compress", "image:tool.resize", "image:tool.removeBackground", "image:open.crop", "image:open.adjust",
        "image:open.background", "image:open.markup", "image:open.watermark", "image:open.info", "image:tool.stripMetadata",
        "image:tool.extractText", "video:tool.compress", "video:tool.stripMetadata", "video:tool.extractAudio", "video:tool.mute",
        "video:open.trim", "video:open.info", "audio:tool.compress", "audio:tool.stripMetadata", "audio:tool.normalize",
        "audio:open.trim", "audio:open.info", "pdf:tool.compress", "pdf:tool.stripMetadata", "pdf:tool.merge", "pdf:tool.split",
        "pdf:open.organize", "pdf:tool.extractText", "pdf:open.password", "pdf:open.info",
    ]

    /// The ffmpeg to use: the custom path if it works, else the usual places.
    var ffmpegURL: URL? { installed.ffmpeg }
    var pngquantURL: URL? { installed.pngquant }
    var cwebpURL: URL? { installed.cwebp }
    var tesseractURL: URL? { installed.tesseract }

    /// What's on this Mac, looked up again at most every two seconds: a page
    /// of Settings asks hundreds of times while it's drawn, and each answer
    /// searches the disk (or asks macOS where Pages is).
    struct Installed {
        var at: ContinuousClock.Instant
        var ffmpegPath: String
        var ffmpeg, pngquant, cwebp, tesseract: URL?
        var apps: Set<ExternalTool>
    }

    @ObservationIgnored private var installedCache: Installed?

    var installed: Installed {
        let now = ContinuousClock.now
        if let cache = installedCache, now - cache.at < .seconds(2), cache.ffmpegPath == ffmpegPath { return cache }
        let found = Installed(
            at: now, ffmpegPath: ffmpegPath, ffmpeg: FFmpeg.locate(customPath: ffmpegPath),
            pngquant: ExternalTool.pngquant.locate(), cwebp: ExternalTool.cwebp.locate(), tesseract: ExternalTool.tesseract.locate(),
            apps: Set([ExternalTool.pages, .keynote, .numbers].filter { $0.locate() != nil })
        )
        installedCache = found
        return found
    }

    /// Tesseract's languages: in its own folder, plus any Pinwheel downloaded.
    var tesseractLanguages: Set<String> {
        _ = languagesChanged
        guard let program = tesseractURL else { return [] }
        return TesseractData.languages(in: TesseractData.builtInFolder(for: program))
            .union(TesseractData.languages(in: TesseractData.ownFolder))
    }

    /// How text is read, worked out from the choice and what's installed
    /// (again at most every two seconds, as above).
    var resolvedTextRecognition: TextRecognition {
        let key = "\(textRecognition.rawValue) \(languagesChanged)"
        let now = ContinuousClock.now
        if let cache = recognitionCache, cache.key == key, now - cache.at < .seconds(2) { return cache.value }
        let value = workOutTextRecognition()
        recognitionCache = (now, key, value)
        return value
    }

    @ObservationIgnored private var recognitionCache: (at: ContinuousClock.Instant, key: String, value: TextRecognition)?

    /// Automatic means Tesseract once it can read Greek, with pictures read
    /// by Apple's too (it's far better with photos); else Apple's.
    private func workOutTextRecognition() -> TextRecognition {
        var recognition = TextRecognition()
        guard let program = tesseractURL, textRecognition != .apple else { return recognition }
        let own = TesseractData.languages(in: TesseractData.ownFolder)
        let builtIn = TesseractData.languages(in: TesseractData.builtInFolder(for: program))
        let available = own.union(builtIn)
        if textRecognition == .automatic && !available.contains("ell") { return recognition }
        recognition.engine = .tesseract
        recognition.tesseractURL = program
        recognition.checksWithVision = textRecognition == .automatic
        // Pinwheel's folder links Tesseract's own files, so it has them all.
        if !own.isEmpty {
            try? TesseractData.linkBuiltIn(TesseractData.builtInFolder(for: program), into: TesseractData.ownFolder)
            recognition.dataFolder = TesseractData.ownFolder
        }
        let wanted = ["ell", "eng"].filter(available.contains)
        recognition.languages = wanted.isEmpty ? Array(available.sorted().prefix(1)) : wanted
        return recognition
    }

    var concurrencyLimit: ConcurrencyLimit {
        maxConcurrentJobs > 0 ? .fixed(maxConcurrentJobs) : .automatic
    }

    /// A snapshot of the settings for one job.
    var conversionOptions: ConversionOptions {
        var options = ConversionOptions()
        options.jpegQuality = jpegQuality
        options.jpegBackground = jpegBackground
        options.subtitleTimes = subtitleTimes
        options.heicQuality = heicQuality
        options.webpQuality = webpQuality
        options.avifQuality = avifQuality
        options.compressQuality = compressQuality
        options.resize = resize
        options.combineImagesIntoOnePDF = combineImagesIntoOnePDF
        options.pdfPagesAsPictures = pdfPagesAsPictures
        options.pdfDPI = Double(pdfDPI)
        options.videoQuality = videoQuality
        options.videoMaxSize = videoMaxSize
        options.audioBitRate = audioBitRate * 1000
        options.gifWidth = gifWidth
        options.gifFPS = gifFPS
        options.gifMaxSeconds = gifMaxSeconds > 0 ? gifMaxSeconds : nil
        options.saveLocation = switch saveLocation {
        case .nextToOriginal: .nextToOriginal
        case .downloads: .downloads
        case .custom: customFolderPath.isEmpty ? .nextToOriginal : .folder(URL(fileURLWithPath: customFolderPath))
        }
        options.ffmpegURL = ffmpegURL
        options.pngquantURL = pngquantURL
        options.cwebpURL = cwebpURL
        options.textRecognition = resolvedTextRecognition
        return options
    }

    func resetToDefaults() {
        for key in Self.defaultValues.keys {
            defaults.removeObject(forKey: key.rawValue)
        }
        let fresh = SettingsStore(defaults: defaults)
        glassLevel = fresh.glassLevel
        vibration = fresh.vibration
        hoverSound = fresh.hoverSound
        hoverSoundName = fresh.hoverSoundName
        hoverSoundVolume = fresh.hoverSoundVolume
        showProgressWindow = fresh.showProgressWindow
        revealInFinder = fresh.revealInFinder
        moveOriginalToTrash = fresh.moveOriginalToTrash
        notifyWhenDone = fresh.notifyWhenDone
        saveLocation = fresh.saveLocation
        customFolderPath = fresh.customFolderPath
        jpegQuality = fresh.jpegQuality
        jpegBackground = fresh.jpegBackground
        subtitleTimes = fresh.subtitleTimes
        heicQuality = fresh.heicQuality
        webpQuality = fresh.webpQuality
        avifQuality = fresh.avifQuality
        compressQuality = fresh.compressQuality
        resize = fresh.resize
        combineImagesIntoOnePDF = fresh.combineImagesIntoOnePDF
        pdfPagesAsPictures = fresh.pdfPagesAsPictures
        pdfDPI = fresh.pdfDPI
        videoQuality = fresh.videoQuality
        videoMaxSize = fresh.videoMaxSize
        audioBitRate = fresh.audioBitRate
        gifWidth = fresh.gifWidth
        gifFPS = fresh.gifFPS
        gifMaxSeconds = fresh.gifMaxSeconds
        maxConcurrentJobs = fresh.maxConcurrentJobs
        ffmpegPath = fresh.ffmpegPath
        hiddenTools = fresh.hiddenTools
        hiddenFormats = fresh.hiddenFormats
        hiddenActions = fresh.hiddenActions
        wheelKeys = fresh.wheelKeys
        keepWheelOpen = fresh.keepWheelOpen
        terminalApp = fresh.terminalApp
        newFileName = fresh.newFileName
        pinwheelKeyEnabled = fresh.pinwheelKeyEnabled
        pinwheelKey = fresh.pinwheelKey
        emailLimit = fresh.emailLimit
        emailAsJPEG = fresh.emailAsJPEG
        textRecognition = fresh.textRecognition
        clipboardEnabled = fresh.clipboardEnabled
        clipboardShortcut = fresh.clipboardShortcut
        clipboardLimit = fresh.clipboardLimit
        clipboardPastes = fresh.clipboardPastes
        clipboardPreview = fresh.clipboardPreview
        clipboardActions = fresh.clipboardActions
        hotCornersEnabled = fresh.hotCornersEnabled
        hotCornerApps = fresh.hotCornerApps
        hotCornerDelay = fresh.hotCornerDelay
        hotCornersSkipFullScreen = fresh.hotCornersSkipFullScreen
        screenshotsEnabled = fresh.screenshotsEnabled
        screenshotShortcuts = fresh.screenshotShortcuts
        screenshotAfter = fresh.screenshotAfter
        screenshotCopy = fresh.screenshotCopy
        screenshotFormat = fresh.screenshotFormat
        screenshotDelay = fresh.screenshotDelay
        screenshotFolderPath = fresh.screenshotFolderPath
        screenshotWindowShadow = fresh.screenshotWindowShadow
        screenshotCursor = fresh.screenshotCursor
        screenshotFullResolution = fresh.screenshotFullResolution
        recordingFramesPerSecond = fresh.recordingFramesPerSecond
        recordingSound = fresh.recordingSound
        recordingMicrophone = fresh.recordingMicrophone
        recordingShowsClicks = fresh.recordingShowsClicks
        recordingCountdown = fresh.recordingCountdown
    }

    /// The last watermark saved from the image editor, offered again next time.
    var lastWatermark: Watermark? {
        get {
            defaults.data(forKey: Self.lastWatermarkKey).flatMap { try? JSONDecoder().decode(Watermark.self, from: $0) }
        }
        set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastWatermarkKey)
        }
    }

    private static let lastWatermarkKey = "lastWatermark"

    /// The size last chosen in Size Limit…, in megabytes.
    var lastSizeLimit: Double {
        get {
            let value = defaults.double(forKey: Self.lastSizeLimitKey)
            return value > 0 ? value : 10
        }
        set { defaults.set(newValue, forKey: Self.lastSizeLimitKey) }
    }

    private static let lastSizeLimitKey = "lastSizeLimit"

    /// The last wedge used, for ⌥§ twice ("again").
    var lastAction: WheelAction? {
        get { defaults.data(forKey: Self.lastActionKey).flatMap { try? JSONDecoder().decode(WheelAction.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastActionKey) }
    }

    /// Transcribe…'s last language ("en-US") and what it made.
    var lastTranscribe: TranscribeSpec? {
        get { defaults.data(forKey: Self.lastTranscribeKey).flatMap { try? JSONDecoder().decode(TranscribeSpec.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastTranscribeKey) }
    }

    /// Translate…'s last languages.
    var lastTranslate: TranslateSpec? {
        get { defaults.data(forKey: Self.lastTranslateKey).flatMap { try? JSONDecoder().decode(TranslateSpec.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastTranslateKey) }
    }

    private static let lastActionKey = "lastAction"
    private static let lastTranscribeKey = "lastTranscribe"
    private static let lastTranslateKey = "lastTranslate"
    private static let watchedFoldersKey = "watchedFolders"

    /// The address last given in Send Feedback, offered again (kept on this Mac only).
    var feedbackEmail: String {
        get { defaults.string(forKey: Self.feedbackEmailKey) ?? "" }
        set { defaults.set(newValue, forKey: Self.feedbackEmailKey) }
    }

    private static let feedbackEmailKey = "feedbackEmail"
    private static let recipesKey = "recipes"
    private static let newFileMenuKey = "newFileMenu"
    private static let renamePresetsKey = "renamePresets"

    // MARK: - Custom actions

    /// Adds or updates a custom action. A new one goes on its wheel when
    /// there's room; otherwise it waits, switched off, in Settings.
    func saveRecipe(_ recipe: Recipe) {
        if let index = recipes.firstIndex(where: { $0.id == recipe.id }) {
            recipes[index] = recipe
            return
        }
        if shownCount(for: recipe.kind) >= FormatCatalog.maxWedges {
            hiddenTools.insert(FormatCatalog.hiddenKey(recipe.kind, .recipe(recipe)))
        }
        recipes.append(recipe)
    }

    func deleteRecipe(_ recipe: Recipe) {
        recipes.removeAll { $0.id == recipe.id }
        hiddenTools.remove(FormatCatalog.hiddenKey(recipe.kind, .recipe(recipe)))
    }

    /// Wedges on a kind's wheel: formats, tools and custom actions, or file actions.
    /// (Videos of animated pictures don't count: they come in place of other wedges.)
    func shownCount(for kind: FileKind, in mode: WheelMode = .tools) -> Int {
        let wedges = FormatCatalog.choices(for: kind, mode: mode).filter { !FormatCatalog.forAnimations.contains($0) || kind != .image }
        let custom = mode == .tools ? recipes.filter { $0.kind == kind }.map(WheelAction.recipe) : []
        return (wedges + custom).filter { isOnWheel($0, for: kind, in: mode) }.count
    }

    private func saveJSON<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func loadJSON<T: Decodable>(_ defaults: UserDefaults, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// What's left off a wheel. Each wheel has its own: Compress off the
    /// PDF tools wheel leaves Smaller PDF on the PDF format wheel.
    func hidden(in mode: WheelMode) -> Set<String> {
        switch mode {
        case .convert: hiddenFormats
        case .tools: hiddenTools
        case .actions: hiddenActions
        }
    }

    /// Whether a tool (or, in `.convert`, a format) is on the wheel for this
    /// kind of file. File actions are the same for every kind.
    func isOnWheel(_ action: WheelAction, for kind: FileKind, in mode: WheelMode = .tools) -> Bool {
        !hidden(in: mode).contains(Self.key(action, kind, mode))
    }

    func setOnWheel(_ action: WheelAction, for kind: FileKind, in mode: WheelMode = .tools, _ shown: Bool) {
        let key = Self.key(action, kind, mode)
        switch (mode, shown) {
        case (.tools, true): hiddenTools.remove(key)
        case (.tools, false): hiddenTools.insert(key)
        case (.convert, true): hiddenFormats.remove(key)
        case (.convert, false): hiddenFormats.insert(key)
        case (.actions, true): hiddenActions.remove(key)
        case (.actions, false): hiddenActions.insert(key)
        }
    }

    private static func key(_ action: WheelAction, _ kind: FileKind, _ mode: WheelMode) -> String {
        mode == .actions ? FormatCatalog.actionKey(action) : FormatCatalog.hiddenKey(kind, action)
    }

    /// Wheel keys as saved: ["convert": 4, "tools": 6…].
    private static func stored(_ keys: WheelKeys) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: WheelMode.allCases.map { ($0.rawValue, keys[$0].rawValue) })
    }

    private static func wheelKeys(from saved: [String: Any]?) -> WheelKeys {
        var keys = WheelKeys.standard
        for mode in WheelMode.allCases {
            if let raw = saved?[mode.rawValue] as? Int, raw != 0 { keys[mode] = ModifierKeys(rawValue: raw) }
        }
        return keys
    }

    private func save(_ value: Any, _ key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }
}
