import Foundation

/// Where the browser extension may offer to save a sign-in (SnackStudio/pistachio#204): the sites you listed in
/// Settings, and never the ones you turned down. Besides these, a site is offered only for a day after an agent's
/// sign-in there found no login or a refused one (`SignInRegistry.wantedSite`). Everywhere else the extension is silent.
public struct LoginSites: Codable, Equatable, Sendable {
    public var offered: [String]
    public var never: [String]

    public init(offered: [String] = [], never: [String] = []) {
        self.offered = offered
        self.never = never
    }

    /// Whether `site` is `host` or a domain above it.
    public static func covers(_ site: String, _ host: String) -> Bool { host == site || host.hasSuffix("." + site) }

    /// The most specific of `sites` that covers `host`.
    public static func covering(_ host: String, in sites: some Sequence<String>) -> String? {
        sites.filter { covers($0, host) }.max { $0.count < $1.count }
    }

    /// A site as typed ("github.com", "https://github.com/login"), as a host name; nil when it isn't an https site.
    public static func host(_ typed: String) -> String? {
        guard let host = SignIn.host(site: typed, url: nil), host.contains("."), Services.fillHost("https://" + host) != nil else { return nil }
        return host
    }

    /// Lists `host`, dropping any Never that would silence it.
    public mutating func offer(_ host: String) {
        never.removeAll { Self.covers($0, host) }
        if !offered.contains(host) { offered = (offered + [host]).sorted() }
    }

    /// Never offers on `host`, dropping what it covers from the list.
    public mutating func decline(_ host: String) {
        offered.removeAll { Self.covers(host, $0) }
        if !never.contains(host) { never = (never + [host]).sorted() }
    }

    public mutating func forget(_ host: String) {
        offered.removeAll { $0 == host }
        never.removeAll { $0 == host }
    }

    /// A name for a new login on `host` that no item has: GITHUB_LOGIN for github.com, then GITHUB_LOGIN_2.
    public static func itemName(for host: String, taken: Set<String>) -> String {
        let generic: Set<String> = ["www", "login", "signin", "auth", "account", "accounts", "id", "sso", "app"]
        var labels = host.lowercased().split(separator: ".").map(String.init)
        while labels.count > 2, generic.contains(labels[0]) { labels.removeFirst() }
        if labels.count > 1 { labels.removeLast() }
        var name = labels.joined(separator: "_").uppercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()
        if name.first?.isLetter != true { name = "SITE_" + name }
        name = String(name.prefix(60)) + "_LOGIN"
        guard taken.contains(name) else { return name }
        var n = 2
        while taken.contains("\(name)_\(n)") { n += 1 }
        return "\(name)_\(n)"
    }
}

/// Keeps `LoginSites` in the app's preferences, or in memory (tests and the window-less broker).
public final class LoginSiteStore: @unchecked Sendable {
    private let defaults: UserDefaults?
    private let lock = NSLock()
    private var memory = LoginSites()

    public init(defaults: UserDefaults? = nil) { self.defaults = defaults }

    public var sites: LoginSites {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    public func change(_ body: (inout LoginSites) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var sites = read()
        body(&sites)
        memory = sites
        defaults?.set(try? JSONEncoder().encode(sites), forKey: AppPreferences.Key.loginSites)
    }

    private func read() -> LoginSites {
        guard let defaults else { return memory }
        return defaults.data(forKey: AppPreferences.Key.loginSites).flatMap { try? JSONDecoder().decode(LoginSites.self, from: $0) } ?? LoginSites()
    }
}
