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
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { AppDelegate.quitting = true }
}
#endif
