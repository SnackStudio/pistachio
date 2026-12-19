import Foundation

/// Where the app is running from, and moving it to Applications. A copy opened from its disk image or Downloads is
/// offered the move, because Safari's extension, updates and the command-line links would point at a copy that goes
/// away. The app (`MoveToApplications`) asks; this decides and does the file work, so both can be tested.
public enum InstallLocation {
    public enum Verdict: Equatable, Sendable {
        /// In an Applications folder, or a development build: say nothing.
        case installed
        /// Somewhere else. `ejecting` is the disk image to eject after the move, when it's known.
        case offerMove(ejecting: String?)
    }

    public static func isInApplications(_ path: String, home: String) -> Bool {
        let path = (path as NSString).standardizingPath
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    public static func assess(bundlePath: String, home: String, readOnlyVolume: Bool) -> Verdict {
        let path = (bundlePath as NSString).standardizingPath
        if isInApplications(path, home: home) { return .installed }
        for marker in ["/DerivedData/", "/Build/Products/", "/.build/"] where path.contains(marker) { return .installed }
        // An external disk is under /Volumes too, but can be written to, so it's never ejected.
        let parts = path.split(separator: "/")
        return .offerMove(ejecting: readOnlyVolume && parts.count > 2 && parts[0] == "Volumes" ? "/Volumes/\(parts[1])" : nil)
    }

    /// The shared Applications folder when it can be written to, else the user's own.
    public static func folder(home: String, sharedIsWritable: Bool) -> URL {
        URL(fileURLWithPath: sharedIsWritable ? "/Applications" : home + "/Applications", isDirectory: true)
    }

    public struct Failure: LocalizedError, Equatable {
        public var errorDescription: String?
    }

    /// Puts a copy of `app` in `folder` and returns where it is. An older copy of this app there goes to the Trash; one
    /// as new or newer is used as it is. Anything else with that name is left alone. The new copy is complete and
    /// `verified` (signed as this app) before the old one is touched.
    public static func install(_ app: URL, into folder: URL, build: (URL) -> Int, verified: (URL) -> Bool, trash: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let dest = folder.appendingPathComponent("Pistachio.app")
        let exists = fm.fileExists(atPath: dest.path)
        if exists {
            guard verified(dest) else { throw Failure(errorDescription: "There's another app at \(dest.path). Move or rename it, then try again.") }
            if build(dest) >= build(app) { return dest }
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appendingPathComponent(".Pistachio-\(UUID().uuidString).app")
        do {
            try fm.copyItem(at: app, to: staged)
            guard verified(staged) else { throw Failure(errorDescription: "The copy's signature couldn't be checked.") }
            if exists { try trash(dest) }
            try fm.moveItem(at: staged, to: dest)
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
        return dest
    }
}
