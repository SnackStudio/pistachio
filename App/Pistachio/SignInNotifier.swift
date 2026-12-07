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
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = Self.title(host: p.host, reason: p.state.reason)
            content.body = "\(p.asker) is signing in\(p.state.browser.map { " in \($0)" } ?? ""). Click to go to the page."
            content.userInfo = ["signIn": p.id]
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "sign-in-" + p.id, content: content, trigger: nil))
        }
    }

    static func title(host: String, reason: String?) -> String {
        switch reason {
        case "code": "\(host) needs a code"
        case "passkey": "\(host) needs your passkey"
        case "captcha": "\(host) needs you to prove you're human"
        case "consent": "\(host) needs your OK"
        case "submit": "\(host) is ready for you to submit"
        default: "\(host) needs you to finish signing in"
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        defer { done() }
        guard let id = response.notification.request.content.userInfo["signIn"] as? String,
              let browser = signIns.requestFocus(id) else { return }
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

    static func activate(_ browser: String) {
        let ids = ["Safari": ["com.apple.Safari", "com.apple.SafariTechnologyPreview"],
                   "Chrome": ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary"],
                   "Firefox": ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]][browser] ?? []
        for id in ids {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                app.activate()
                return
            }
        }
    }
}
