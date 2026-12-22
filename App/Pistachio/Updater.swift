#if !PISTACHIO_APP_STORE
import Combine
import Sparkle
import SwiftUI

/// Automatic updates for the direct download, through Sparkle. The App Store build updates through the App Store and
/// compiles none of this. Without a public key in the build (SPARKLE_PUBLIC_KEY in App/project.yml) it never starts.
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    /// A scheduled check found this version while Pistachio was running in the background; the menu bar panel offers
    /// it instead of a window taking focus. Nil once you look at it or the update session ends.
    @Published var waiting: String?
    private var observation: AnyCancellable?
    private let relaunch = RelaunchDelegate()
    private let reminders = GentleReminders()

    private init() {
        #if DEBUG
        if Snapshot.requested { controller = nil; return }
        #endif
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        guard let key, !key.trimmingCharacters(in: .whitespaces).isEmpty else {
            #if DEBUG
            print("Updater not started: SUPublicEDKey is empty (set SPARKLE_PUBLIC_KEY in App/project.yml).")
            #endif
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: relaunch, userDriverDelegate: reminders)
        self.controller = controller
        observation = controller.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheck = $0 }
    }

    /// Also shows an update a scheduled check found and left waiting.
    func checkForUpdates() { waiting = nil; controller?.checkForUpdates(nil) }
}

/// "Check for Updates…" in the app menu; disabled while a check runs or when the updater isn't running.
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }.disabled(!updater.canCheck)
    }
}

/// Sparkle's gentle reminders for a background app: a scheduled check that finds an update shows Sparkle's window only
/// when you're using Pistachio's window anyway. Otherwise the menu bar panel offers it (`AppUpdater.waiting`).
private final class GentleReminders: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        MainActor.assumeIsolated { immediateFocus && !AppModel.passive && NSApp.isActive }
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        Task { @MainActor in AppUpdater.shared.waiting = version }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Task { @MainActor in AppUpdater.shared.waiting = nil }
    }

    func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor in AppUpdater.shared.waiting = nil }
    }
}

/// Installing an update quits the app to relaunch it; that quit must not be kept in the menu bar like ⌘Q.
private final class RelaunchDelegate: NSObject, SPUUpdaterDelegate {
    // Sparkle calls its delegate on the main thread.
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { MainActor.assumeIsolated { AppDelegate.quitting = true } }
}

/// An update installed by Sparkle keeps the bundle's old path, so a Mac that had Latchkey would keep
/// /Applications/Latchkey.app, and Finder, Spotlight and Launchpad would keep saying Latchkey. On launch from a bundle
/// with that name, Pistachio moves itself to Pistachio.app beside it and starts again from there. The move keeps the
/// signature (a bundle's file name isn't signed) and Dock and login items follow the file.
///
/// Left alone: a copy macOS is running from a temporary place (App Translocation), a Homebrew install (`brew upgrade`
/// replaces it with Pistachio.app, and would refuse to if one were already there), and a Pistachio.app that isn't this
/// app. When Pistachio.app exists and is this app, the newer of the two stays and the other goes to the Trash.
enum LegacyBundleName {
    static let oldName = "Latchkey.app", newName = "Pistachio.app"
    /// Why the move didn't happen, for the app to show once it's running; nil when there was nothing to do.
    nonisolated(unsafe) static var problem: String?

    /// Call first thing at launch, before anything opens the keychain or the socket. Doesn't return when it moved the
    /// app: the copy at the new path is started once this process has quit.
    static func moveIfNeeded(bundle: URL = Bundle.main.bundleURL) {
        guard bundle.lastPathComponent == oldName, !bundle.path.contains("/AppTranslocation/") else { return }
        let fm = FileManager.default
        if ["/opt/homebrew/Caskroom/latchkey", "/usr/local/Caskroom/latchkey"].contains(where: fm.fileExists) {
            problem = "Homebrew installed this copy as Latchkey.app. Run brew upgrade to replace it with Pistachio.app."
            return
        }
        let dest = bundle.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            if fm.fileExists(atPath: dest.path) {
                guard let other = Bundle(url: dest), other.bundleIdentifier == Bundle.main.bundleIdentifier else {
                    problem = "There's another app at \(dest.path), so this copy keeps the name Latchkey.app."
                    return
                }
                if build(at: dest) >= build(at: bundle) {
                    // The copy already named Pistachio is as new: use it, and put this one away.
                    try fm.trashItem(at: bundle, resultingItemURL: nil)
                    relaunch(dest)
                }
                try fm.trashItem(at: dest, resultingItemURL: nil)
            }
            try fm.moveItem(at: bundle, to: dest)
        } catch {
            problem = "Couldn't rename Latchkey.app to Pistachio.app: \(error.localizedDescription) You can rename it in the Finder."
            return
        }
        LSRegisterURL(dest as CFURL, true)
        relaunch(dest)
    }

    /// The build number of the app at `url`, read from the file: Bundle keeps an older answer for a path it has seen.
    static func build(at url: URL) -> Int {
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    /// Opens `app` once this process has exited (so the new copy doesn't find this one still running and hand over to
    /// it), then exits. `ejecting` is the disk image this copy ran from; one that's in use stays mounted.
    static func relaunch(_ app: URL, ejecting image: String? = nil) -> Never {
        let wait = Process()
        wait.executableURL = URL(fileURLWithPath: "/bin/sh")
        wait.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"; [ -z \"$1\" ] || /usr/bin/hdiutil detach -quiet \"$1\"", app.path, image ?? ""]
        try? wait.run()
        exit(0)
    }
}
#endif
