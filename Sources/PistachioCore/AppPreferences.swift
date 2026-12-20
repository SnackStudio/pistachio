import Foundation

/// Local presentation and handling preferences. These never change broker authorization or Pro ownership.
public struct AppPreferences {
    public enum Key {
        public static let appearance = "appearance"
        public static let icon = "appIconChoice"
        public static let palette = "paletteChoice"
        public static let clipboardSeconds = "clipboardClearSeconds"
        public static let revealSeconds = "revealSeconds"
        public static let hideOnDeactivate = "hideValuesOnDeactivate"
        public static let keepRunningFromDock = "keepRunningFromDock"
        public static let lockApp = "lockApp"
        public static let lockAfterMinutes = "lockAfterMinutes"
        public static let lastSeenVersion = "lastSeenVersion"
        public static let welcomeDone = "welcomeDone"
        public static let declinedMove = "declinedMoveToApplications"
        public static let healthUnusedDays = "healthUnusedDays"
        public static let healthOldMonths = "healthOldMonths"
        public static let healthOrphans = "healthOrphans"
        public static let healthExpiryDays = "healthExpiryDays"
        public static let touchIDReuseMinutes = "touchIDReuseMinutes"
        public static let grantDefaults = "grantDefaults"
        public static let loginSites = "loginSites"
    }
    public static let clipboardChoices = [15, 30, 60, 120]
    public static let revealChoices = [10, 30, 60]
    public static let defaultClipboardSeconds = 60
    public static let defaultRevealSeconds = 30
    /// How long Latchkey can be in the background before its window locks.
    public static let lockChoices = [1, 5, 15, 60]
    public static let defaultLockMinutes = 5
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public enum Icon: String, CaseIterable, Sendable {
        case pistachio, key

        public var title: String { self == .pistachio ? "Pistachio" : "Key" }
        public init(preference: String?) { self = preference.flatMap(Self.init(rawValue:)) ?? .pistachio }
        /// The palette used until one is chosen: green with the pistachio, blue with the key.
        public var defaultPalette: Palette { self == .pistachio ? .pistachio : .blue }
    }

    public var icon: Icon { Icon(preference: defaults.string(forKey: Key.icon)) }

    /// The app's accent colour, chosen apart from the icon. Until one is chosen it follows the icon (`defaultPalette`).
    public enum Palette: String, CaseIterable, Sendable {
        case pistachio, blue, plum, graphite

        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        public init(preference: String?, icon: Icon) {
            self = preference.flatMap(Self.init(rawValue:)) ?? icon.defaultPalette
        }
        /// Resolves the stored strings, as views reading both preferences do.
        public init(preference: String?, iconPreference: String?) {
            self.init(preference: preference, icon: Icon(preference: iconPreference))
        }
    }

    public var palette: Palette { Palette(preference: defaults.string(forKey: Key.palette), icon: icon) }

    public var clipboardSeconds: Int { Self.clipboardSeconds(defaults.integer(forKey: Key.clipboardSeconds)) }

    /// A clipboard delay as given (a preference, or a request's `clearAfter`), or the default when it isn't a choice.
    public static func clipboardSeconds(_ value: Int?) -> Int {
        guard let value, clipboardChoices.contains(value) else { return defaultClipboardSeconds }
        return value
    }
    public var revealSeconds: Int {
        let value = defaults.integer(forKey: Key.revealSeconds)
        return Self.revealChoices.contains(value) ? value : Self.defaultRevealSeconds
    }
    /// Review's credential checks (CredentialHealth). 0 turns the unused, old or expiry check off.
    public static let unusedChoices = [0, 30, 90, 180]
    public static let oldChoices = [0, 6, 12, 24]
    public static let expiryChoices = [0, 7, 14, 30, 60]
    public var healthUnusedDays: Int { defaults.object(forKey: Key.healthUnusedDays) as? Int ?? 90 }
    public var healthOldMonths: Int { defaults.object(forKey: Key.healthOldMonths) as? Int ?? 12 }
    public var healthExpiryDays: Int { defaults.object(forKey: Key.healthExpiryDays) as? Int ?? 14 }
    public var healthOrphans: Bool { defaults.object(forKey: Key.healthOrphans) as? Bool ?? true }

    public var hideOnDeactivate: Bool { defaults.object(forKey: Key.hideOnDeactivate) as? Bool ?? true }
    public var keepRunningFromDock: Bool { defaults.object(forKey: Key.keepRunningFromDock) as? Bool ?? true }
    /// Lock the window and menu bar panel at launch, after `lockAfterMinutes` away, and when the Mac sleeps.
    public var lockApp: Bool { defaults.object(forKey: Key.lockApp) as? Bool ?? true }
    public var lockAfterMinutes: Int {
        let value = defaults.integer(forKey: Key.lockAfterMinutes)
        return Self.lockChoices.contains(value) ? value : Self.defaultLockMinutes
    }

    /// After Touch ID or the Mac password, approvals for that long need only a click (`ApprovalRequest.canReuseTouchID`).
    /// 0 asks every time. Locking Pistachio ends it early.
    public static let touchIDReuseChoices = [0, 1, 5, 15]
    public static let defaultTouchIDReuseMinutes = 5
    public var touchIDReuseMinutes: Int {
        guard let value = defaults.object(forKey: Key.touchIDReuseMinutes) as? Int, Self.touchIDReuseChoices.contains(value) else {
            return Self.defaultTouchIDReuseMinutes
        }
        return value
    }

    /// What the approval panel pre-selects for Allow from this folder, by scope (`GrantDefaults`).
    public var grantDefaults: GrantDefaults {
        get { defaults.data(forKey: Key.grantDefaults).flatMap { try? JSONDecoder().decode(GrantDefaults.self, from: $0) } ?? GrantDefaults() }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.grantDefaults) }
    }

    /// Whether to show What's New for `version`, remembering that it has been: once after each update. A Mac that has
    /// never recorded a version shows it only if Latchkey was already in use there (`existingUser`), so a first install
    /// opens to the app, not to release notes.
    public func takeWhatsNew(for version: String, existingUser: Bool) -> Bool {
        let last = defaults.string(forKey: Key.lastSeenVersion)
        defaults.set(version, forKey: Key.lastSeenVersion)
        return last.map { $0 != version } ?? existingUser
    }

    /// Whether to open the welcome window. A Mac where Pistachio was already in use (it has items, or has recorded a
    /// version) never sees it and is marked done; otherwise it opens until `finishWelcome()`. Call before `takeWhatsNew`.
    public func needsWelcome(existingUser: Bool) -> Bool {
        if defaults.bool(forKey: Key.welcomeDone) { return false }
        if existingUser || defaults.string(forKey: Key.lastSeenVersion) != nil {
            finishWelcome()
            return false
        }
        return true
    }

    /// Closing the welcome early counts too: everything it asks is in Settings.
    public func finishWelcome() { defaults.set(true, forKey: Key.welcomeDone) }

    /// "Don't ask again" in the offer to move the app to Applications.
    public var declinedMove: Bool {
        get { defaults.bool(forKey: Key.declinedMove) }
        nonmutating set { defaults.set(newValue, forKey: Key.declinedMove) }
    }
}

/// What the approval panel pre-selects for Allow from this folder: whether it's ticked and for how long. It only sets
/// the panel's starting choice; the person still approves, and the grant is made only from what they approve.
public struct GrantDefault: Codable, Equatable, Sendable {
    public var allow: Bool
    /// Seconds, or `untilAgentQuits`, or `GrantStore.untilRevoked`.
    public var duration: TimeInterval

    /// Until the agent the caller runs under quits; one hour for a caller that runs under none.
    public static let untilAgentQuits: TimeInterval = -1
    public static let durations: [TimeInterval] = [untilAgentQuits, 3600, 8 * 3600, 86400, 7 * 86400, GrantStore.untilRevoked]
    public static let standard = GrantDefault(allow: false, duration: untilAgentQuits)

    public init(allow: Bool, duration: TimeInterval) {
        self.allow = allow
        self.duration = Self.durations.contains(duration) ? duration : Self.untilAgentQuits
    }

    public static func title(_ duration: TimeInterval, agent: String? = nil) -> String {
        switch duration {
        case untilAgentQuits: return "until \(agent ?? "the agent") quits"
        case 3600: return "for 1 hour"
        case 8 * 3600: return "for 8 hours"
        case 86400: return "for 1 day"
        case 7 * 86400: return "for 7 days"
        default: return "until revoked"
        }
    }
}

/// Allow from this folder defaults by scope. A scope is `project/environment`, `project`, `*/environment` (that
/// environment in every project) or the default for everything; the most specific one that matches a request wins.
public struct GrantDefaults: Codable, Equatable, Sendable {
    public var standard: GrantDefault = .standard
    public var scoped: [String: GrantDefault] = [:]

    public init(standard: GrantDefault = .standard, scoped: [String: GrantDefault] = [:]) {
        self.standard = standard
        self.scoped = scoped
    }

    /// The default for a request releasing `names`. Names in more than one project or environment use the most
    /// specific scope they all share.
    public func resolve(_ names: [String]) -> GrantDefault {
        let places = names.map { name -> (project: String?, environment: String?) in
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.count >= 3 ? (parts[0], parts[1]) : (nil, nil)
        }
        let projects = Set(places.map(\.project)), environments = Set(places.map(\.environment))
        let project: String? = projects.count == 1 ? projects.first! : nil
        let environment: String? = environments.count == 1 ? environments.first! : nil
        let order = [project.flatMap { p in environment.map { "\(p)/\($0)" } }, project, environment.map { "*/\($0)" }]
        for case let scope? in order { if let rule = scoped[scope] { return rule } }
        return standard
    }

    /// How a scope reads in Settings.
    public static func title(_ scope: String) -> String {
        if scope.hasPrefix("*/") { return "\(scope.dropFirst(2)) in every project" }
        return scope
    }
}
