import Foundation

/// What an item is. The kind decides whether output is masked and how the item is best delivered.
public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case token      // API token or key: one line, masked
    case password   // password or connection string: one line, masked
    case key        // key material: SSH, GPG, .p8, .pem. Multi-line, masked
    case value      // not secret: IP address, host name, account id. Not masked
    case login      // a sign-in: the password is the value, masked; username and URL are kept with it, not secret
    case note       // secret text: recovery codes, setup notes. Multi-line, masked

    public var isSecret: Bool { self != .value }

    /// Key material and notes span lines; the rest are one line.
    public var isMultiline: Bool { self == .key || self == .note }

    public var label: String {
        switch self {
        case .token: return "Token"
        case .password: return "Password"
        case .key: return "Key file"
        case .value: return "Plain value"
        case .login: return "Login"
        case .note: return "Note"
        }
    }
}

/// An item's id. `NAME` is a shared item; `project/environment/NAME` belongs to one environment of a project.
/// The id is the only place project and environment are stored, so grouping can never disagree with the id.
public struct ItemID: Hashable, Sendable, Comparable {
    public var project: String
    public var environment: String
    public var name: String

    public init(project: String = "", environment: String = "", name: String) {
        self.project = project
        self.environment = environment
        self.name = name
    }

    /// Nil unless `id` is `NAME` or `project/environment/NAME` with every part valid.
    public init?(_ id: String) {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: self.init(name: parts[0])
        case 3: self.init(project: parts[0], environment: parts[1], name: parts[2])
        default: return nil
        }
        guard isValid else { return nil }
    }

    public var isShared: Bool { project.isEmpty }
    public var string: String { isShared ? name : "\(project)/\(environment)/\(name)" }

    var isValid: Bool {
        guard ItemID.isValidPart(name) else { return false }
        if isShared { return environment.isEmpty }
        return ItemID.isValidPart(project) && ItemID.isValidPart(environment)
    }

    /// Letters, digits, `_`, `-` and `.`, at most 64 bytes.
    public static func isValidPart(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 64 else { return false }
        return s.unicodeScalars.allSatisfy { c in
            (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "_" || c == "-" || c == "."
        }
    }

    /// Projects first by name, then environments in their usual order, then names; shared items last.
    public static func < (a: ItemID, b: ItemID) -> Bool {
        if a.isShared != b.isShared { return !a.isShared }
        if a.project != b.project { return a.project.localizedStandardCompare(b.project) == .orderedAscending }
        if a.environment != b.environment { return Environments.order(a.environment, b.environment) }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

/// The environments Latchkey knows by name. Others are allowed and sort after these.
public enum Environments {
    public static let known = ["development", "preview", "staging", "production", "test"]

    /// `production`, `prod`, or a service's production (`vercel.production`).
    public static func isProduction(_ environment: String) -> Bool {
        let e = environment.lowercased()
        return e == "production" || e == "prod" || e.hasSuffix(".production") || e.hasSuffix(".prod")
    }

    public static func order(_ a: String, _ b: String) -> Bool {
        let ia = known.firstIndex(of: a) ?? known.count, ib = known.firstIndex(of: b) ?? known.count
        return ia != ib ? ia < ib : a < b
    }
}

/// What the app knows about one item. Never carries the value.
public struct SecretInfo: Codable, Identifiable, Hashable, Sendable {
    /// The item id: `NAME` or `project/environment/NAME`.
    public var name: String
    public var kind: ItemKind
    public var agentSafe: Bool
    public var note: String
    public var updatedAt: Date
    /// Files that reference this item, recorded when it was imported from them or moved.
    public var usedIn: [String]?
    /// The service that issued it ("Stripe", "Neon"), set by hand or guessed on import.
    public var service: String?
    /// The only sites Latchkey for Safari may fill it on (host names). Nil: its service's own site and the deployment
    /// platforms (see `Services.mayFill`).
    public var fillSites: [String]?
    /// A login's user name and sign-in page. Not secret: they're listed without approval, like the note.
    public var username: String?
    public var url: String?
    /// The day its value expires, as `YYYY-MM-DD`, entered by hand (`ItemExpiry`).
    public var expires: String?
    public var id: String { name }

    public init(name: String, kind: ItemKind = .token, agentSafe: Bool, note: String, updatedAt: Date,
                usedIn: [String]? = nil, service: String? = nil, fillSites: [String]? = nil,
                username: String? = nil, url: String? = nil, expires: String? = nil) {
        self.name = name
        self.kind = kind
        self.agentSafe = agentSafe
        self.note = note
        self.updatedAt = updatedAt
        self.usedIn = usedIn
        self.service = service
        self.fillSites = fillSites
        self.username = username
        self.url = url
        self.expires = expires
    }

    public var ref: ItemID { ItemID(name) ?? ItemID(name: name) }
}

/// One item in an `import` request.
public struct ImportItem: Codable, Sendable, Hashable {
    public var name: String
    public var value: String
    public var kind: ItemKind?
    public var agentSafe: Bool?
    public var note: String?
    public var usedIn: [String]?
    public var service: String?

    public init(name: String, value: String, kind: ItemKind? = nil, agentSafe: Bool? = nil, note: String? = nil,
                usedIn: [String]? = nil, service: String? = nil) {
        self.name = name
        self.value = value
        self.kind = kind
        self.agentSafe = agentSafe
        self.note = note
        self.usedIn = usedIn
        self.service = service
    }
}

/// One line of JSON from the CLI to the broker.
public struct Request: Codable, Sendable {
    public var op: String            // status | list | check | get | set | rm | import | grants | grant | revoke | move | update
                                     // | history | deleted | version | restore | forget
                                     // | links | link | unlink | remote-status | push | push-remove | pull
                                     // | environments | environment-add | environment-set | environment-remove | export
                                     // | projects | project-link | project-unlink | log | duplicates | combine | scan
    public var names: [String]?
    public var value: String?
    public var kind: ItemKind?
    public var agentSafe: Bool?
    public var note: String?
    public var items: [ImportItem]?  // import; scan: values found in files, each named by its position in the list
    public var replace: Bool?        // import: overwrite items that already exist
    public var source: String?       // import: the file the items came from, for the approval and the log
    public var folder: String?       // grant: the folder it covers (defaults to the caller's working folder)
    public var duration: Double?     // grant: seconds
    public var project: String?      // move: target project ("" for shared)
    public var environment: String?  // move: target environment
    public var service: String?      // set: the issuing service ("" clears it)
    public var version: String?      // restore, version: a version id
    public var target: RemoteTarget? // link: where the environment's values go
    public var link: String?         // push: only this link; push-remove, pull: the link to remove from or read
    public var only: [String]?       // push: only these item ids; push-remove, pull: these variable names
    public var origin: String?       // "mcp" when an agent asks through `latchkey mcp`: shown in approvals, and
                                     // grants it asks for are limited (see Broker.grant)
    public var session: Bool?        // grant: only while the caller's agent runs
    public var commands: [[String]]? // grant: only for these commands (each a list of words)
    public var uses: Int?            // grant: only this many requests
    public var intended: [String]?   // check: the command the caller means to run, to test command-limited grants.
                                     // Nothing is released by a check, so this claim decides nothing.
    public var remote: RemoteClaim?  // a request forwarded over SSH: what the tool on the other computer says it is
                                     // doing. Shown as unverified; it decides nothing.
    public var page: String?         // from the Safari extension: the site the value was found on, as Safari reported
                                     // it to the extension. Shown in the approval; for fill, the site it may go to.
    public var logLimit: Int?  // log: bounded number of entries from the serving broker's own log
    public var fillSites: [String]?  // update: the only sites an item may be filled on; [] goes back to the default
    public var username: String?     // set, update: a login's user name ("" clears it)
    public var url: String?          // set, update: a login's sign-in page ("" clears it)
    public var expires: String?      // set, update: the day the value expires, YYYY-MM-DD ("" clears it)
    public var environments: [EnvironmentRecord]? // import, environment-set: variables to set; environment-add:
                                     // variables to add where missing
    public var unset: [String]?      // environment-set: variables to remove
    public var confirm: [String]?    // environment-set: inferred variables to confirm
    public var destination: String?  // export: the file the values will be written to, as the caller says
    public var clipboard: Bool?      // export: the values go to the clipboard, not a file (`destination` is then unused)
    public var clearAfter: Int?      // export to the clipboard: seconds until it clears, one of AppPreferences.clipboardChoices
    public var origins: [String]?    // project-link, project-unlink: normalized remote URLs
    public var into: String?         // combine: the shared item the duplicates become
    public var autofill: Bool?       // fill from a browser extension on page load: the login a fill grant covers for
                                     // `page`'s host, if exactly one; no names
    public var dryRun: Bool?         // pull: say what would be saved, without asking or saving
    public var signIn: SignInMessage? // sign-in, sign-in-status, accounts, sign-in-next, sign-in-claim, sign-in-report;
                                     // fill: the pending sign-in it's for and the field it fills;
                                     // login-decline: reason "never" for Never for this site

    public init(op: String, names: [String]? = nil, value: String? = nil, kind: ItemKind? = nil,
                agentSafe: Bool? = nil, note: String? = nil,
                items: [ImportItem]? = nil, replace: Bool? = nil, source: String? = nil,
                folder: String? = nil, duration: Double? = nil, project: String? = nil, environment: String? = nil,
                service: String? = nil, version: String? = nil, target: RemoteTarget? = nil, link: String? = nil,
                only: [String]? = nil, origin: String? = nil, session: Bool? = nil, commands: [[String]]? = nil,
                uses: Int? = nil, intended: [String]? = nil, remote: RemoteClaim? = nil, page: String? = nil,
                fillSites: [String]? = nil, environments: [EnvironmentRecord]? = nil, unset: [String]? = nil,
                confirm: [String]? = nil, destination: String? = nil, clipboard: Bool? = nil, clearAfter: Int? = nil, origins: [String]? = nil, logLimit: Int? = nil, into: String? = nil,
                username: String? = nil, url: String? = nil, signIn: SignInMessage? = nil, expires: String? = nil, dryRun: Bool? = nil) {
        self.into = into
        self.dryRun = dryRun
        self.signIn = signIn
        self.expires = expires
        self.username = username
        self.url = url
        self.logLimit = logLimit
        self.op = op
        self.names = names
        self.value = value
        self.kind = kind
        self.agentSafe = agentSafe
        self.note = note
        self.items = items
        self.replace = replace
        self.source = source
        self.folder = folder
        self.duration = duration
        self.project = project
        self.environment = environment
        self.service = service
        self.version = version
        self.target = target
        self.link = link
        self.only = only
        self.origin = origin
        self.session = session
        self.commands = commands
        self.uses = uses
        self.intended = intended
        self.remote = remote
        self.page = page
        self.fillSites = fillSites
        self.environments = environments
        self.unset = unset
        self.confirm = confirm
        self.destination = destination
        self.clipboard = clipboard
        self.clearAfter = clearAfter
        self.origins = origins
    }
}

/// What a `latchkey` on another computer says about itself when it reaches the app through an SSH forward. The app
/// can't check any of it, so it's only shown, marked as unverified.
public struct RemoteClaim: Codable, Sendable, Hashable {
    public var host: String
    public var cwd: String
    public var command: String

    public init(host: String, cwd: String, command: String) {
        self.host = host
        self.cwd = cwd
        self.command = command
    }
}

/// One line of JSON back.
public struct Response: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var secrets: [SecretInfo]?
    public var values: [String: String]?
    /// Names among `values` whose output should be masked.
    public var masked: [String]?
    public var denied: [String]?
    public var missing: [String]?
    public var info: [String: String]?
    /// import: what was created, overwritten, and left alone because it already existed.
    public var added: [String]?
    public var replaced: [String]?
    public var skipped: [String]?
    /// pull: variables at the service that aren't saved, and why. Never values.
    public var ignored: [String: String]?
    public var grants: [Grant]?
    /// move: old id to new id.
    public var moved: [String: String]?
    /// history, deleted: version records, newest first. Never values.
    public var versions: [Version]?
    public var links: [RemoteLink]?
    public var remoteStatus: [RemoteStatus]?
    public var pushResults: [PushResult]?
    /// check: what `get` would do with each name, without asking or releasing anything. `missing` and `grants`
    /// (the grants that cover `granted`) are filled in too.
    public var agentSafe: [String]?
    public var granted: [String]?
    /// Legacy field for older clients; new brokers never cache approvals or return it.
    public var remembered: [String]?
    public var needsApproval: [String]?
    public var environments: [EnvironmentRecord]?
    public var projects: [ProjectRecord]?
    public var logEntries: [Broker.LogEntry]?
    /// sign-in and the other sign-in ops: what's happening, never a value (SignIn).
    public var signIn: SignInState?
    /// duplicates: groups of item IDs holding the same value. Never the values.
    public var groups: [[String]]?
    /// duplicates: the IDs in `groups` whose values look like identifiers (IDs, hosts, public addresses), not secrets.
    public var identifiers: [String]?
    /// scan: for each position in the request's `items` that equals stored items, those items' IDs. Never the values.
    public var matches: [String: [String]]?

    public init(ok: Bool, error: String? = nil, secrets: [SecretInfo]? = nil, values: [String: String]? = nil,
                masked: [String]? = nil, denied: [String]? = nil, missing: [String]? = nil,
                info: [String: String]? = nil, added: [String]? = nil, replaced: [String]? = nil,
                skipped: [String]? = nil, grants: [Grant]? = nil, moved: [String: String]? = nil,
                versions: [Version]? = nil, links: [RemoteLink]? = nil, remoteStatus: [RemoteStatus]? = nil,
                pushResults: [PushResult]? = nil, agentSafe: [String]? = nil, granted: [String]? = nil,
                remembered: [String]? = nil, needsApproval: [String]? = nil,
                environments: [EnvironmentRecord]? = nil, projects: [ProjectRecord]? = nil, logEntries: [Broker.LogEntry]? = nil, groups: [[String]]? = nil, identifiers: [String]? = nil,
                matches: [String: [String]]? = nil) {
        self.matches = matches
        self.groups = groups
        self.identifiers = identifiers
        self.logEntries = logEntries
        self.ok = ok
        self.error = error
        self.secrets = secrets
        self.values = values
        self.masked = masked
        self.denied = denied
        self.missing = missing
        self.info = info
        self.added = added
        self.replaced = replaced
        self.skipped = skipped
        self.grants = grants
        self.moved = moved
        self.versions = versions
        self.links = links
        self.remoteStatus = remoteStatus
        self.pushResults = pushResults
        self.agentSafe = agentSafe
        self.granted = granted
        self.remembered = remembered
        self.needsApproval = needsApproval
        self.environments = environments
        self.projects = projects
    }
}

public enum Wire {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// An item id (`NAME` or `project/environment/NAME`): what goes after `latchkey://` and in the keychain
    /// account field.
    public static func isValidName(_ name: String) -> Bool { ItemID(name) != nil }
}

/// Latchkey's environment variables, read by their new `PISTACHIO_` name first and their `LATCHKEY_` name otherwise.
/// Both keep working; when both are set, the `PISTACHIO_` one wins, even if it's empty.
public enum Setting {
    public static func value(_ name: String, in environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        environment["PISTACHIO_" + name] ?? environment["LATCHKEY_" + name]
    }
}

public enum Paths {
    static var applicationSupport: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    public static var supportDir: URL { applicationSupport.appendingPathComponent("Pistachio", isDirectory: true) }
    /// The folder's name before the rename; `adoptLegacySupportDir` leaves a link to the new one here.
    public static var legacySupportDir: URL { applicationSupport.appendingPathComponent("Latchkey", isDirectory: true) }
    /// Where the app listens.
    public static var socket: String { supportDir.appendingPathComponent("broker.sock").path }
    /// Where the command-line tool looks for the app: the app's socket, or the one an app from before the rename
    /// listens on while it's still running.
    public static var directSocket: String {
        let legacy = legacySupportDir.appendingPathComponent("broker.sock").path
        return !FileManager.default.fileExists(atPath: socket) && FileManager.default.fileExists(atPath: legacy) ? legacy : socket
    }
    /// Where the command-line tool connects: PISTACHIO_SOCKET or LATCHKEY_SOCKET (a socket forwarded over SSH from the Mac running the
    /// app), or the app's own socket.
    public static var clientSocket: String { forwardedSocket ?? socket }
    public static var forwardedSocket: String? {
        Setting.value("SOCKET").flatMap { $0.isEmpty ? nil : $0 }
    }
    public static var accessLog: URL { supportDir.appendingPathComponent("access.jsonl") }

    /// The socket for Latchkey's Safari extension, in the App Group container the app and the sandboxed extension
    /// share. Nil when this process isn't entitled to the group (an unsigned build).
    public static func extensionSocket(group: String) -> String? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("extension.sock").path
    }

    /// Separate endpoint for the owner-approved signed Chrome/Firefox native helper.
    public static func browserSocket(group: String) -> String? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("browser.sock").path
    }

    /// Moves Latchkey's folder (the access log, the socket) to Pistachio's name and leaves a link under the old name,
    /// so a command-line tool from an earlier version, and SSH forwarding set up with the old path, still reach the
    /// app. Does nothing when there's no old folder or it's already a link. An empty new folder (made by a tool that
    /// ran first) is replaced; a new folder with files in it is kept and the old one left alone. Call before serving.
    public static func adoptLegacySupportDir(in base: URL? = nil) throws {
        let fm = FileManager.default
        let base = base ?? applicationSupport
        let old = base.appendingPathComponent("Latchkey", isDirectory: true)
        let new = base.appendingPathComponent("Pistachio", isDirectory: true)
        guard (try? fm.destinationOfSymbolicLink(atPath: old.path)) == nil else { return }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: old.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        if fm.fileExists(atPath: new.path) {
            guard (try? fm.contentsOfDirectory(atPath: new.path))?.isEmpty == true else { return }
            try fm.removeItem(at: new)
        }
        try fm.moveItem(at: old, to: new)
        try fm.createSymbolicLink(atPath: old.path, withDestinationPath: "Pistachio")
    }

    public static func ensureSupportDir() throws {
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}
