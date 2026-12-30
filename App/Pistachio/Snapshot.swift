#if DEBUG
import AppKit
import PistachioCore
import SwiftUI

/// Debug builds only. `Latchkey --snapshot out.png [--select NAME] [--filter activity]` opens the main window,
/// draws it to a PNG and exits, without starting the broker. For doc screenshots and checking the UI without
/// clicking or screen-recording permission (an app may always draw its own windows).
@MainActor
enum Snapshot {
    static func arg(_ flag: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static var requested: Bool { arg("--snapshot") != nil }

    static var secondTarget: RemoteTarget {
        #if PISTACHIO_APP_STORE
        RemoteTarget(service: .railway, project: "shop", environment: "production")
        #else
        RemoteTarget(service: .github, environment: "production", repo: "me/shop", plainAsVariables: true)
        #endif
    }

    /// Sample imports never read or change your own saved choices.
    static var importChoices: URL { URL(fileURLWithPath: NSTemporaryDirectory() + "pistachio-sample-choices.json") }

    private static var started = false

    /// Off-screen parts don't need the window, so they start from launch rather than wait for it to appear.
    static func startParts(_ model: AppModel) {
        guard arg("--part") != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { runIfRequested(model) }
    }

    /// Call once the window is on screen (or from `startParts`). Runs once.
    static func runIfRequested(_ model: AppModel) {
        guard let path = arg("--snapshot"), !started else { return }
        started = true
        if let a = arg("--appearance") { NSApp.appearance = NSAppearance(named: a == "light" ? .aqua : .darkAqua) }
        if CommandLine.arguments.contains("--sample") {
            model.items = sampleItems
            model.log = sampleLog
            model.grants = []
            model.deleted = sampleVersions.filter { $0.reason == .deleted }
            model.links = [
                RemoteLink(id: "a1b2c3", scope: "shop/production", target: RemoteTarget(service: .vercel, project: "shop", environment: "production"),
                           pushed: ["shop/production/DATABASE_URL": Date().addingTimeInterval(-86400)]),
                // The App Store build doesn't push to GitHub Actions, so its screenshots show a Railway link instead.
                RemoteLink(id: "d4e5f6", scope: "shop/production", target: Self.secondTarget),
            ]
        }
        if let names = arg("--select") {
            model.selection = Set(names.split(separator: ",").map(String.init))
        }
        if let section = arg("--settings").flatMap(SettingsSection.init(rawValue:)) { model.settingsSection = section }
        if arg("--part") == "settings-window" {
            drawOffscreen(SettingsWindow(model: model), to: path)
            return
        }
        if arg("--part") == "settings" {
            let height = Double(arg("--height") ?? "720") ?? 720
            drawOffscreen(SettingsView(model: model, section: model.settingsSection).frame(width: 620, height: height), to: path)
            return
        }
        if arg("--filter") == "activity" { model.filter = .activity; model.selectedLog = model.log.first?.key }
        if arg("--filter") == "grants" { model.filter = .grants }
        if let f = arg("--filter"), f.hasPrefix("project:") { model.filter = .project(String(f.dropFirst(8))) }
        if arg("--filter") == "review" { model.filter = .overview }
        if arg("--part") == "window" {
            // The whole window off screen, for App Store screenshots: 1440 × 900 points is 2880 × 1800 on Retina.
            let width = Double(arg("--width") ?? "1440") ?? 1440, height = Double(arg("--height") ?? "900") ?? 900
            drawOffscreen(MainWindow(model: model).frame(width: width, height: height), to: path)
            return
        }
        if arg("--part") == "approval", CommandLine.arguments.contains("--fill") {
            // A login filled from the extension's badge, which offers Always fill on its site.
            var sample = ApprovalRequest(action: .read, names: ["web/personal/GITHUB"], chain: [], folder: "",
                                         reason: "fill web/personal/GITHUB into a field on github.com")
            sample.browserName = "Chrome"
            sample.page = "https://github.com"
            sample.offersGrant = true
            sample.autofillHost = "github.com"
            drawOffscreen(ApprovalView(group: ApprovalGroup(ApprovalTicket(sample)), item: { ApprovalView.item(named: $0, in: model.items) }) { _ in }, to: path)
            return
        }
        if arg("--part") == "approval" {
            var sample = ApprovalRequest(action: .read, names: ["shop/development/DATABASE_URL", "shop/development/API_TOKEN"],
                                         chain: ["zsh", "agent", "Terminal"], folder: NSHomeDirectory() + "/Projects/shop",
                                         command: "pst run --env shop/development -- npm test",
                                         reason: "release DATABASE_URL and API_TOKEN")
            sample.sessionName = "agent"
            sample.offersGrant = true
            // --recent-touch-id: as within a few minutes of a Touch ID, when a click allows.
            if CommandLine.arguments.contains("--recent-touch-id") { ApprovalWindow.verifiedAt = Date() }
            drawOffscreen(ApprovalView(group: ApprovalGroup(ApprovalTicket(sample)), item: { ApprovalView.item(named: $0, in: model.items) }) { _ in }, to: path)
            return
        }
        if arg("--part") == "approvalgroup" {
            func ask(_ names: [String], _ command: String) -> ApprovalTicket {
                var r = ApprovalRequest(action: .read, names: names, chain: ["zsh", "claude", "Terminal"],
                                        folder: NSHomeDirectory() + "/Projects/site", command: command,
                                        reason: "release \(names.joined(separator: " and "))")
                r.sessionName = "claude"
                r.offersGrant = true
                r.caller = "1@1"
                return ApprovalTicket(r)
            }
            let group = ApprovalGroup(ask(["site/development/DATABASE_URL"], "pst get site/development/DATABASE_URL"))
            group.add(ask(["site/development/STRIPE_KEY", "site/development/STRIPE_WEBHOOK_SECRET"], "pst run -- npm test"))
            group.add(ask(["site/development/RESEND_API_KEY"], "pst get site/development/RESEND_API_KEY"))
            drawOffscreen(ApprovalView(group: group) { _ in }, to: path)
            return
        }
        if let f = arg("--import") { model.beginImport(URL(fileURLWithPath: f)) }
        if arg("--part") == "importchoices" {
            try? FileManager.default.removeItem(at: importChoices)
            try? ImportChoices(url: importChoices).save(["BUILD_TAG": .setting, "PORT": .publicValue], project: "website")
            var draft = ImportDraft(url: URL(fileURLWithPath: "/tmp/website/.env"), text: "PORT=3000\nLOG_LEVEL=info\nBUILD_TAG=a1b2c3d4e5f6a1b2c3d4e5f6\nAPI_TOKEN=sample\n",
                                    rows: [], ignored: [:], project: "website", environment: "development")
            if let r = try? model.importRows(draft) { (draft.rows, draft.ignored) = r }
            drawOffscreen(ImportSheet(model: model, draft: draft), to: path)
            return
        }
        if arg("--part") == "import", let draft = model.importDraft {
            drawOffscreen(ImportSheet(model: model, draft: draft), to: path)
            return
        }
        if arg("--part") == "lock" {
            drawOffscreen(LockScreen(model: model).frame(width: 860, height: 520), to: path)
            return
        }
        if arg("--part") == "lockedpanel" {
            model.locked = true
            drawOffscreen(MenuBarPanel(model: model) {}, to: path)
            return
        }
        if arg("--part") == "welcome" {
            let page = WelcomeView.Page(rawValue: Int(arg("--page") ?? "0") ?? 0) ?? .welcome
            let size = CGSize(width: Double(arg("--width") ?? "") ?? WelcomeView.size.width,
                              height: Double(arg("--height") ?? "") ?? WelcomeView.size.height)
            drawOffscreen(WelcomeView(model: model, startPage: page, size: size), to: path)
            return
        }
        if arg("--part") == "whatsnew" {
            drawOffscreen(WhatsNewView(), to: path)
            return
        }
        if arg("--part") == "sidebar" {
            drawOffscreen(Sidebar(model: model).frame(width: 250, height: Double(arg("--height") ?? "640") ?? 640), to: path)
            return
        }
        if let q = arg("--search") { model.search = q }
        if arg("--part") == "detail", let item = model.selectedItem {
            drawOffscreen(ItemDetail(model: model, item: item).frame(width: 540, height: 1180), to: path)
            return
        }
        if arg("--part") == "deleted" {
            drawOffscreen(DeletedList(model: model).frame(width: 440, height: 260), to: path)
            return
        }
        if arg("--part") == "remote" {
            drawOffscreen(RemoteSheet(model: model, scope: arg("--scope") ?? "shop/production"), to: path)
            return
        }
        if arg("--part") == "environment" {
            let scope = arg("--scope") ?? "shop/development"
            var variables = Dictionary(uniqueKeysWithValues: model.items.filter { $0.name.hasPrefix(scope + "/") }
                .map { ($0.ref.name, EnvironmentEntry.credential($0.name)) })
            variables["PORT"] = .literal("3000")
            variables["REMOVED_KEY"] = .credential(scope + "/REMOVED_KEY")
            model.records = [EnvironmentRecord(scope: scope, variables: variables, inferred: ["PORT"])]
            drawOffscreen(EnvironmentSheet(model: model, scope: scope), to: path)
            return
        }
        if arg("--part") == "additem" {
            drawOffscreen(AddItemSheet(model: model), to: path)
            return
        }
        if arg("--part") == "changevalue", let item = model.selectedItem {
            drawOffscreen(ChangeValueSheet(model: model, item: item), to: path)
            return
        }
        if arg("--part") == "edititem", let item = model.selectedItem {
            drawOffscreen(EditItemSheet(model: model, item: item), to: path)
            return
        }
        if arg("--part") == "findingdetail", let f = arg("--finding").map({ id in model.findings.first { $0.id == id } }) ?? model.findings.first {
            drawOffscreen(FindingDetail(model: model, finding: f).frame(width: 560, height: 700), to: path)
            return
        }
        if arg("--part") == "activitydetail", let e = model.log.first {
            drawOffscreen(ActivityDetail(entry: e).frame(width: 560, height: 640), to: path)
            return
        }
        if arg("--part") == "deleteddetail", let v = model.deleted.first {
            drawOffscreen(DeletedDetail(model: model, version: v).frame(width: 560, height: 640), to: path)
            return
        }
        if arg("--part") == "activity" {
            drawOffscreen(ActivityList(model: model).frame(width: 460, height: 560), to: path)
            return
        }
        if arg("--part") == "review" {
            drawOffscreen(ReviewList(model: model).frame(width: 420, height: 760), to: path)
            return
        }
        if arg("--part") == "addlocation" {
            drawOffscreen(AddLocationSheet(model: model, scope: arg("--scope") ?? "shop/staging", itemCount: 3,
                                             service: arg("--service").flatMap(RemoteTarget.Service.init) ?? .vercel), to: path)
            return
        }
        if arg("--part") == "removevariables", let link = model.links.first(where: { $0.target.isProduction }) {
            drawOffscreen(RemoveVariablesSheet(model: model, link: link, status: RemoteStatus(link: link.id, label: link.target.label,
                extra: ["LEGACY_API_KEY", "OLD_DATABASE_URL", "SENTRY_DSN"], removable: ["LEGACY_API_KEY", "OLD_DATABASE_URL"])), to: path)
            return
        }
        if arg("--part") == "bringin" || arg("--part") == "bringinapproval" {
            let link = RemoteLink(scope: "shop/production", target: RemoteTarget(service: .railway, project: "p", environment: "production", serviceName: "api"))
            func item(_ n: String, _ k: ItemKind) -> SecretInfo { SecretInfo(name: "\(link.scope)/\(n)", kind: k, agentSafe: false, note: "", updatedAt: Date()) }
            let new = [item("DB_PASSWORD", .password), item("PORT", .value), item("RESEND_API_KEY", .token)]
            guard arg("--part") == "bringinapproval" else {
                var found = Response(ok: true, secrets: new)
                found.ignored = ["DATABASE_URL": "a reference Railway fills in", "RAILWAY_PROJECT_ID": "Railway sets this itself"]
                drawOffscreen(BringInSheet(model: model, link: link, found: found), to: path)
                return
            }
            var r = ApprovalRequest(action: .pull, names: new.map(\.name), chain: ["the Pistachio app"], folder: "",
                                    reason: "add 3 items from \(link.target.approvalLabel) and save shop/production/PORT as plain values (not masked, pushed as plain text)")
            r.targets = [link.target.approvalLabel]
            r.production = true
            r.effect = "Nothing changes at Railway, and items you already have stay as they are."
            drawOffscreen(ApprovalView(group: ApprovalGroup(ApprovalTicket(r))) { _ in }, to: path)
            return
        }
        if arg("--part") == "removeapproval" {
            var r = ApprovalRequest(action: .removeRemote, names: ["LEGACY_API_KEY", "OLD_DATABASE_URL"],
                                    chain: ["the Pistachio app"], folder: "", reason: "remove 2 variables")
            r.targets = ["Vercel shop · production"]
            r.production = true
            r.effect = RemoteTarget(service: .vercel, project: "shop", environment: "production").removalEffect
            drawOffscreen(ApprovalView(group: ApprovalGroup(ApprovalTicket(r))) { _ in }, to: path)
            return
        }
        if arg("--part") == "pushapproval" {
            var r = ApprovalRequest(action: .push, names: ["shop/production/DATABASE_URL", "shop/production/API_HOST"],
                                    chain: ["the Pistachio app"], folder: "", reason: "push 2 items")
            r.targets = ["Vercel shop · production", Self.secondTarget.approvalLabel]
            r.production = true
            if Self.secondTarget.plainAsVariables == true {
                r.effect = "Sent to GitHub as variables: API_HOST. \(RemoteTarget.variablesNote) Nothing is deployed; new values apply on the next run or deploy."
            }
            drawOffscreen(ApprovalView(group: ApprovalGroup(ApprovalTicket(r))) { _ in }, to: path)
            return
        }
        if arg("--part") == "list" {
            drawOffscreen(ItemList(model: model).frame(width: 400, height: 620), to: path)
            return
        }
        if arg("--part") == "bulk" {
            drawOffscreen(BulkPanel(model: model, ids: model.selection.sorted()).frame(width: 520, height: 560), to: path)
            return
        }
        if arg("--part") == "move" {
            drawOffscreen(MoveSheet(model: model, preselected: model.selection.sorted()), to: path)
            return
        }
        if arg("--part") == "grant" {
            // `--grant-items a,b` preselects items (the App Store shot); otherwise the list selection.
            let ids = arg("--grant-items").map { $0.split(separator: ",").map(String.init) } ?? model.selection.sorted()
            drawOffscreen(NewGrantSheet(model: model, request: GrantRequest(ids: ids)), to: path)
            return
        }
        if arg("--part") == "menubar" {
            drawOffscreen(MenuBarPanel(model: model), to: path)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let target = NSApp.windows.first { $0.attachedSheet != nil } ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.frame.width > 500 }
            let window = target?.attachedSheet ?? target
            guard let view = window?.contentView?.superview ?? window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
    }

    /// Example projects for screenshots: nothing here is a real value or a real project.
    /// A few access-log entries, decoded the way the log file is read.
    static var sampleLog: [Broker.LogEntry] {
        let now = Date()
        func entry(_ minutesAgo: Double, _ op: String, _ names: [String], _ decision: String, _ chain: [String],
                   command: String? = nil) -> Broker.LogEntry? {
            var json: [String: Any] = ["time": ISO8601DateFormatter().string(from: now.addingTimeInterval(-minutesAgo * 60)), "op": op,
                                       "names": names, "decision": decision, "chain": chain, "cwd": NSHomeDirectory() + "/Projects/shop"]
            if let command { json["command"] = command }
            return (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? Wire.decoder().decode(Broker.LogEntry.self, from: $0) }
        }
        return [
            // A long command, as agents send them: the detail must wrap it, not widen past the window.
            entry(3, "get", ["shop/production/DATABASE_URL"], "approved", ["pistachio", "disclaimer", "agent"],
                  command: "pst run --env-file .env -- sh -c 'python3 scripts/migrate.py --database production --batch-size 500 --dry-run && python3 scripts/report.py --since yesterday --format markdown --out reports/migration-summary.md'"),
            entry(9, "update", ["shop/development/API_TOKEN"], "denied", ["the Pistachio app"]),
            entry(42, "rm", ["shop/preview/OLD_KEY"], "approved", ["zsh", "zsh", "agent"]),
            entry(65, "revoke", ["shop/development/API_TOKEN"], "revoked 1 grant", ["zsh", "agent"]),
            entry(130, "import", ["shop/development/API_TOKEN", "shop/development/DATABASE_URL", "shop/development/PGHOST"], "approved", ["the Pistachio app"]),
        ].compactMap { $0 }
    }

    static var sampleItems: [SecretInfo] {
        let now = Date()
        func i(_ id: String, _ kind: ItemKind, _ service: String?, safe: Bool = false, used: [String]? = nil, expires: Double? = nil) -> SecretInfo {
            SecretInfo(name: id, kind: kind, agentSafe: safe, note: used == nil ? "" : "imported from .env.local",
                       updatedAt: now, usedIn: used, service: service,
                       expires: expires.map { ItemExpiry.string(now.addingTimeInterval($0 * 86400)) })
        }
        let shopDev = [NSHomeDirectory() + "/Projects/shop/.env.local"]
        return [
            i("shop/development/DATABASE_URL", .password, "Neon", used: shopDev),
            i("shop/development/PGHOST", .value, "Neon", safe: true, used: shopDev),
            i("shop/development/API_TOKEN", .token, nil, used: shopDev),
            i("shop/production/DATABASE_URL", .password, "Neon"),
            i("shop/production/STRIPE_SECRET_KEY", .token, "Stripe", expires: 9),
            i("shop/preview/DATABASE_URL", .password, "Neon"),
            i("site/production/RESEND_API_KEY", .token, "Resend", expires: -3),
            i("site/development/NEXT_PUBLIC_API_HOST", .value, nil, safe: true),
            i("GEMINI_API_KEY", .token, "Google"),
            i("GITHUB_TOKEN", .token, "GitHub"),
        ]
    }

    static var usesSample: Bool { requested && CommandLine.arguments.contains("--sample") }

    /// Example history for screenshots.
    static var sampleVersions: [Version] {
        let now = Date()
        func v(_ item: String, _ ago: Double, _ reason: Version.Reason, _ by: String) -> Version {
            Version(id: "\(item)#\(Int(ago))", item: item, savedAt: now.addingTimeInterval(-ago), reason: reason, by: by,
                    kind: .password, agentSafe: false, note: "", service: "Neon", usedIn: nil)
        }
        return [
            v("shop/production/DATABASE_URL", 3 * 3600, .changed, "the Pistachio app"),
            v("shop/production/DATABASE_URL", 9 * 86400, .changed, "zsh › agent"),
            v("shop/production/DATABASE_URL", 40 * 86400, .restored, "the Pistachio app"),
            v("old-site/production/SENTRY_DSN", 2 * 86400, .deleted, "the Pistachio app"),
        ]
    }

    /// For views the window snapshot cannot capture (the floating glass sidebar, the menu bar panel).
    static func drawOffscreen<V: View>(_ view: V, to path: String) {
        // Tinted like the app's windows (paletteTint), which these parts are drawn outside of.
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).paletteTint())
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            // Views that size themselves after measuring (the menu bar panel's list) have settled by now.
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
    }
}
#endif
