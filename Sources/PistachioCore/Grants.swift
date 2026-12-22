import Foundation
import Security

/// Standing permission to read some items from one folder (and the folders inside it) until a set time,
/// without asking. Made from an approval ("Allow here for 1 hour") or ahead of time, e.g. before stepping
/// away while an agent works. Kept on this Mac only: folders are per-machine.
public struct Grant: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var names: [String]
    /// Absolute path. Covers this folder and everything below it.
    public var folder: String
    /// `Date.distantFuture` for a grant that lasts until revoked (`GrantStore.untilRevoked`).
    public var expires: Date
    public var created: Date
    /// Who asked for it, as the approval described them ("zsh › claude", "the Pistachio app").
    public var createdBy: String
    /// The git repository (its common `.git` directory) the folder belongs to, if any. Commands run from any of
    /// that repository's worktrees are covered too, wherever the worktree lives.
    public var repo: String?
    /// Only for programs started under this process (an agent), and only while it runs.
    public var session: GrantSession?
    /// Only for these commands, started by Latchkey's own `latchkey run`. An entry covers a command that is the
    /// same words or starts with them: "npm test" covers "npm test -- --watch=false".
    public var commands: [[String]]?
    /// How many more requests it covers; nil for no limit.
    public var usesLeft: Int?
    /// A sign-in grant (SignIn): these login items may be used to sign in to `hosts` without asking. It never releases
    /// a value to the caller. Its `names` stay empty, so a build that doesn't know sign-in grants matches nothing.
    public var signIn: [String]?
    public var hosts: [String]?
    /// A fill grant: Pistachio's browser extensions may fill these login items into a sign-in form on `hosts` when the
    /// page loads, without asking. Made from a fill approval with Always fill here. Not tied to a folder; it never
    /// releases a value to a command or an agent, and `signIn` and `names` stay empty, so nothing else matches it.
    public var autofill: [String]?


    /// Lasts until revoked: no end date.
    public var untilRevoked: Bool { expires.timeIntervalSince(created) >= GrantStore.untilRevoked }

    /// When it ends, as a phrase: "until revoked", "2 hours left", "under 2 minutes left".
    public func whenItEnds(relativeTo now: Date = Date()) -> String {
        if untilRevoked { return "until revoked" }
        let left = expires.timeIntervalSince(now)
        return left < 90 ? "under 2 minutes left" : "\(GrantStore.describe(left)) left"
    }
    public init(id: String = Grant.newID(), names: [String], folder: String, expires: Date,
                created: Date = Date(), createdBy: String, repo: String? = nil, session: GrantSession? = nil,
                commands: [[String]]? = nil, usesLeft: Int? = nil, signIn: [String]? = nil, hosts: [String]? = nil,
                autofill: [String]? = nil) {
        self.signIn = signIn?.sorted()
        self.autofill = autofill?.sorted()
        self.hosts = hosts?.sorted()
        self.id = id
        self.names = names.sorted()
        self.folder = Grant.normalize(folder)
        self.expires = expires
        self.created = created
        self.createdBy = createdBy
        self.repo = repo
        self.session = session
        self.commands = commands
        self.usesLeft = usesLeft
    }

    /// Whether it covers `name` for this caller now: the folder and time, then any session, command and use limits.
    /// `command` is what the caller is about to run, when known.
    public func allows(_ name: String, cwd: String, ancestors: [ProcessStamp], command: [String]?, now: Date = Date()) -> Bool {
        guard covers(name, cwd: cwd, now: now) else { return false }
        if let usesLeft, usesLeft <= 0 { return false }
        if let session {
            guard session.process.isRunning, ancestors.contains(session.process) else { return false }
        }
        if let commands {
            guard let command, commands.contains(where: { command.starts(with: $0) }) else { return false }
        }
        return true
    }

    /// Whether it lets this caller sign in to `host` with `item` now: a sign-in grant for that item and host, the
    /// folder and time, then any session limit.
    public func allowsSignIn(_ item: String, host: String, cwd: String, ancestors: [ProcessStamp], now: Date = Date()) -> Bool {
        guard let signIn, signIn.contains(item), let hosts, hosts.contains(host), expires > now, !cwd.isEmpty else { return false }
        if let usesLeft, usesLeft <= 0 { return false }
        let c = Grant.normalize(cwd)
        guard c == folder || c.hasPrefix(folder == "/" ? "/" : folder + "/") || (repo != nil && Repo.commonDir(for: c) == repo) else { return false }
        if let session {
            guard session.process.isRunning, ancestors.contains(session.process) else { return false }
        }
        return true
    }

    /// Where it applies, as shown: a fill grant's site, else its folder.
    public var place: String { autofill != nil ? (hosts ?? []).joined(separator: ", ") : Broker.tilde(folder) }

    /// Whether it lets a browser extension fill `item` on `host` now: a fill grant for that item and exactly that host.
    public func allowsAutofill(_ item: String, host: String, now: Date = Date()) -> Bool {
        guard let autofill, autofill.contains(item), let hosts, hosts.contains(host), expires > now else { return false }
        if let usesLeft, usesLeft <= 0 { return false }
        return true
    }

    /// The limits beyond folder and time, as words: "only npm test, until claude quits, 1 use left".
    /// The items the grant is about, for showing it: what it lets commands read, or the logins it lets agents sign in
    /// with.
    public var shownNames: [String] { names.isEmpty ? signIn ?? autofill ?? [] : names }

    public var limits: String {
        var parts: [String] = []
        if let autofill, let hosts { parts.append("fill on " + hosts.joined(separator: ", ") + " without asking, as " + autofill.joined(separator: ", ")) }
        if let signIn, let hosts { parts.append("sign in to " + hosts.joined(separator: ", ") + " as " + signIn.joined(separator: ", ")) }
        if let commands { parts.append("only " + commands.map { $0.joined(separator: " ") }.joined(separator: " or ")) }
        if let session { parts.append("until \(session.name) quits") }
        if let usesLeft { parts.append("\(usesLeft) use\(usesLeft == 1 ? "" : "s") left") }
        return parts.joined(separator: ", ")
    }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
    }

    static func normalize(_ path: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        p = (p as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// An entry is an item id, or a pattern for a whole project (`site/*`) or one environment of it
    /// (`site/production/*`), which also covers items added to it later.
    public static func isPattern(_ entry: String) -> Bool {
        guard entry.hasSuffix("/*") else { return false }
        let parts = entry.dropLast(2).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return (parts.count == 1 || parts.count == 2) && parts.allSatisfy(ItemID.isValidPart)
    }

    public static func entry(_ entry: String, matches id: String) -> Bool {
        isPattern(entry) ? id.hasPrefix(String(entry.dropLast())) : entry == id
    }

    public func covers(_ name: String, cwd: String, now: Date = Date()) -> Bool {
        guard expires > now, names.contains(where: { Grant.entry($0, matches: name) }), !cwd.isEmpty else { return false }
        let c = Grant.normalize(cwd)
        if c == folder || c.hasPrefix(folder == "/" ? "/" : folder + "/") { return true }
        if let repo, Repo.commonDir(for: c) == repo { return true }
        return false
    }
}

/// The process a session grant lasts as long as.
public struct GrantSession: Codable, Hashable, Sendable {
    public var process: ProcessStamp
    /// Its name, for showing: "claude".
    public var name: String

    public init(process: ProcessStamp, name: String) {
        self.process = process
        self.name = name
    }
}

/// Where grants are kept between launches.
public protocol GrantBacking: Sendable {
    func load() -> Data?
    /// False when the grants couldn't be stored, so a revoke or a spent use isn't reported as lasting when it isn't.
    func save(_ data: Data) -> Bool
}

/// Grants in one keychain item that only Latchkey can read or change, on this Mac only (not synced). A file would
/// let any program running as you write itself a grant.
public final class KeychainGrantBacking: GrantBacking, @unchecked Sendable {
    public static let service = "pistachio.grants"
    static let account = "grants"
    let items: KeychainStore
    let service: String

    /// Matches only this Mac's non-synced item: a synced item with the same name, from another device, is never read.
    /// `service` is for tests, which use a fixture service so they never touch the real grants.
    public init(mode: KeychainStore.Mode, service: String = KeychainGrantBacking.service) {
        items = KeychainStore(mode: mode, synchronizable: false)
        self.service = service
    }

    public func load() -> Data? {
        var q = items.query(Self.account, service: service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    public func save(_ data: Data) -> Bool {
        let q = items.query(Self.account, service: service)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Pistachio grants"
        if case .iCloud = items.mode { add[kSecAttrSynchronizable as String] = false }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// Grants kept for the life of the object, for tests and the windowless broker.
public final class MemoryGrantBacking: GrantBacking, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    public init() {}
    public func load() -> Data? { lock.withLock { data } }
    public func save(_ data: Data) -> Bool { lock.withLock { self.data = data }; return true }
}

/// The grants in effect. Expired grants are dropped on every read.
public final class GrantStore: @unchecked Sendable {
    /// A duration meaning "until revoked": the grant gets `Date.distantFuture` as its end, so a copy of Latchkey that
    /// predates it still reads it as a grant that hasn't ended. Any duration this long or longer means the same.
    public static let untilRevoked: TimeInterval = 100 * 365 * 86400
    private let backing: GrantBacking
    private var cache: [Grant] = []
    private let lock = NSLock()
    /// The last attempt to store the grants failed: what's in effect now may not survive a restart.
    public private(set) var saveFailed = false

    public init(backing: GrantBacking = MemoryGrantBacking()) {
        self.backing = backing
        reload()
    }

    /// Reads the stored list again. Another copy of Pistachio running at the same time (a direct download beside an
    /// App Store or TestFlight copy) shares the keychain item, so a list kept only in memory would miss its grants,
    /// keep honouring one it revoked, and count a single use once per copy (#181). Called under `lock` before every
    /// read and change. A list that can't be read counts as no grants, so a read asks for approval instead. After a
    /// save failed, the list in memory is what's in effect for this session (a revoke still ends the grant here), so it
    /// isn't replaced by the stored one until a save succeeds.
    private func reload() {
        guard !saveFailed else { return }
        if batchDepth > 0 {
            if batchLoaded { return }
            batchLoaded = true
        }
        guard let data = backing.load() else { cache = []; return }
        cache = (try? Wire.decoder().decode([Grant].self, from: data)) ?? []
    }

    private var batchDepth = 0
    private var batchLoaded = false

    /// Reads the stored list once, on first use inside `body`, instead of before every read and change. Each check is
    /// a keychain read (2 to 4 ms, #181), and a request can check grants once per item. The broker wraps each pass of
    /// a request in this, so a pass sees one consistent list, and the pass after an approval wait reads it again.
    public func batch<T>(_ body: () -> T) -> T {
        lock.withLock {
            batchDepth += 1
            if batchDepth == 1 { batchLoaded = false }
        }
        defer { lock.withLock { batchDepth -= 1 } }
        return body()
    }

    public func all(now: Date = Date()) -> [Grant] {
        lock.withLock {
            reload()
            let live = cache.filter { g in
                g.expires > now && (g.usesLeft ?? 1) > 0 && (g.session.map { $0.process.isRunning } ?? true)
            }
            if live.count != cache.count { cache = live; persist() }
            return live.sorted { $0.expires < $1.expires }
        }
    }

    /// The grant that lets this caller read `name` right now, if any.
    public func covering(_ name: String, cwd: String, ancestors: [ProcessStamp] = [], command: [String]? = nil,
                         now: Date = Date()) -> Grant? {
        all(now: now).first { $0.allows(name, cwd: cwd, ancestors: ancestors, command: command, now: now) }
    }

    /// The sign-in grant that lets this caller sign in to `host` with `item` right now, if any.
    public func coveringSignIn(_ item: String, host: String, cwd: String, ancestors: [ProcessStamp] = [], now: Date = Date()) -> Grant? {
        all(now: now).first { $0.allowsSignIn(item, host: host, cwd: cwd, ancestors: ancestors, now: now) }
    }

    /// The login items fill grants let browser extensions fill on `host` right now.
    public func autofillItems(host: String, now: Date = Date()) -> [(item: String, grant: Grant)] {
        all(now: now).flatMap { g in (g.autofill ?? []).filter { g.allowsAutofill($0, host: host, now: now) }.map { ($0, g) } }
    }

    /// Counts one use against each of these grants; a grant with no uses left ends. False when a use was counted here
    /// but couldn't be stored, so a restart or another copy of Pistachio would still see it unspent (#199): the caller
    /// then releases nothing. Grants without a use limit have nothing to store and always return true.
    @discardableResult
    public func used(_ ids: [String]) -> Bool {
        lock.withLock {
            reload()
            var changed = false
            for i in cache.indices where ids.contains(cache[i].id) {
                if let n = cache[i].usesLeft { cache[i].usesLeft = n - 1; changed = true }
            }
            guard changed else { return true }
            cache.removeAll { ($0.usesLeft ?? 1) <= 0 }
            persist()
            return !saveFailed
        }
    }

    @discardableResult
    public func add(names: [String], folder: String, duration: TimeInterval, createdBy: String, now: Date = Date(),
                    session: GrantSession? = nil, commands: [[String]]? = nil, uses: Int? = nil,
                    signIn: [String]? = nil, hosts: [String]? = nil, autofill: [String]? = nil) -> Grant {
        let g = Grant(names: signIn == nil && autofill == nil ? names : [], folder: folder,
                      expires: duration >= Self.untilRevoked ? .distantFuture : now.addingTimeInterval(duration),
                      created: now, createdBy: createdBy, repo: Repo.commonDir(for: folder), session: session,
                      commands: commands, usesLeft: uses, signIn: signIn, hosts: hosts, autofill: autofill)
        lock.withLock {
            reload()
            cache.append(g)
            persist()
        }
        return g
    }

    /// Removes the grant with this id, or every grant for "all". Returns how many were removed.
    @discardableResult
    public func revoke(_ id: String) -> Int {
        lock.withLock {
            reload()
            let before = cache.count
            cache.removeAll { id == "all" || $0.id == id }
            persist()
            return before - cache.count
        }
    }

    private func persist() {
        guard let data = try? Wire.encoder().encode(cache) else { saveFailed = true; return }
        saveFailed = !backing.save(data)
    }

    /// "30m", "2h", "1d", "90s". Nil for anything else.
    public static func parseDuration(_ s: String) -> TimeInterval? {
        if ["always", "forever", "until-revoked"].contains(s.lowercased()) { return untilRevoked }
        guard let unit = s.last, let n = Double(s.dropLast()), n > 0 else { return nil }
        switch unit {
        case "s": return n
        case "m": return n * 60
        case "h": return n * 3600
        case "d": return n * 86400
        default: return nil
        }
    }

    /// "1 hour", "45 minutes", "2 days", or "until revoked".
    public static func describe(_ t: TimeInterval) -> String {
        if t >= untilRevoked { return "until revoked" }
        let f = DateComponentsFormatter()
        f.allowedUnits = t >= 86400 ? [.day, .hour] : (t >= 3600 ? [.hour, .minute] : [.minute])
        f.unitsStyle = .full
        f.maximumUnitCount = 2
        return f.string(from: t) ?? "\(Int(t)) seconds"
    }

    /// How long, as a phrase that follows a verb: "for 2 hours", or "until revoked".
    public static func span(_ t: TimeInterval) -> String { t >= untilRevoked ? "until revoked" : "for \(describe(t))" }
}
