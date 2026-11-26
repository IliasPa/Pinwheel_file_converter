import Foundation
import UniformTypeIdentifiers

/// Files dragged in from apps that hand over a copy instead of a file
/// (Photos, Mail, Safari): macOS writes them here first. What Pinwheel
/// makes from them goes to Downloads; the copies are deleted after a day.
public enum ReceivedFiles {
    /// A hidden folder of Pinwheel's own.
    public static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pinwheel/Received", isDirectory: true)
    }

    /// A new, empty folder for one drop.
    public static func newFolder() throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Stands in for a file an app has promised, until it's handed over:
    /// it doesn't exist, but its name tells what kind of file is coming.
    public static func placeholder(_ index: Int, fileType: String) -> URL {
        let ext = UTType(fileType)?.preferredFilenameExtension ?? "data"
        return folder.appendingPathComponent("Promised/File \(index + 1).\(ext)")
    }

    public static func isPlaceholder(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.appendingPathComponent("Promised").standardizedFileURL.path + "/")
    }

    /// Whether the file came in that way.
    public static func contains(_ url: URL) -> Bool {
        let root = folder.standardizedFileURL.path + "/"
        return url.standardizedFileURL.path.hasPrefix(root)
    }

    /// Deletes drops older than a day (their files were converted long ago).
    public static func tidy(olderThan age: TimeInterval = 86_400, now: Date = Date()) {
        let manager = FileManager.default
        guard let drops = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for drop in drops {
            let created = (try? drop.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? now
            if now.timeIntervalSince(created) > age { try? manager.removeItem(at: drop) }
        }
    }
}

/// Copies made just for an email (Email… on the file actions wheel): each
/// email gets a folder of its own; they're deleted after a week.
public enum EmailCopies {
    public static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pinwheel/Email", isDirectory: true)
    }

    public static func newFolder() throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public static func tidy(olderThan age: TimeInterval = 7 * 86_400, now: Date = Date()) {
        let manager = FileManager.default
        guard let emails = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for email in emails {
            let created = (try? email.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? now
            if now.timeIntervalSince(created) > age { try? manager.removeItem(at: email) }
        }
    }
}
