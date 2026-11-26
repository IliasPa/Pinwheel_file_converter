import AppKit
import ApplicationServices

/// The files to work on when ⌥§ is pressed: what's selected in Finder, or
/// the document open in the app in front (Preview, TextEdit, Pages, Word…).
enum FrontFiles {
    nonisolated struct Found: Equatable, Sendable {
        var urls: [URL]
        /// "Finder", "Preview": said on the hint card.
        var app: String
    }

    /// Why there's nothing to work on.
    nonisolated enum Missing: Equatable, Sendable {
        case nothingSelected
        /// The app in front has no document (Photos, Safari…).
        case noDocument(app: String)
        /// macOS didn't let Pinwheel ask Finder.
        case finderNotAllowed
    }

    static func current() -> Result<Found, MissingError> {
        let front = NSWorkspace.shared.frontmostApplication
        if front == nil || front?.bundleIdentifier == "com.apple.finder" {
            switch finderSelection() {
            case .success(let urls) where !urls.isEmpty: return .success(Found(urls: urls, app: "Finder"))
            case .success: return .failure(MissingError(.nothingSelected))
            case .failure(let error): return .failure(error)
            }
        }
        let name = front?.localizedName ?? "This app"
        if let front, let url = document(of: front) {
            return .success(Found(urls: [url], app: name))
        }
        return .failure(MissingError(.noDocument(app: name)))
    }

    nonisolated struct MissingError: Error, Equatable {
        var reason: Missing
        init(_ reason: Missing) { self.reason = reason }
    }

    /// Finder's selection (on the desktop too), through Apple Events. The
    /// first time, macOS asks whether Pinwheel may do that.
    static func finderSelection() -> Result<[URL], MissingError> {
        let source = """
            tell application "Finder"
                set found to {}
                repeat with chosen in (get selection as alias list)
                    set end of found to POSIX path of chosen
                end repeat
                set AppleScript's text item delimiters to linefeed
                return found as text
            end tell
            """
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error) else {
            // -1743: not allowed to send Apple Events to Finder.
            if (error?[NSAppleScript.errorNumber] as? Int) == -1743 { return .failure(MissingError(.finderNotAllowed)) }
            return .success([])
        }
        let paths = (result.stringValue ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        return .success(paths.map { URL(fileURLWithPath: $0).standardizedFileURL })
    }

    /// The file shown in the app's front window, as macOS's accessibility
    /// knows it (most document apps tell it).
    static func document(of app: NSRunningApplication) -> URL? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var document: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &document) == .success,
              let text = document as? String, let url = URL(string: text), url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.standardizedFileURL
    }
}
