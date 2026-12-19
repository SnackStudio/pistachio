#if !PISTACHIO_APP_STORE
import AppKit
import PistachioCore

/// Offers to move a copy opened from its disk image or Downloads to Applications. Only a signed copy asks, and only when
/// a person opened it: never one started for a request or at login, and never again after "Don't ask again".
@MainActor enum MoveToApplications {
    static func offerIfNeeded() {
        guard let team = CodeIdentity.ownTeam, !AppPreferences().declinedMove else { return }
        let bundle = Bundle.main.bundleURL, home = NSHomeDirectory()
        let readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        guard case .offerMove(let image) = InstallLocation.assess(bundlePath: bundle.path, home: home, readOnlyVolume: readOnly) else { return }

        let alert = NSAlert()
        alert.messageText = "Move Pistachio to Applications?"
        alert.informativeText = "Safari, updates and the command-line tool need Pistachio to stay in one place. It will open again from there. Your items aren't affected."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            if alert.suppressionButton?.state == .on { AppPreferences().declinedMove = true }
            return
        }
        do {
            let folder = InstallLocation.folder(home: home, sharedIsWritable: FileManager.default.isWritableFile(atPath: "/Applications"))
            let moved = try InstallLocation.install(bundle, into: folder, build: LegacyBundleName.build(at:),
                                                    verified: { CodeIdentity.application(at: $0, team: team) },
                                                    trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
            clearQuarantine(moved)
            LSRegisterURL(moved as CFURL, true)
            LegacyBundleName.relaunch(moved, ejecting: image)
        } catch {
            let failed = NSAlert()
            failed.messageText = "Pistachio couldn't be moved"
            failed.informativeText = "\(error.localizedDescription) You can drag it to Applications in the Finder."
            failed.runModal()
        }
    }

    /// The download mark comes along with the copy, and macOS would keep running a marked app from a temporary place.
    /// This copy's signature was just checked, and macOS already checked the one it was made from when it opened.
    private static func clearQuarantine(_ app: URL) {
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", app.path]
        xattr.standardError = FileHandle.nullDevice
        guard (try? xattr.run()) != nil else { return }
        xattr.waitUntilExit()
    }
}
#endif
