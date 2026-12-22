import AppKit
import PistachioCore
import SafariServices
import UserNotifications

/// Tells the person when an agent's sign-in waits on a step only they can do (a code, a passkey, a check that they're
/// human): a notification naming the site, the step and the agent. Clicking it brings the browser forward, and the
/// extension brings the sign-in's tab forward. Codes and passkeys stay in Apple Passwords; Pistachio only points.
final class SignInNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let signIns: SignInRegistry

    init(signIns: SignInRegistry) {
        self.signIns = signIns
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func notify(_ p: SignInRegistry.Pending) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = Self.title(host: p.host, reason: p.state.reason)
            content.body = p.state.isWaitingForLogin
                ? "\(p.asker) needs you signed in there. Click to open the page and sign in; press Save first to let Pistachio do it next time."
                : "\(p.asker) is signing in\(p.state.browser.map { " in \($0)" } ?? ""). Click to go to the page."
            content.userInfo = ["signIn": p.id]
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sign-in-" + p.id, content: content, trigger: nil))
        }
    }

    static func title(host: String, reason: String?) -> String {
        switch reason {
        case "code": "\(host) needs a code"
        case "passkey": "\(host) needs your passkey"
        case "captcha": "\(host) needs you to prove you're human"
        case "consent": "\(host) needs your OK"
        case "save_login": "No sign-in saved for \(host)"
        case "submit": "\(host) is ready for you to submit"
        default: "\(host) needs you to finish signing in"
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        defer { done() }
        guard let id = response.notification.request.content.userInfo["signIn"] as? String else { return }
        if signIns.get(id)?.state.isWaitingForLogin == true { openToSave(id); return }
        guard let browser = signIns.requestFocus(id) else { return }
        Self.activate(browser)
        // Safari hears through the app's wake-up message, then asks which tab to bring forward; Chrome and Firefox
        // hear through their waiting native helper.
        if browser == "Safari" {
            SFSafariApplication.dispatchMessage(withName: "sign-in", toExtensionWithIdentifier: CodeIdentity.safariExtensionIdentifier,
                                                userInfo: nil) { _ in }
        }
    }

    /// Shown even while Pistachio is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    /// Tells Pistachio for Safari that a sign-in is waiting. Safari opens for the message, but often doesn't pass it on
    /// to an extension that was already loaded, so with no answer the app opens the sign-in page in Safari: the
    /// extension runs on every page that loads, and asks then. Not when the extension is off.
    static func wakeSafari(for id: String, in signIns: SignInRegistry) {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
        SFSafariApplication.dispatchMessage(withName: "sign-in", toExtensionWithIdentifier: CodeIdentity.safariExtensionIdentifier,
                                            userInfo: nil) { _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + (running ? SignIn.wakeAfter : SignIn.wakeAfterOpening)) {
            guard signIns.unansweredPage(id) != nil else { return }
            SafariExtension.state { on in
                guard on == true, let page = signIns.unansweredPage(id),
                      let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { return }
                NSWorkspace.shared.open([page], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    /// No login for the site: opens its page, or tells the person when an agent asked. First gives the browsers that are
    /// open a moment to say the person is signed in there already.
    func needsLogin(_ id: String, open: Bool) {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
            SFSafariApplication.dispatchMessage(withName: "sign-in", toExtensionWithIdentifier: CodeIdentity.safariExtensionIdentifier,
                                                userInfo: nil) { _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            guard let p = signIns.get(id), p.state.isWaitingForLogin else { return }
            if open { openToSave(id) } else { notify(p) }
        }
    }

    /// Opens the site's page in a browser whose extension can offer to save the sign-in there.
    func openToSave(_ id: String) {
        SafariExtension.state { [signIns] on in
            guard let p = signIns.get(id), p.state.isWaitingForLogin, let page = URL(string: p.url) else { return }
            var ready = Set(["Chrome", "Firefox"].filter { signIns.isListening($0) })
            if on != false { ready.insert("Safari") }   // unknown counts as on
            let usual = NSWorkspace.shared.urlForApplication(toOpen: page).flatMap { Bundle(url: $0)?.bundleIdentifier }
            let preferred = Self.bundles.first { $0.value.contains(usual ?? "") }?.key
            guard let browser = SignIn.browserToSaveIn(asked: p.browser, preferred: preferred, withExtension: ready),
                  let app = Self.bundles[browser]?.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else {
                signIns.update(id) {
                    $0.state.status = .noBrowser
                    $0.state.reason = nil
                    $0.state.next = "No browser with the Pistachio extension is set up. Ask the person to turn it on, then call pistachio_sign_in again."
                }
                return
            }
            NSWorkspace.shared.open([page], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private static let bundles = ["Safari": ["com.apple.Safari", "com.apple.SafariTechnologyPreview"],
                                  "Chrome": ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary"],
                                  "Firefox": ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]]

    static func activate(_ browser: String) {
        for id in bundles[browser] ?? [] {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                app.activate()
                return
            }
        }
    }
}
