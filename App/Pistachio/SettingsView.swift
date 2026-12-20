import AppKit
import PistachioCore
import SafariServices
import ServiceManagement
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    /// The sections shown: Membership only where there's a plan to show (the direct build links to the App Store
    /// version; the store build once Pro is on sale).
    static var visible: [SettingsSection] {
        #if PISTACHIO_APP_STORE
        return allCases.filter { $0 != .membership || ProEntitlement.onSale }
        #else
        return allCases
        #endif
    }

    case general, privacy, storage, developer, membership, about
    var id: Self { self }
    var title: String {
        switch self {
        case .general: return "General"
        case .privacy: return "Privacy"
        case .storage: return "Storage"
        case .developer: return "Developer"
        case .membership: return "Membership"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .privacy: return "hand.raised"
        case .storage: return "externaldrive"
        case .developer: return "terminal"
        case .membership: return "star"
        case .about: return "info.circle"
        }
    }
}

/// The Settings window: one tab per section, each a short form.
struct SettingsWindow: View {
    @Bindable var model: AppModel
    var body: some View {
        TabView(selection: $model.settingsSection) {
            ForEach(SettingsSection.visible) { section in
                SettingsView(model: model, section: section)
                    .tabItem { Label(section.title, systemImage: section.symbol) }
                    .tag(section)
            }
        }
        .frame(width: 620, height: 560)
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    var section: SettingsSection
    @AppStorage(AppPreferences.Key.appearance) private var appearance = "system"
    @AppStorage(AppPreferences.Key.icon) private var icon = AppPreferences.Icon.pistachio.rawValue
    @AppStorage(AppPreferences.Key.palette) private var palette = ""
    @AppStorage(AppPreferences.Key.clipboardSeconds) private var clipboardSeconds = AppPreferences.defaultClipboardSeconds
    @AppStorage(AppPreferences.Key.healthUnusedDays) private var healthUnusedDays = 90
    @AppStorage(AppPreferences.Key.healthOldMonths) private var healthOldMonths = 12
    @AppStorage(AppPreferences.Key.healthExpiryDays) private var healthExpiryDays = 14
    @AppStorage(AppPreferences.Key.healthOrphans) private var healthOrphans = true
    @AppStorage(AppPreferences.Key.revealSeconds) private var revealSeconds = AppPreferences.defaultRevealSeconds
    @AppStorage(AppPreferences.Key.hideOnDeactivate) private var hideOnDeactivate = true
    @AppStorage(AppPreferences.Key.lockApp) private var lockApp = true
    @AppStorage(AppPreferences.Key.lockAfterMinutes) private var lockAfterMinutes = AppPreferences.defaultLockMinutes
    @AppStorage(AppPreferences.Key.keepRunningFromDock) private var keepRunningFromDock = true
    @AppStorage(AppPreferences.Key.touchIDReuseMinutes) private var touchIDReuseMinutes = AppPreferences.defaultTouchIDReuseMinutes
    @State private var grantDefaults = AppPreferences().grantDefaults
    @State private var atLogin = false
    @State private var loginError: String?
    #if !PISTACHIO_APP_STORE
    @State private var checksForUpdates = false
    @State private var showingNotices = false
    @State private var installsUpdates = false
    @State private var removal: [Removal.Step] = []
    @State private var agentDefault = AgentDefault.isOn(home: URL(fileURLWithPath: NSHomeDirectory()))
    @State private var agentDefaultError: String?
    @State private var removalLogin = false
    @State private var confirmingRemoval = false
    @State private var removalResult: String?
    #endif

    var body: some View {
        Form {
            switch section {
            case .general: general
            case .privacy: privacy
            case .storage: storage
            case .developer: developer
            case .membership: MembershipSettings()
            case .about: about
            }
        }
        .formStyle(.grouped)
        .onAppear {
            atLogin = model.opensAtLogin
            #if !PISTACHIO_APP_STORE
            checksForUpdates = AppUpdater.shared.controller?.updater.automaticallyChecksForUpdates ?? false
            installsUpdates = AppUpdater.shared.controller?.updater.automaticallyDownloadsUpdates ?? false
            #endif
            model.checkLegacy()
        }
    }

    @ViewBuilder private var general: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearance) {
                Text("Follow macOS").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            Picker("Icon", selection: Binding(get: { AppPreferences.Icon(preference: icon).rawValue }, set: { icon = $0 })) {
                ForEach(AppPreferences.Icon.allCases, id: \.rawValue) { choice in
                    Label {
                        Text(choice.title)
                    } icon: {
                        Image(nsImage: AppBranding.image(for: choice)).resizable().scaledToFit().frame(width: 28, height: 28)
                    }
                    .tag(choice.rawValue)
                }
            }
            .pickerStyle(.radioGroup)
            Picker("Palette", selection: Binding(get: { AppPreferences.Palette(preference: palette, iconPreference: icon).rawValue }, set: { palette = $0 })) {
                ForEach(AppPreferences.Palette.allCases, id: \.rawValue) { choice in
                    Label {
                        Text(choice.title)
                    } icon: {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(AppPalette.fill(choice)).frame(width: 14, height: 14)
                    }
                    .tag(choice.rawValue)
                }
            }
            SettingsNote("The icon changes the Dock icon, menu bar symbol and marks inside the app; Finder and Safari keep the bundled Pistachio icon. The palette colours selections, highlights and buttons; until you pick one it follows the icon.")
            SettingsNote("Preferences are saved on this Mac. They do not change the settings on your other Macs.")
        }
        Section("Startup & Dock") {
            Toggle("Open Pistachio at login", isOn: Binding(get: { atLogin }, set: { on in
                loginError = model.setOpensAtLogin(on)
                atLogin = model.opensAtLogin
            }))
            if let loginError { Text(loginError).font(.callout).foregroundStyle(.red) }
            Toggle("Keep running in the menu bar when I quit", isOn: $keepRunningFromDock)
            SettingsNote("When enabled, quitting from the Dock or with ⌘Q closes the window and leaves Pistachio in the menu bar for your commands and agents. Quit in the menu bar panel always exits the app.")
        }
        #if !PISTACHIO_APP_STORE
        Section("Remove Pistachio") {
            Button("Remove Pistachio's Files…") {
                removal = model.removalPlan()
                removalLogin = model.opensAtLogin
                removalResult = removal.isEmpty && !removalLogin ? "Nothing to remove: Pistachio hasn't changed anything outside the app." : nil
                confirmingRemoval = removalResult == nil
            }
            if let removalResult { SettingsNote(removalResult) }
            SettingsNote("Undoes what setup changed outside the app before you move it to the Trash: Open at login, the pst links, and Pistachio's entries, skills and instructions in your agents. Your items, their history and the access log stay in your keychain.")
        }
        .confirmationDialog("Remove Pistachio's files?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                let steps = removal, login = removalLogin
                Task {
                    removalResult = await model.removeFiles(steps, login: login) ?? "Done. You can move Pistachio to the Trash; your items are still in your keychain."
                    atLogin = model.opensAtLogin
                }
            }
        } message: {
            let home = URL(fileURLWithPath: NSHomeDirectory())
            Text(((removalLogin ? ["Turn off Open at login"] : []) + removal.map { $0.describe(home: home) }).joined(separator: "\n"))
        }
        #endif
    }

    @ViewBuilder private var privacy: some View {
        Section("Review") {
            Picker("Flag credentials not used in", selection: $healthUnusedDays) {
                ForEach(AppPreferences.unusedChoices, id: \.self) { Text($0 == 0 ? "Don't check" : "\($0) days").tag($0) }
            }
            Picker("Flag credentials unchanged for", selection: $healthOldMonths) {
                ForEach(AppPreferences.oldChoices, id: \.self) { Text($0 == 0 ? "Don't check" : "\($0) months").tag($0) }
            }
            Picker("Flag credentials expiring within", selection: $healthExpiryDays) {
                ForEach(AppPreferences.expiryChoices, id: \.self) { Text($0 == 0 ? "Don't check" : "\($0) days").tag($0) }
            }
            Toggle("Flag items in no environment, and environments naming missing items", isOn: $healthOrphans)
            SettingsNote("Review checks these on this Mac from your items, the expiry dates you enter, environments and access log. Nothing is sent anywhere.")
        }
        Section("Lock") {
            Toggle("Lock Pistachio automatically", isOn: $lockApp)
            Picker("Lock after", selection: $lockAfterMinutes) {
                ForEach(AppPreferences.lockChoices, id: \.self) { Text($0 == 60 ? "1 hour away" : $0 == 1 ? "1 minute away" : "\($0) minutes away").tag($0) }
            }
            .disabled(!lockApp)
            Button("Lock Now") { model.lock(byHand: true) }
            SettingsNote("Pistachio locks when it opens, when your Mac sleeps or the screen locks, and after the time you choose here away from Pistachio. Touch ID or your Mac password unlocks it. The lock covers the window and the menu bar; requests from commands, agents and Safari keep asking for approval as before.")
        }
        Section("Values & Clipboard") {
            Picker("Clear copied values after", selection: $clipboardSeconds) {
                ForEach(AppPreferences.clipboardChoices, id: \.self) { Text("\($0) seconds").tag($0) }
            }
            SettingsNote("Copied values stay on this Mac and are marked for compatible clipboard managers to skip. Clearing leaves anything you copied afterward alone.")
            Picker("Hide revealed values after", selection: $revealSeconds) {
                ForEach(AppPreferences.revealChoices, id: \.self) { Text("\($0) seconds").tag($0) }
            }
            Toggle("Hide values when Pistachio loses focus", isOn: $hideOnDeactivate)
                .onChange(of: hideOnDeactivate) { _, on in if on { model.concealRevealedValues() } }
            Button("Hide Revealed Values Now") { model.concealRevealedValues() }
                .disabled(model.revealed.isEmpty && model.revealedVersions.isEmpty)
            SettingsNote("Timer changes apply the next time you copy or reveal a value. Revealing a value still asks for approval when required.")
        }
        Section("Approval & Grants") {
            LabeledContent("Approval method", value: model.broker.approver.method)
            Picker("Ask for Touch ID again after", selection: $touchIDReuseMinutes) {
                ForEach(AppPreferences.touchIDReuseChoices, id: \.self) { Text($0 == 0 ? "Every approval" : $0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
            }
            SettingsNote("After Touch ID or your Mac password, for an approval or to unlock Pistachio, approvals in that time need only a click. Production, pushes, programs that aren't Pistachio's command-line tool and requests from another computer always ask again, and locking Pistachio or your Mac ends it.")
            SettingsNote("Allow Once authorizes one read request. Repeated reads need an explicit grant or an item set to No Approval. These preferences never bypass approval.")
            LabeledContent("Active grants", value: "\(model.grants.count)")
            Button("Review Grants…") { model.filter = .grants }
            SettingsNote("Revoking a grant stops future reads through it. It cannot recall a value already released to a process.")
        }
        grantDefaultsSection
    }

    @ViewBuilder private var grantDefaultsSection: some View {
        Section("Allow from This Folder") {
            grantDefaultRow("Everything else", grantDefaults.standard) { grantDefaults.standard = $0 }
            ForEach(grantDefaults.scoped.keys.sorted(), id: \.self) { scope in
                grantDefaultRow(GrantDefaults.title(scope), grantDefaults.scoped[scope] ?? .standard,
                                remove: { grantDefaults.scoped[scope] = nil }) { grantDefaults.scoped[scope] = $0 }
            }
            Menu("Add a Project or Environment") {
                ForEach(model.projects, id: \.self) { project in
                    Menu(project) {
                        Button("All of \(project)") { grantDefaults.scoped[project] = grantDefaults.standard }
                        ForEach(model.environments(in: project), id: \.self) { env in
                            Button(env) { grantDefaults.scoped["\(project)/\(env)"] = grantDefaults.standard }
                        }
                    }
                }
                let environments = Set(model.projects.flatMap { model.environments(in: $0) }).sorted()
                if !environments.isEmpty {
                    Divider()
                    ForEach(environments, id: \.self) { env in
                        Button("\(env) in every project") { grantDefaults.scoped["*/\(env)"] = grantDefaults.standard }
                    }
                }
            }
            .fixedSize()
            SettingsNote("What an approval starts with ticked, and for how long. A project's environment comes before the project, the project before an environment in every project, and those before everything else. You still approve each request; this only saves changing the choice each time.")
        }
        .onChange(of: grantDefaults) { _, value in AppPreferences().grantDefaults = value }
    }

    private func grantDefaultRow(_ title: String, _ value: GrantDefault, remove: (() -> Void)? = nil,
                                 set: @escaping (GrantDefault) -> Void) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value.allow }, set: { set(GrantDefault(allow: $0, duration: value.duration)) }))
            Spacer()
            Picker("", selection: Binding(get: { value.duration }, set: { set(GrantDefault(allow: value.allow, duration: $0)) })) {
                ForEach(GrantDefault.durations, id: \.self) { Text(GrantDefault.title($0)).tag($0) }
            }
            .labelsHidden().fixedSize().disabled(!value.allow)
            if let remove {
                Button { remove() } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Remove")
            }
        }
    }

    @ViewBuilder private var storage: some View {
        Section("Keychain") {
            LabeledContent("Where values live", value: model.store.location)
            SettingsNote(model.synced ? "Values use iCloud Keychain. Pistachio cannot verify delivery to another Mac; that Mac needs iCloud Keychain enabled and the same Apple Account." : "This copy uses the local login keychain. iCloud Keychain requires a properly signed copy of Pistachio and iCloud Keychain enabled on your Mac.")
            if model.synced && !model.legacyItems.isEmpty {
                LabeledContent("Items in this Mac’s login keychain", value: "\(model.legacyItems.count)")
                Button("Move to iCloud Keychain") { Task { await model.moveLegacyItems() } }
                SettingsNote("macOS may ask for your login password as older items move.")
            }
        }
        Section("Project Files") {
            #if PISTACHIO_APP_STORE
            SettingsNote("File access permits reading or rewriting selected project files. It does not authorize releasing secrets. macOS may retain access to a previously opened file until Pistachio quits.")
            if model.authorizedResources.isEmpty { Text("No files or folders remembered.").foregroundStyle(.secondary) }
            ForEach(model.authorizedResources) { resource in
                LabeledContent {
                    Button("Remove") { model.forgetFileAccess(resource.id) }
                        .accessibilityLabel("Remove access to \(resource.path)")
                } label: {
                    Text(resource.path).font(.callout.monospaced()).textSelection(.enabled)
                    if model.fileAccess?.isActive(resource.id) != true { Text("Unavailable; choose it again when connected.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button("Allow Project Folder…") { model.chooseProjectFolder() }
            #else
            SettingsNote("The direct download uses your Mac user’s file permissions. You choose which project files to import or rewrite. Access to a file does not approve releasing a secret.")
            #endif
        }
    }

    @ViewBuilder private var developer: some View {
        Section("Command Line") {
            #if PISTACHIO_APP_STORE
            SettingsNote("The command-line tool, pistachio (pst or pist for short), is a separate, signed download. It connects to this app through an authenticated App Group endpoint, and every value it asks for is approved here.")
            Link("Get the Command-Line Tool", destination: AppModel.commandLineToolPage)
            #else
            if let tool = model.bundledTool {
                LabeledContent("Bundled CLI", value: tool.lastPathComponent)
                Button("Install Command Line Tool…") { model.installCommandLineTool() }
                SettingsNote("Links pst, pist and pistachio in ~/.local/bin to the copy inside the app, so they update with it. Existing files are left alone.")
            } else if let tool = model.installedTool {
                LabeledContent("Installed", value: (tool.path as NSString).abbreviatingWithTildeInPath)
                SettingsNote("Installed separately from this copy of Pistachio (by scripts/install.sh, Homebrew or the download), so update it the same way.")
            } else {
                Text("This copy of Pistachio has no command-line tool inside, and none is installed.").foregroundStyle(.secondary)
                Link("Command-line setup help", destination: SettingsLinks.support)
            }
            #endif
            SettingsNote("Commands run in your terminal. The command-line tool starts Pistachio when needed.")
        }
        #if !PISTACHIO_APP_STORE
        Section("Coding Agents") {
            let home = URL(fileURLWithPath: NSHomeDirectory())
            Toggle("Make Pistachio the default for secrets", isOn: Binding(get: { agentDefault }, set: { on in
                agentDefaultError = AgentDefault.set(on, home: home)
                agentDefault = AgentDefault.isOn(home: home)
            }))
            .disabled(AgentDefault.agents(home: home).isEmpty)
            if let agentDefaultError { Text(agentDefaultError).font(.callout).foregroundStyle(.red) }
            SettingsNote(AgentDefault.agents(home: home).isEmpty
                ? "No coding agent that keeps instructions in a file was found: Claude Code, Codex or Gemini CLI."
                : AgentDefault.detail(home: home, on: agentDefault))
        }
        #endif
        SafariExtensionSettings()
        LoginSiteSettings(store: model.broker.loginSites)
        Section("Activity") {
            Button("View Activity") { model.filter = .activity }
            Button("Show Access Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.accessLog]) }
            SettingsNote("The log records access decisions and caller context. Command arguments use heuristic redaction; avoid putting credentials in arguments.")
        }
    }

    @ViewBuilder private var about: some View {
        Section("Pistachio") {
            LabeledContent("Version", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))")
            Button("What's New in This Version…") { model.openWhatsNew() }
            Button("Show Welcome Again…") { model.openWelcome() }
            #if PISTACHIO_APP_STORE
            LabeledContent("Distribution", value: "Mac App Store")
            SettingsNote("Updates are delivered through the Mac App Store.")
            #else
            LabeledContent("Distribution", value: "Direct download")
            if let updater = AppUpdater.shared.controller?.updater {
                Toggle("Check for updates automatically", isOn: Binding(get: { checksForUpdates }, set: { on in
                    updater.automaticallyChecksForUpdates = on
                    checksForUpdates = updater.automaticallyChecksForUpdates
                }))
                // On by default (SUAutomaticallyUpdate): an update downloads in the background and installs when
                // Pistachio quits, which a background run does once idle, so the next start is already the new version.
                Toggle("Download updates in the background and install them when Pistachio quits", isOn: Binding(get: { installsUpdates }, set: { on in
                    updater.automaticallyDownloadsUpdates = on
                    installsUpdates = updater.automaticallyDownloadsUpdates
                }))
                .disabled(!checksForUpdates)
                CheckForUpdatesButton(updater: AppUpdater.shared)
            } else { SettingsNote("Automatic updates are unavailable in this build.") }
            #endif
        }
        #if !PISTACHIO_APP_STORE
        Section("Acknowledgements") {
            Button("Third-Party Notices…") { showingNotices = true }
            SettingsNote("Automatic updates use Sparkle, under its MIT license. The notices list the copyright holders of Sparkle and the code it includes.")
        }
        .sheet(isPresented: $showingNotices) { ThirdPartyNotices() }
        #endif
        Section("Snack Studio") {
            if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String, !copyright.isEmpty {
                LabeledContent("Copyright", value: copyright.replacingOccurrences(of: "Copyright ", with: ""))
            }
            LabeledContent("License", value: "Functional Source License 1.1")
            Link("Pistachio Website", destination: SettingsLinks.website)
        }
        Section("Help & Policies") {
            Link("Pistachio Help", destination: SettingsLinks.support)
            Link("Privacy Policy", destination: SettingsLinks.privacy)
            Link("Terms of Use", destination: SettingsLinks.terms)
            Link("Report a Security Issue", destination: URL(string: "mailto:info@snackstud.io?subject=Security")!)
        }
    }
}

/// Pistachio for Safari ships inside the app; Safari lists it once the app has run, and the user turns it on in Safari's
/// own settings. Apple offers no way for an app to turn its extension on, only to open that page with it selected.
enum SafariExtension {
    static let identifier = (Bundle.main.bundleIdentifier ?? "io.snackstud.latchkey") + ".safari"

    /// On the main queue: whether it's on, or nil when Safari couldn't say (it hasn't seen this copy's extension yet).
    static func state(_ done: @escaping @MainActor (Bool?) -> Void) {
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: identifier) { state, _ in
            let on = state?.isEnabled
            DispatchQueue.main.async { done(on) }
        }
    }

    /// On the main queue: why Safari's Extensions settings didn't open, or nil when they did.
    static func openSettings(_ done: @escaping @MainActor (String?) -> Void) {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: identifier) { failure in
            let message = failure.map { "Couldn't open Safari's settings: \($0.localizedDescription)" }
            DispatchQueue.main.async { done(message) }
        }
    }
}

private struct SafariExtensionSettings: View {
    @State private var enabled: Bool?
    @State private var error: String?

    var body: some View {
        Section("Safari Extension") {
            LabeledContent("Pistachio for Safari", value: enabled.map { $0 ? "On" : "Off" } ?? "Not found in Safari")
            Button(enabled == true ? "Open Safari Extension Settings…" : "Turn On in Safari…") { open() }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            SettingsNote("Saves a new key from the page where you made it, and fills saved keys into the sites they belong to. Safari opens its Extensions settings with Pistachio selected: tick it, then allow it on the sites you use. Every save and fill still asks here.")
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { SafariExtension.state { enabled = $0 } }

    private func open() {
        error = nil
        SafariExtension.openSettings { error = $0 }
    }
}

/// Sites where the extension offers to save a sign-in (LoginSites), beyond those an agent just asked for.
private struct LoginSiteSettings: View {
    let store: LoginSiteStore
    @State private var sites = LoginSites()
    @State private var typed = ""
    @State private var error: String?

    var body: some View {
        Section("Save Sign-ins") {
            ForEach(sites.offered, id: \.self) { row($0, "Offers to save") }
            ForEach(sites.never, id: \.self) { row($0, "Never offers") }
            HStack {
                TextField("Site", text: $typed, prompt: Text("such as github.com")).onSubmit(add)
                Button("Add", action: add).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            SettingsNote("When an agent needs a login Pistachio doesn't have, the extension offers to save it the next time you open that site's sign-in page, for a day. It also offers on the sites you add here until a login is saved, and nowhere else. The password is read only after you press Save, and you approve each one.")
        }
        .onAppear { sites = store.sites }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in sites = store.sites }
    }

    private func row(_ site: String, _ what: String) -> some View {
        LabeledContent(site) {
            HStack {
                Text(what)
                Button { change { $0.forget(site) } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(site)")
                    .help("Remove \(site)")
            }
        }
    }

    private func add() {
        guard let host = LoginSites.host(typed) else { error = "Give a site such as github.com."; return }
        error = nil
        typed = ""
        change { $0.offer(host) }
    }

    private func change(_ body: (inout LoginSites) -> Void) {
        store.change(body)
        sites = store.sites
    }
}

private struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

private enum SettingsLinks {
    static let website = URL(string: "https://secretsinashell.com/")!
    static let support = URL(string: "https://secretsinashell.com/support.html")!
    static let privacy = URL(string: "https://secretsinashell.com/privacy.html")!
    static let terms = URL(string: "https://secretsinashell.com/terms.html")!
}

private struct MembershipSettings: View {
    #if PISTACHIO_APP_STORE
    @ObservedObject private var pro = ProEntitlement.shared
    #endif
    var body: some View {
        Section("Your Plan") {
            #if PISTACHIO_APP_STORE
            LabeledContent("Plan", value: !pro.hasResolved ? "Checking purchases…" : pro.isPro ? "Pistachio Pro" : "Pistachio Free")
            LabeledContent("Billing", value: !pro.hasResolved ? "Checking…" : pro.isPro ? "One-time purchase · No renewal" : "No charges on Free")
            if let date = pro.purchaseDate { LabeledContent("Purchased", value: date.formatted(date: .long, time: .omitted)) }
            #else
            LabeledContent("Plan", value: "Pistachio Free")
            LabeledContent("Distribution", value: "Direct download")
            SettingsNote("Pro ownership is verified in the Mac App Store version. This copy does not read your App Store purchases.")
            #endif
            SettingsNote("Everything in Pistachio today is free, including storage, approvals, grants, running commands, import, export and restoring your secrets.")
        }
        Section("Pistachio Pro") {
            SettingsNote("Pro is a one-time purchase for future additions. There are no recurring charges or renewals. Planned features are described on the pricing page.")
            #if PISTACHIO_APP_STORE
            if pro.hasResolved && !pro.isPro {
                if let product = pro.product {
                    LabeledContent("One-time price", value: product.displayPrice)
                    Button("Buy Pistachio Pro for \(product.displayPrice)") { Task { await pro.buy() } }
                        .disabled(pro.busy)
                } else {
                    Text(pro.busy ? "Checking App Store availability…" : "Pro is not available to purchase right now.").foregroundStyle(.secondary)
                    Button("Check Availability") { Task { await pro.reload() } }.disabled(pro.busy)
                }
            } else if pro.isPro {
                Label("Your Pro purchase is verified by the App Store.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            }
            Button("Restore Purchases") { Task { await pro.restore() } }.disabled(pro.busy)
            if pro.busy { ProgressView().controlSize(.small).accessibilityLabel("Updating purchases") }
            if let message = pro.message { SettingsNote(message) }
            SettingsNote("Restore uses the Apple Account signed in to the App Store. Pistachio does not have a separate billing account.")
            #else
            Link("View Plans & App Store Availability", destination: ProLinks.pricing)
            #endif
        }
        Section("Purchase Support") {
            Link("Plans & Pricing", destination: ProLinks.pricing)
            Link("Get Help with a Purchase", destination: SettingsLinks.support)
            Link("Terms of Use", destination: SettingsLinks.terms)
            Link("Privacy Policy", destination: SettingsLinks.privacy)
        }
    }
}

/// The licenses of third-party code in this build (ThirdPartyNotices.txt, bundled with the app), shown in full.
private struct ThirdPartyNotices: View {
    @Environment(\.dismiss) private var dismiss
    private let text = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The notices file is missing from this build."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Third-Party Notices").font(.title2.weight(.semibold))
            ScrollView {
                Text(text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 620, height: 420)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
    }
}
