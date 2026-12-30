import Darwin
import CryptoKit
import Foundation

/// Answers CLI requests: decides what may be read, asks for approval, writes the access log.
/// The app hosts one; `pistachio-broker` hosts one without a window during development.
public final class Broker: @unchecked Sendable {
    /// How requests from the Latchkey window identify themselves.
    public static let appCaller = "the Pistachio app"

    /// The primary endpoint this broker advertises, independent of any extension listener.
    public let socketPath: String
    public let store: SecretStore
    public let grants: GrantStore
    /// Earlier values: kept when a value is replaced or an item deleted, pruned to `Versions.keep` per item and
    /// `Versions.deletedFor` after a delete.
    public let versions: VersionStore
    /// Environments linked to Vercel, GitHub Actions, Railway, Fly, Cloudflare, Netlify, Render or GitLab.
    public let remotes: RemoteStore
    /// Environment and project records: which variables each environment has, and which remotes each project's
    /// checkouts use.
    public let records: EnvironmentStore
    /// Agent sign-ins waiting on a browser (SignIn). In memory only.
    public let signIns = SignInRegistry()
    /// Where the browser extension may offer to save a sign-in. The app sets one that keeps your choices.
    public var loginSites = LoginSiteStore()
    let runner: RemoteRunner
    /// Talks to the services' HTTPS APIs for links that name a token item.
    let native: NativeRemote
    /// Every link goes through the API, never a command-line tool: the sandboxed App Store build can't run them, so a
    /// link without a token item can't push there.
    public let nativeOnly: Bool
    /// Pushes run only in the app, where the approval panel can confirm production. The window-less broker refuses them.
    public let allowsPush: Bool
    public let approver: Approver
    public let logURL: URL?
    /// Signs each log entry into a chain, when the log is kept.
    public let logKeys: LogKeyStore?
    /// Called after every logged decision (reads, changes, denials), off the main thread.
    public var onChange: (@Sendable () -> Void)?
    /// One request runs at a time. Approval happens outside it (`handle`).
    private let serial = NSLock()
    /// An approver that can't show more than one question at a time (the system sheet) is asked one at a time.
    private let asking = NSLock()
    /// The first pass of a request that needs approval (`handle`), while `serial` is held.
    private var firstPass: FirstPass?
    /// The answer the second pass may use, while `serial` is held.
    private var answer: Answer?
    /// Whether this Mac has Latchkey Pro. The app passes its StoreKit resolver in the App Store build; everywhere else
    /// nothing grants it, so a Pro op is refused.
    private let hasPro: @Sendable () -> Bool
    /// Pro ops and the feature each is named by in the refusal. `ProGate.features` outside tests.
    private let proFeatures: [String: String]

    /// Without a log (tests), grants are kept in memory too unless a store is passed.
    public init(store: SecretStore, approver: Approver,
                logURL: URL? = Paths.accessLog, grants: GrantStore? = nil, versions: VersionStore? = nil,
                remotes: RemoteStore? = nil, runner: RemoteRunner = ProcessRunner(), native: NativeRemote = NativeRemote(seal: nil),
                nativeOnly: Bool = false, allowsPush: Bool = true,
                logKeys: LogKeyStore? = nil, records: EnvironmentStore? = nil, socketPath: String = Paths.socket,
                hasPro: @escaping @Sendable () -> Bool = { false }, proFeatures: [String: String] = ProGate.features) {
        self.socketPath = socketPath
        self.hasPro = hasPro
        self.proFeatures = proFeatures
        self.store = store
        if let records {
            self.records = records
        } else if logURL != nil, let keychain = store as? KeychainStore {
            self.records = KeychainEnvironmentStore(mode: keychain.mode)
        } else {
            self.records = MemoryEnvironmentStore()
        }
        self.runner = runner
        self.native = native
        self.nativeOnly = nativeOnly
        self.allowsPush = allowsPush
        if let remotes {
            self.remotes = remotes
        } else if logURL != nil, let keychain = store as? KeychainStore {
            self.remotes = KeychainRemoteStore(mode: keychain.mode)
        } else {
            self.remotes = MemoryRemoteStore()
        }
        if let versions {
            self.versions = versions
        } else if logURL != nil, let keychain = store as? KeychainStore {
            self.versions = KeychainVersionStore(mode: keychain.mode)
        } else {
            self.versions = MemoryVersionStore()
        }
        if let grants {
            self.grants = grants
        } else if logURL != nil, let keychain = store as? KeychainStore {
            self.grants = GrantStore(backing: KeychainGrantBacking(mode: keychain.mode), changeLock: FileGrantLock.inAppGroup())
        } else {
            self.grants = GrantStore()
        }
        self.approver = approver
        self.logURL = logURL
        if let logKeys {
            self.logKeys = logKeys
        } else if logURL != nil, let keychain = store as? KeychainStore {
            self.logKeys = KeychainLogKeyStore(mode: keychain.mode)
        } else {
            self.logKeys = nil
        }
    }

    // MARK: requests

    /// Every request runs under `serial`. One that needs approval runs twice. The first pass stops where it would ask
    /// and records the question. The lock is released while the person answers, so other requests aren't held up and
    /// questions from the same caller can be shown together (`Approver.groupsRequests`). Then the request runs again
    /// from the start and uses the answer only if it asks the same question (`covers`) about items whose values haven't
    /// changed since it was shown. Otherwise it asks again, three times at most.
    public func handle(_ req: Request, peer: PeerInfo) -> Response {
        defer { logEndedSignIns() }
        if let waited = signInWaiting(req, peer: peer) { return waited }
        for _ in 0..<3 {
            serial.lock()
            firstPass = FirstPass()
            let first = run(req, peer: peer)
            let pass = firstPass ?? FirstPass()
            firstPass = nil
            guard let question = pass.asked else {
                pass.held.forEach { $0() }
                serial.unlock()
                return first
            }
            let seen = digests(question.names)
            serial.unlock()

            let decision: ApprovalDecision
            if approver.groupsRequests {
                decision = approver.approve(question)
            } else {
                asking.lock()
                decision = approver.approve(question)
                asking.unlock()
            }

            serial.lock()
            answer = Answer(request: question, seen: seen, decision: decision)
            let second = run(req, peer: peer)
            let stale = answer?.stale == true
            answer = nil
            serial.unlock()
            if !stale { return second }
        }
        return Response(ok: false, error: "what this asked about kept changing while it waited for approval; nothing was done")
    }

    /// One pass of a request, with the grant list read once for the whole pass (GrantStore.batch).
    private func run(_ req: Request, peer: PeerInfo) -> Response {
        grants.batch { runPass(req, peer: peer) }
    }

    private func runPass(_ req: Request, peer: PeerInfo) -> Response {
        if let feature = proFeatures[req.op], !hasPro() { return Response(ok: false, error: ProGate.refusal(feature: feature)) }
        do {
            switch req.op {
            case "status": return status(peer)
            case "list": return Response(ok: true, secrets: try store.list())
            case "check": return try check(req, peer: peer)
            case "verify-log": return verifyLog()
            case "log":
                let limit = req.logLimit ?? 20
                guard (0...1000).contains(limit) else { return Response(ok: false, error: "log limit must be between 0 and 1000") }
                return Response(ok: true, logEntries: logURL.map { Self.readLog(limit: limit, from: $0) } ?? [])
            case "get": return try get(req, peer: peer)
            case "set": return try set(req, peer: peer)
            case "fill":
                if let id = req.signIn?.id, peer.isWebExtension { return try fillForSignIn(req, peer: peer, id: id) }
                return try fill(req, peer: peer)
            case "sign-in": return try signIn(req, peer: peer)
            case "accounts": return try accounts(req, peer: peer)
            case "login-offer": return try loginOffer(req, peer: peer)
            case "login-decline": return loginDecline(req, peer: peer)
            case "sign-in-report": return signInReport(req, peer: peer)
            case "rm": return try remove(req, peer: peer)
            case "import": return try importItems(req, peer: peer)
            case "grants": return Response(ok: true, grants: grants.all())
            case "grant": return try grant(req, peer: peer)
            case "revoke": return revoke(req, peer: peer)
            case "move": return try move(req, peer: peer)
            case "update": return try update(req, peer: peer)
            case "history": return try history(req)
            case "deleted": return Response(ok: true, versions: try versions.deleted(existing: Set(store.list().map(\.name))))
            case "version": return try versionValue(req, peer: peer)
            case "restore": return try restore(req, peer: peer)
            case "forget": return try forget(req, peer: peer)
            case "links":
                let scope = req.names?.first
                return Response(ok: true, links: try remotes.all().filter { scope == nil || $0.scope == scope })
            case "link": return try link(req, peer: peer)
            case "unlink": return try unlink(req, peer: peer)
            case "remote-status": return try remoteStatus(req)
            case "push": return try push(req, peer: peer)
            case "push-remove": return try removeRemote(req, peer: peer)
            case "pull": return try pull(req, peer: peer)
            case "environments":
                let scopes = Set(req.names ?? [])
                return Response(ok: true, environments: try records.environments().filter { scopes.isEmpty || scopes.contains($0.scope) })
            case "environment-add": return try addToEnvironments(req, peer: peer)
            case "environment-set": return try setEnvironment(req, peer: peer)
            case "environment-remove": return try removeEnvironment(req, peer: peer)
            case "export": return try export(req, peer: peer)
            case "projects": return Response(ok: true, projects: try records.projects())
            case "project-link": return try linkProject(req, peer: peer)
            case "project-unlink": return try unlinkProject(req, peer: peer)
            case "duplicates": return try duplicates(req, peer: peer)
            case "combine": return try combine(req, peer: peer)
            case "scan": return try scan(req, peer: peer)
            default: return Response(ok: false, error: "unknown op \(req.op)")
            }
        } catch {
            return Response(ok: false, error: "\(error)")
        }
    }

    func status(_ peer: PeerInfo) -> Response {
        let count = (try? store.list().count).map(String.init) ?? "unknown"
        return Response(ok: true, info: [
            "caller": peer.isSSHForward ? "another computer, through your ssh connection (\(peer.redactedCommandLine))"
                : peer.isPistachioTool ? "Pistachio's command-line tool (signature checked)"
                : "\(peer.path.isEmpty ? "unknown program" : peer.path) (not Pistachio's signed command-line tool)",
            "storage": store.location,
            "approval": approver.method,
            "items": count,
            "grants": String(grants.all().count),
            "socket": socketPath,
        ])
    }

    /// What `get` would do with these names from this caller and folder, without asking or releasing anything:
    /// which are agent-safe, covered by a grant, need approval, or don't exist.
    func check(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        let infos = Dictionary(uniqueKeysWithValues: try store.list().map { ($0.name, $0) })
        let missing = names.filter { infos[$0] == nil }
        let present = names.filter { infos[$0] != nil }
        let cwd = peer.cwd
        let safe = present.filter { infos[$0]!.agentSafe }
        var granted: [String] = []
        var covering: [Grant] = []
        for name in present where !infos[name]!.agentSafe && !peer.isSSHForward {
            guard let g = grants.covering(name, cwd: cwd, ancestors: peer.ancestors, command: req.intended ?? peer.runCommand) else { continue }
            granted.append(name)
            if !covering.contains(g) { covering.append(g) }
        }
        let rest = present.filter { !infos[$0]!.agentSafe && !granted.contains($0) }
        func some(_ a: [String]) -> [String]? { a.isEmpty ? nil : a }
        return Response(ok: true, missing: some(missing), grants: covering.isEmpty ? nil : covering,
                        agentSafe: some(safe), granted: some(granted), needsApproval: some(rest))
    }

    func get(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        let infos = Dictionary(uniqueKeysWithValues: try store.list().map { ($0.name, $0) })
        let missing = names.filter { infos[$0] == nil }
        let present = names.filter { infos[$0] != nil }
        let cwd = peer.cwd
        let needApproval = present.filter { !(infos[$0]!.agentSafe) }
        var byGrant: [Grant: [String]] = [:]
        // Over SSH this Mac sees only the ssh client, so no grant can stand for the caller.
        for name in needApproval where !peer.isSSHForward {
            if let g = grants.covering(name, cwd: cwd, ancestors: peer.ancestors, command: peer.runCommand) { byGrant[g, default: []].append(name) }
        }
        let granted = byGrant.values.flatMap { $0 }
        for (g, names) in byGrant.sorted(by: { $0.key.id < $1.key.id }) {
            log("get", names.sorted(), "allowed (grant \(g.id))", peer, req)
        }
        let toAsk = needApproval.filter { !granted.contains($0) }

        var denied: [String] = []
        if !toAsk.isEmpty {
            switch try ask(.read, toAsk, peer, req, "release \(Self.count(toAsk)), asked by \(Self.describe(peer, req))", offersGrant: true) {
            case .deny:
                denied = toAsk
                log("get", toAsk, "denied", peer, req)
            case .once:
                log("get", toAsk, "approved", peer, req)
            case .grant(let choice):
                if cwd.isEmpty || Grant.normalize(cwd) == "/" || peer.isSSHForward {
                    log("get", toAsk, "approved", peer, req)
                } else {
                    let session = choice.untilAgentQuits ? peer.sessionProcess.map { GrantSession(process: $0.stamp, name: $0.name) } : nil
                    let commands = choice.thisCommandOnly ? peer.runCommand.map { [$0] } : nil
                    let g = grants.add(names: toAsk, folder: cwd, duration: choice.duration, createdBy: Self.who(peer),
                                       session: session, commands: commands)
                    let limits = g.limits.isEmpty ? "" : ", \(g.limits)"
                    log("get", toAsk, "approved (grant \(g.id) \(GrantStore.span(choice.duration))\(limits))", peer, req)
                }
            }
        }
        let released = present.filter { !denied.contains($0) }
        let autoReleased = released.filter { infos[$0]!.agentSafe }
        if !autoReleased.isEmpty { log("get", autoReleased, "allowed (agent-safe)", peer, req) }

        // A limited grant's use is stored before anything is read, so a use that wouldn't last releases nothing (#199).
        if denied.isEmpty, !byGrant.isEmpty, !grants.used(byGrant.keys.map(\.id)) {
            log("get", granted.sorted(), "refused (couldn't save the grant's use)", peer, req)
            return Response(ok: false, error: Self.unsavedUse)
        }
        let values = denied.isEmpty ? try store.values(released) : [:]
        return Response(ok: true, values: values,
                        masked: released.filter { infos[$0]!.kind.isSecret },
                        denied: denied.isEmpty ? nil : denied,
                        missing: missing.isEmpty ? nil : missing)
    }

    func set(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let name = req.names?.first, req.names?.count == 1 else { return Response(ok: false, error: "set takes one name") }
        guard Wire.isValidName(name) else { throw StoreError.badName(name) }
        if let e = Services.loginURLProblem(req.url) ?? ItemExpiry.problem(req.expires) { return Response(ok: false, error: e) }
        let current = try store.info(name)
        let isNew = current == nil
        // A sign-in saved from its page: its address must be that page's, and it also covers the site the agent asked for
        // when that's a domain above the page (google.com for accounts.google.com).
        var sites: [String]?
        if peer.isWebExtension, req.kind == .login {
            guard let host = req.page.flatMap(Services.fillHost), req.url == nil || SignIn.site(of: req.url) == host else {
                return Response(ok: false, error: "a sign-in can be saved only from its own https page")
            }
            if isNew, let site = signIns.wantedSite(for: host), site != host { sites = [site] }
        }
        var what = isNew ? "add \(name)" : req.value == nil ? "change the settings of \(name)" : "change \(name)"
        if let sites { what += " for \(sites.joined(separator: ", "))" }
        what += Self.settingChanges(agentSafe: req.agentSafe, kind: req.kind, from: current)
        if let day = req.expires.flatMap(ItemExpiry.normalize), day != (current?.expires ?? "") {
            what += day.isEmpty ? " and clear its expiry date" : " and set it to expire on \(day)"
        }
        guard try ask(isNew ? .add : .change, [name], peer, req, "\(what), asked by \(Self.describe(peer, req))").allowed else {
            log("set", [name], "denied", peer, req)
            return Response(ok: false, error: "change to \(name) was not approved")
        }
        let expires = try expiry(of: name, with: req.value, given: req.expires)
        if !isNew, let value = req.value { try keepCurrent(name, reason: .changed, by: Self.who(peer), unlessEqualTo: value) }
        try store.save(name: name, value: req.value, kind: req.kind, agentSafe: req.agentSafe, note: req.note, usedIn: nil,
                       service: req.service, fillSites: sites, username: req.username, url: req.url, expires: expires)
        if req.value != nil { signIns.noteChanged(item: name) }
        if isNew { try addToOwnEnvironment([name]) }
        pruneVersions()
        log("set", [name], "approved", peer, req)
        if let info = try store.info(name), info.kind == .login, info.username?.isEmpty == false {
            signIns.noteSaved(item: name, covers: { Services.mayFill(origin: "https://" + $0, item: info) },
                                         browser: peer.isWebExtension ? peer.webExtensionName : nil)
        }
        return Response(ok: true)
    }

    /// Pistachio's browser extension filling one item into a field on the page you're on. Only that item, only on a
    /// site it may go to (the item's own fill sites, else `Services.mayFill`'s default; decided here, not by the
    /// extension), and with your approval every time: no folder grant, recent approval or agent-safe setting stands
    /// in, because the value leaves Pistachio for a web page. The one exception is a fill grant for a login on that
    /// exact host (`autofill`), which you make from this approval with Always fill here.
    func fill(_ req: Request, peer: PeerInfo) throws -> Response {
        guard peer.isWebExtension else { return Response(ok: false, error: "fill is only for Pistachio browser extensions") }
        if req.autofill == true { return try autofill(req, peer: peer) }
        guard let name = req.names?.first, req.names?.count == 1 else { return Response(ok: false, error: "fill takes one name") }
        guard let info = try store.info(name) else { return Response(ok: true, missing: [name]) }
        guard let page = req.page, let host = Services.fillHost(page), Services.mayFill(origin: page, item: info) else {
            log("fill", [name], "refused (not a site it may be filled on: \(req.page ?? "no page"))", peer, req)
            let allowed = info.fillSites.map { "only on \($0.joined(separator: ", "))" } ?? "only on its service's own site and where deployments keep their environment variables"
            return Response(ok: false, error: "\(name) can't be filled on this site. It may be filled \(allowed); change that in Pistachio.")
        }
        var question = approvalRequest(.read, [name], peer, req, "fill \(name) into a field on \(host)")
        if info.kind == .login {
            question.offersGrant = true
            question.autofillHost = host
            question.caller = ""   // never grouped: Always fill here is for this one login and site
        }
        var how = "approved (into a field on \(host))"
        switch try decide(question) {
        case .deny:
            log("fill", [name], "denied", peer, req)
            return Response(ok: false, error: "filling \(name) was not approved")
        case .once:
            break
        case .grant(let choice):
            if info.kind == .login {
                let g = grants.add(names: [], folder: "/", duration: choice.duration, createdBy: Self.who(peer),
                                   hosts: [host], autofill: [name])
                how = "approved (into a field on \(host); grant \(g.id) \(GrantStore.span(choice.duration)), \(g.limits))"
            }
        }
        let values = try store.values([name])
        log("fill", [name], how, peer, req)
        return Response(ok: true, values: values)
    }

    /// A sign-in form on a page that just loaded: the login a fill grant covers for this exact host, if there is just
    /// one that may still be filled there. Its user name and password go to the extension; nothing is asked. With no
    /// grant (the usual case on most pages) nothing is logged.
    private func autofill(_ req: Request, peer: PeerInfo) throws -> Response {
        guard req.names == nil, let page = req.page, let host = Services.fillHost(page) else {
            return Response(ok: false, error: "autofill takes the page and no names")
        }
        let granted = grants.autofillItems(host: host)
        let items = try granted.compactMap { entry -> (SecretInfo, Grant)? in
            guard let info = try store.info(entry.item), info.kind == .login, Services.mayFill(origin: page, item: info) else { return nil }
            return (info, entry.grant)
        }
        guard !items.isEmpty else { return Response(ok: false, error: "no fill grant for \(host)") }
        guard items.count == 1, let (info, grant) = items.first else {
            return Response(ok: false, error: "several logins may fill \(host); choose one from the field")
        }
        guard let username = info.username, !username.isEmpty, let password = try store.values([info.name])[info.name] else {
            return Response(ok: false, error: "\(info.name) has no user name or password")
        }
        guard grants.used([grant.id]) else {
            log("fill", [info.name], "refused (couldn't save the grant's use)", peer, req)
            return Response(ok: false, error: Self.unsavedUse)
        }
        log("fill", [info.name], "allowed (sign-in form on \(host), grant \(grant.id))", peer, req)
        var r = Response(ok: true, values: [info.name: password])
        r.info = ["username": username]
        return r
    }

    // MARK: saving a sign-in from its page (#204)

    /// login-offer: whether the extension may offer to save the sign-in on this page, and as what. Only where an agent
    /// lately found no login (or the site refused the saved one), or on a site you listed; never where you said never.
    /// The page's fields aren't in the question, and no value is in the answer.
    func loginOffer(_ req: Request, peer: PeerInfo) throws -> Response {
        guard peer.isWebExtension, let page = req.page, let host = Services.fillHost(page) else {
            return Response(ok: false, error: "login-offer is for Pistachio browser extensions, on an https page")
        }
        var r = Response(ok: true)
        let sites = loginSites.sites
        guard LoginSites.covering(host, in: sites.never) == nil else { return r }
        if let name = signIns.rejectedItem(for: host), let info = try store.info(name), info.kind == .login,
           Services.mayFill(origin: page, item: info) {
            r.info = ["offer": "update", "id": name, "username": info.username ?? ""]
            return r
        }
        guard signIns.wantedSite(for: host) != nil || LoginSites.covering(host, in: sites.offered) != nil else { return r }
        let items = try store.list()
        guard !items.contains(where: { $0.kind == .login && Services.mayFill(origin: page, item: $0) }) else { return r }
        r.info = ["offer": "save", "id": LoginSites.itemName(for: host, taken: Set(items.map(\.name)))]
        return r
    }

    /// login-decline: Not now (until an agent asks for the site again) or Never for this site.
    func loginDecline(_ req: Request, peer: PeerInfo) -> Response {
        guard peer.isWebExtension, let host = req.page.flatMap(Services.fillHost) else {
            return Response(ok: false, error: "login-decline is for Pistachio browser extensions, on an https page")
        }
        signIns.forgetOffers(for: host)
        signIns.noteDeclined(for: host)
        if req.signIn?.reason == "never" { loginSites.change { $0.decline(host) } }
        return Response(ok: true)
    }

    // MARK: agent sign-in (SignIn, #202)

    /// sign-in: an agent asks to sign in to a site. Finds the login item, asks (or finds a sign-in grant), then hands
    /// the sign-in to the browser extensions. The answer is a status, never a value.
    func signIn(_ req: Request, peer: PeerInfo) throws -> Response {
        guard !peer.isWebExtension else { return Response(ok: false, error: "sign-in is for agents and commands, not extensions") }
        let m = req.signIn ?? SignInMessage()
        guard let host = SignIn.host(site: m.site, url: m.url) else {
            return Response(ok: false, error: "give the site to sign in to, such as github.com, or its sign-in page's address")
        }
        func answer(_ status: SignIn.Status, account: String? = nil, next: String) -> Response {
            var r = Response(ok: true)
            r.signIn = SignInState(status: status, host: host, account: account, next: next)
            return r
        }
        let origin = "https://" + host
        guard Services.fillHost(origin) != nil else {
            return answer(.blocked, next: "Pistachio signs in only to https sites with a host name. Don't retry.")
        }
        let logins = try store.list().filter { $0.kind == .login && Services.mayFill(origin: origin, item: $0) }
        let item: SecretInfo
        if let wanted = m.account {
            guard let info = try store.info(wanted) else {
                return answer(.noAccount, account: wanted, next: "There's no item named \(wanted). Call pistachio_accounts with site \(host) to see the ones you can use.")
            }
            guard info.kind == .login, Services.mayFill(origin: origin, item: info) else {
                return answer(.blocked, account: wanted, next: "\(wanted) can't be used to sign in to \(host). Don't retry; call pistachio_accounts with site \(host) to see the ones you can use.")
            }
            item = info
        } else if logins.isEmpty {
            // A login is saved only for a host with a dot, so a page for "site" or a placeholder would wait for nothing.
            guard LoginSites.host(host) != nil else {
                return answer(.blocked, next: "\(host) isn't a site's address. Give one such as github.com, or its sign-in page's address.")
            }
            signIns.noteNoAccount(host: host)
            let caller = Self.who(peer) + " in " + peer.cwd
            if LoginSites.covering(host, in: loginSites.sites.never) == nil, signIns.limited(caller: caller, host: host) == nil {
                // Nothing is approved or filled here: the person signs in on the page and saves it, which asks as any save does.
                signIns.noteStart(caller: caller)
                let p = signIns.startSaving(host: host, url: SignIn.pageToSaveFrom(host: host, url: m.url), browser: m.browser,
                                            open: m.open == true && !peer.isSSHForward, asker: Self.describe(peer, req), caller: caller,
                                            asked: SignInRegistry.Asked(peer: peer, request: req))
                log("sign-in", [], "no login saved (\(host), sign-in \(p.id.prefix(8)))", peer, req)
                var r = Response(ok: true)
                r.signIn = signIns.get(p.id)?.state ?? p.state
                return r
            }
            return answer(.noAccount, next: "Pistachio has no sign-in for \(host). Ask the person to open its sign-in page in Safari, where Pistachio offers to save it, or to add a login item for \(host) in Pistachio. Then call pistachio_sign_in again. Don't ask for the password yourself.")
        } else if logins.count > 1 {
            var r = answer(.chooseAccount, next: "Several accounts can sign in to \(host). Call pistachio_sign_in again with account set to one of these, or ask the person which.")
            r.signIn?.accounts = logins.map { SignInAccount(account: $0.name, username: $0.username ?? "", url: $0.url) }.sorted { $0.account < $1.account }
            return r
        } else {
            item = logins[0]
        }
        guard let username = item.username, !username.isEmpty else {
            return answer(.noAccount, account: item.name, next: "\(item.name) has no user name. Ask the person to add one in Pistachio, then call pistachio_sign_in again.")
        }
        _ = username
        let caller = Self.who(peer) + " in " + peer.cwd
        if let why = signIns.limited(caller: caller, host: host) {
            log("sign-in", [item.name], "refused (\(why))", peer, req)
            return answer(.blocked, account: item.name, next: "Pistachio paused sign-ins: \(why). Don't retry now.")
        }
        let url = SignIn.openURL(item: item, host: host)
        let submit = m.submit ?? true

        if !peer.isSSHForward, let g = grants.coveringSignIn(item.name, host: host, cwd: peer.cwd, ancestors: peer.ancestors) {
            guard grants.used([g.id]) else {
                log("sign-in", [item.name], "refused (couldn't save the grant's use)", peer, req)
                return Response(ok: false, error: Self.unsavedUse)
            }
            return startSignIn(item: item.name, host: host, url: url, submit: submit, browser: m.browser, peer: peer, req: req,
                               how: "allowed (grant \(g.id))")
        }
        var question = approvalRequest(.signIn, [item.name], peer, req,
                                       "sign in to \(host) as \(item.name), asked by \(Self.describe(peer, req))")
        question.page = origin
        question.offersGrant = true
        question.caller = ""   // never grouped with other requests
        switch try decide(question) {
        case .deny:
            signIns.noteRefusal(caller: caller, host: host)
            log("sign-in", [item.name], "denied (\(host))", peer, req)
            return answer(.refused, account: item.name, next: "The person refused signing in to \(host). Stop, and don't retry or look for the password elsewhere.")
        case .once:
            return startSignIn(item: item.name, host: host, url: url, submit: submit, browser: m.browser, peer: peer, req: req, how: "approved")
        case .grant(let choice):
            var how = "approved"
            if !(peer.cwd.isEmpty || Grant.normalize(peer.cwd) == "/" || peer.isSSHForward) {
                let session = choice.untilAgentQuits ? peer.sessionProcess.map { GrantSession(process: $0.stamp, name: $0.name) } : nil
                let g = grants.add(names: [], folder: peer.cwd, duration: choice.duration, createdBy: Self.who(peer),
                                   session: session, signIn: [item.name], hosts: [host])
                how = "approved (grant \(g.id) \(GrantStore.span(choice.duration)), \(g.limits))"
            }
            return startSignIn(item: item.name, host: host, url: url, submit: submit, browser: m.browser, peer: peer, req: req, how: how)
        }
    }

    private func startSignIn(item: String, host: String, url: String, submit: Bool, browser: String?, peer: PeerInfo,
                             req: Request, how: String) -> Response {
        let caller = Self.who(peer) + " in " + peer.cwd
        signIns.noteStart(caller: caller)
        let p = signIns.start(item: item, host: host, url: url, submit: submit, browser: browser,
                              asker: Self.describe(peer, req), caller: caller, account: item,
                              asked: SignInRegistry.Asked(peer: peer, request: req))
        log("sign-in", [item], "\(how) (\(host), sign-in \(p.id.prefix(8)))", peer, req)
        var r = Response(ok: true)
        r.signIn = p.state
        return r
    }

    /// accounts: the login items an agent could sign in to a site with. Names, user names and sign-in pages only.
    func accounts(_ req: Request, peer: PeerInfo) throws -> Response {
        guard !peer.isWebExtension else { return Response(ok: false, error: "accounts isn't available to extensions") }
        guard let host = SignIn.host(site: req.signIn?.site, url: req.signIn?.url) else {
            return Response(ok: false, error: "give the site, such as github.com")
        }
        let origin = "https://" + host
        let logins = try store.list().filter { $0.kind == .login && Services.mayFill(origin: origin, item: $0) }
        var r = Response(ok: true)
        var state = SignInState(status: logins.isEmpty ? .noAccount : .chooseAccount, host: host)
        state.accounts = logins.map { SignInAccount(account: $0.name, username: $0.username ?? "", url: $0.url) }.sorted { $0.account < $1.account }
        r.signIn = state
        return r
    }

    /// fill for a sign-in: the one value a step needs, under the sign-in's approval, to the browser doing it.
    func fillForSignIn(_ req: Request, peer: PeerInfo, id: String) throws -> Response {
        // The sign-in names the item; an extension may leave the name out, and one it gives must be that item.
        guard let p = signIns.get(id), !p.personSignsIn, !p.state.isFinal, p.decided, req.names == nil || req.names! == [p.item],
              p.state.browser?.lowercased() == peer.webExtensionName?.lowercased() else {
            log("fill", req.names ?? [], "refused (no such sign-in for this browser)", peer, req)
            return Response(ok: false, error: "This sign-in has ended or belongs to another browser.")
        }
        let name = p.item
        guard let info = try store.info(name) else { return Response(ok: false, error: "\(name) isn't in Pistachio.", missing: [name]) }
        guard let page = req.page, let host = Services.fillHost(page), host == p.host || host.hasSuffix("." + p.host),
              Services.mayFill(origin: page, item: info) else {
            signIns.update(id) {
                $0.state.status = .blocked
                $0.state.stage = nil
                $0.logged = true   // below
                $0.state.next = "The sign-in page left \(p.host), so Pistachio stopped. Don't retry; tell the person."
            }
            log("fill", [name], "refused (sign-in \(id.prefix(8)) left \(p.host) for \(req.page ?? "no page"))", peer, req)
            return Response(ok: false, error: "\(name) can't be filled on this site.")
        }
        guard p.releases < 6 else { return Response(ok: false, error: "This sign-in has used its fills.") }
        let value: String
        switch req.signIn?.field {
        case "username": value = info.username ?? ""
        case "password": value = try store.values([name])[name] ?? ""
        default: return Response(ok: false, error: "say which field: username or password")
        }
        guard !value.isEmpty else { return Response(ok: false, error: "\(name) has no \(req.signIn?.field ?? "value").") }
        signIns.update(id) {
            $0.releases += 1
            if req.signIn?.field == "password" { $0.released.append(value) }
            $0.state.stage = "filling"
            $0.deadline = min(Date().addingTimeInterval(SignIn.stepTimeout), $0.created.addingTimeInterval(SignIn.totalTimeout))
        }
        log("fill", [name], "allowed (\(req.signIn?.field ?? "") for sign-in \(id.prefix(8)) on \(host), asked by \(p.asker))", peer, req)
        return Response(ok: true, values: [name: value])
    }

    /// sign-in-report: what the browser doing a sign-in saw after a step.
    func signInReport(_ req: Request, peer: PeerInfo) -> Response {
        guard peer.isWebExtension, let m = req.signIn, let id = m.id, let status = m.status else {
            return Response(ok: false, error: "sign-in-report is for the browser doing the sign-in")
        }
        // While someone signs in themselves, no browser is chosen yet unless they named one; the first to see it says so.
        guard let p = signIns.get(id), (p.state.browser ?? (p.personSignsIn ? peer.webExtensionName : nil))?.lowercased() == peer.webExtensionName?.lowercased() else {
            return Response(ok: false, error: "This sign-in has ended or belongs to another browser.")
        }
        guard !p.personSignsIn || status == .signedIn || status == .alreadySignedIn else {
            return Response(ok: false, error: "the person is signing in; only report that they have")
        }
        guard !p.state.isFinal else { var r = Response(ok: true); r.signIn = p.state; return r }
        let browser = p.state.browser ?? peer.webExtensionName ?? "the browser"
        let wasWaiting = p.state.isWaiting
        // An extension reports what the page shows; only Pistachio's own clock ends a wait (timed_out).
        let reason = status == .needsYou ? (m.reason == "timed_out" ? "unknown_step" : (m.reason ?? "unknown_step")) : nil
        let updated = signIns.update(id) { q in
            q.state.status = status
            if q.state.browser == nil { q.state.browser = peer.webExtensionName }
            q.state.stage = status == .inProgress ? (m.stage ?? "checking") : nil
            q.state.reason = reason
            q.state.detail = status == .siteRejected || status == .blocked ? SignIn.trimmed(m.detail, masking: q.released) : nil
            if status == .needsYou {
                // The person has a while to finish the step, once; a later report doesn't move the end.
                if !wasWaiting { q.deadline = Date().addingTimeInterval(SignIn.needsYouTimeout) }
            } else {
                q.deadline = min(Date().addingTimeInterval(SignIn.stepTimeout), q.created.addingTimeInterval(SignIn.totalTimeout))
            }
            switch status {
            case .signedIn: q.state.next = "Signed in to \(q.host) in \(browser). Carry on there."
            case .alreadySignedIn: q.state.next = "\(q.host) was already signed in in \(browser). Carry on there."
            case .siteRejected: q.state.next = "\(q.host) didn't accept the saved sign-in for \(q.item). Tell the person, who can update it in Pistachio, or sign in on that page, where Pistachio offers to update it. Don't retry."
            case .needsYou where q.state.reason == "submit":
                q.state.next = "Pistachio filled the sign-in form for \(q.host) in \(browser) without submitting it, and asked the person to submit it. Call pistachio_sign_in_status with this id and a wait; it says signed_in once they do."
            case .needsYou:
                let what: String
                switch q.state.reason {
                case "code": what = "a one-time code"
                case "passkey": what = "a passkey"
                case "captcha": what = "a check that you're human"
                case "consent": what = "a consent screen"
                default: what = "a step Pistachio doesn't know"
                }
                q.state.next = "\(q.host) is asking for \(what) in \(browser), and Pistachio asked the person to finish it there. Call pistachio_sign_in_status with this id and a wait; it says signed_in once they do, or timed_out after five minutes."
            case .blocked: q.state.next = "Pistachio stopped the sign-in to \(q.host). Don't retry; tell the person."
            case .inProgress: q.state.next = "Still signing in to \(q.host). Call pistachio_sign_in_status with this id."
            default: q.state.next = nil
            }
            q.logged = q.state.isFinal   // below
        }
        if let u = updated, u.state.isFinal {
            if status == .signedIn { signIns.noteSuccess(caller: u.caller, host: u.host) }
            if status == .siteRejected { signIns.noteRejected(host: u.host, item: u.item) }
            log("sign-in", u.item.isEmpty ? [] : [u.item], "\(status.rawValue) (\(u.host), sign-in \(id.prefix(8)))", peer, req)
        } else if let u = updated, u.state.isWaiting, !wasWaiting {
            log("sign-in", [u.item], "needs you: \(u.state.reason ?? "unknown_step") (\(u.host), sign-in \(id.prefix(8)))", peer, req)
            signIns.onNeedsYou?(u)
        }
        var r = Response(ok: true)
        r.signIn = updated?.state
        return r
    }

    /// Logs the sign-ins that ended without a browser's report, under the program that asked for them.
    private func logEndedSignIns() {
        let ended = signIns.takeEnded()
        guard !ended.isEmpty else { return }
        serial.lock(); defer { serial.unlock() }
        for p in ended {
            guard let asked = p.asked else { continue }
            let how = p.state.reason ?? p.state.status.rawValue
            writeLog("sign-in", p.item.isEmpty ? [] : [p.item], "\(how) (\(p.host), sign-in \(p.id.prefix(8)))", asked.peer, asked.request)
        }
    }

    /// The sign-in ops that wait, answered outside the broker's lock: an agent following a sign-in, a browser waiting
    /// for the next one, and a browser's answer about its tabs. Nil for every other op.
    func signInWaiting(_ req: Request, peer: PeerInfo) -> Response? {
        let m = req.signIn ?? SignInMessage()
        func with(_ state: SignInState?) -> Response {
            guard let state else { return Response(ok: false, error: "no such sign-in; it may have ended") }
            var r = Response(ok: true)
            r.signIn = state
            return r
        }
        switch req.op {
        case "sign-in-status":
            guard !peer.isWebExtension, let id = m.id, let p = signIns.get(id) else { return with(nil) }
            if p.state.isFinal { return with(p.state) }
            return with(signIns.wait(id, after: p.revision, seconds: m.wait ?? 0)?.state)
        case "sign-in-next":
            guard peer.isWebExtension, let browser = peer.webExtensionName else { return Response(ok: false, error: "for extensions") }
            var state = SignInState(status: .inProgress)
            let next = signIns.next(for: browser, seconds: m.wait ?? 0)
            state.pending = next.offers
            state.focus = next.focus.isEmpty ? nil : next.focus
            return with(state)
        case "sign-in-claim":
            guard peer.isWebExtension, let browser = peer.webExtensionName, let id = m.id else { return Response(ok: false, error: "for extensions") }
            return with(signIns.claim(id, browser: browser, tab: m.tab))
        default:
            return nil
        }
    }

    /// Deletes one or many items with one approval. If any named item is missing nothing is deleted, so a typo
    /// in a list never leaves half of it gone.
    func remove(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        let existing = Set(try store.list().map(\.name))
        let missing = names.filter { !existing.contains($0) }
        if missing.count == names.count { return Response(ok: true, missing: missing) }
        guard missing.isEmpty else { return Response(ok: false, error: "no item named \(missing.joined(separator: ", ")); nothing deleted", missing: missing) }
        let what = names.count == 1 ? names[0] : Self.count(names)
        guard try ask(.delete, names, peer, req, "delete \(what), asked by \(Self.describe(peer, req))").allowed else {
            log("rm", names, "denied", peer, req)
            return Response(ok: false, error: "removal of \(what) was not approved")
        }
        var done: [String] = []
        for name in names {
            do {
                try keepCurrent(name, reason: .deleted, by: Self.who(peer))
                _ = try store.remove(name)
                done.append(name)
            } catch {
                log("rm", done, "approved (stopped at \(name))", peer, req)
                return Response(ok: false, error: "deleted \(done.count) of \(names.count), then \(name) failed: \(error)")
            }
        }
        log("rm", names, "approved", peer, req)
        pruneVersions()
        return Response(ok: true)
    }

    /// The part of an approval that names a change to who may read an item without asking, or to whether it's treated
    /// as a secret: these change protection, so an approval never applies them unnamed.
    static func settingChanges(agentSafe: Bool?, kind: ItemKind?, from current: SecretInfo?) -> String {
        var parts: [String] = []
        if let a = agentSafe, a != (current?.agentSafe ?? false) {
            parts.append(a ? "let agents read it without approval" : "require approval to read it")
        }
        if let k = kind, current == nil ? !k.isSecret : k != current!.kind {
            parts.append("make it a \(k.label.lowercased())" + (k.isSecret ? "" : " (not masked, pushed as plain text)"))
        }
        return parts.isEmpty ? "" : " and " + parts.joined(separator: " and ")
    }

    /// Changes agent-safe, kind, service, note, fill sites or expiry date on many items with one approval. Values are untouched.
    func update(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        guard req.agentSafe != nil || req.kind != nil || req.service != nil || req.note != nil || req.fillSites != nil
                || req.username != nil || req.url != nil || req.expires != nil else {
            return Response(ok: false, error: "nothing to change: give agent-safe, kind, service, note, fill sites, user name, URL or expiry date")
        }
        if let e = Services.loginURLProblem(req.url) ?? ItemExpiry.problem(req.expires) { return Response(ok: false, error: e) }
        var sites: [String]?
        if let given = req.fillSites {
            switch Services.fillSites(given) {
            case .success(let s): sites = s
            case .failure(let e): return Response(ok: false, error: e.description)
            }
        }
        let existing = Set(try store.list().map(\.name))
        let missing = names.filter { !existing.contains($0) }
        guard missing.isEmpty else { return Response(ok: false, missing: missing) }
        var changes: [String] = []
        if let a = req.agentSafe { changes.append(a ? "let agents read" : "require approval for") }
        if let k = req.kind { changes.append("set the kind to \(k.label.lowercased()) for") }
        if let s = req.service { changes.append(s.isEmpty ? "clear the service of" : "set the service to \(s) for") }
        if req.note != nil { changes.append("change the note of") }
        if let u = req.username { changes.append(u.isEmpty ? "clear the user name of" : "set the user name to \(u) for") }
        if let u = req.url { changes.append(u.isEmpty ? "clear the URL of" : "set the URL to \(u) for") }
        let expires = req.expires.flatMap(ItemExpiry.normalize)
        if let d = expires { changes.append(d.isEmpty ? "clear the expiry date of" : "set the expiry date to \(d) for") }
        if let s = sites { changes.append(s.isEmpty ? "let Safari fill on the default sites" : "let Safari fill only on \(s.joined(separator: ", "))") }
        let reason = "\(changes.joined(separator: " and ")) \(names.count == 1 ? names[0] : Self.count(names)), asked by \(Self.who(peer))"
        guard try ask(.change, names, peer, req, reason).allowed else {
            log("update", names, "denied", peer, req)
            return Response(ok: false, error: "the change was not approved")
        }
        for name in names {
            try store.save(name: name, value: nil, kind: req.kind, agentSafe: req.agentSafe, note: req.note, usedIn: nil,
                           service: req.service, fillSites: sites, username: req.username, url: req.url, expires: expires)
        }
        log("update", names, sites.map { "approved (fill sites: \($0.isEmpty ? "default" : $0.joined(separator: ", ")))" } ?? "approved", peer, req)
        return Response(ok: true)
    }

    /// Many items, one approval. Existing items are skipped unless `replace` is set.
    func importItems(_ req: Request, peer: PeerInfo) throws -> Response {
        var byName: [String: ImportItem] = [:]
        for item in req.items ?? [] {
            guard Wire.isValidName(item.name) else { throw StoreError.badName(item.name) }
            guard !item.value.isEmpty else { return Response(ok: false, error: "\(item.name) has an empty value") }
            byName[item.name] = item   // last one wins, as in a .env file
        }
        let given = req.environments ?? []
        if let problem = Self.invalid(given) { return Response(ok: false, error: problem) }
        guard !byName.isEmpty || !given.isEmpty else { return Response(ok: false, error: "nothing to import") }
        let existing = Set(try store.list().map(\.name))
        let names = byName.keys.sorted()
        let toAdd = names.filter { !existing.contains($0) }
        let toReplace = req.replace == true ? names.filter { existing.contains($0) } : []
        let skipped = req.replace == true ? [] : names.filter { existing.contains($0) }
        let writing = toAdd + toReplace
        guard !writing.isEmpty else {
            // Nothing new to save, but the files still say which variables their environments have.
            if !given.isEmpty {
                guard try ask(.change, given.map(\.scope), peer, req, "record which variables \(Self.describeScopes(given)) has, asked by \(Self.describe(peer, req))").allowed else {
                    log("import", [], "denied (environment records)", peer, req)
                    return Response(ok: false, error: "recording the environment was not approved")
                }
                try applyImported(given)
                log("import", given.map(\.scope), "approved (environment records only)", peer, req)
            }
            return Response(ok: true, added: [], replaced: [], skipped: skipped)
        }

        var what: [String] = []
        if !toAdd.isEmpty { what.append("add \(Self.count(toAdd))") }
        if !toReplace.isEmpty { what.append("overwrite \(Self.count(toReplace))") }
        let infos = Dictionary(try store.list().map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let opened = writing.filter { byName[$0]!.agentSafe == true && infos[$0]?.agentSafe != true }
        let plain = writing.filter { n in byName[n]!.kind.map { !$0.isSecret && (infos[n]?.kind.isSecret ?? true) } ?? false }
        if !opened.isEmpty { what.append("let agents read \(Self.count(opened)) without approval") }
        if !plain.isEmpty { what.append("save \(Self.count(plain)) as plain values (not masked, pushed as plain text)") }
        var from = ""
        if let src = req.source, !src.isEmpty { from = " from \(Self.tilde(src))" }
        if !given.isEmpty { from += " and record which variables \(Self.describeScopes(given)) has" }
        guard try ask(.importItems, writing, peer, req, "\(what.joined(separator: " and "))\(from), asked by \(Self.describe(peer, req))").allowed else {
            log("import", writing, "denied", peer, req)
            return Response(ok: false, error: "import was not approved")
        }
        var done: [String] = []
        for name in writing {
            let i = byName[name]!
            do {
                let expires = try expiry(of: name, with: i.value, given: nil)
                if toReplace.contains(name) { try keepCurrent(name, reason: .changed, by: Self.who(peer), unlessEqualTo: i.value) }
                try store.save(name: name, value: i.value, kind: i.kind, agentSafe: i.agentSafe, note: i.note, usedIn: i.usedIn,
                               service: i.service, fillSites: nil, username: nil, url: nil, expires: expires)
                done.append(name)
            } catch {
                log("import", done, "approved (stopped at \(name))", peer, req)
                return Response(ok: false, error: "saved \(done.count) of \(writing.count), then \(name) failed: \(error)",
                                added: toAdd.filter(done.contains), replaced: toReplace.filter(done.contains), skipped: skipped)
            }
        }
        try applyImported(given)
        log("import", writing, given.isEmpty ? "approved" : "approved (and recorded \(Self.describeScopes(given)))", peer, req)
        pruneVersions()
        return Response(ok: true, added: toAdd, replaced: toReplace, skipped: skipped)
    }

    /// A grant made ahead of time, e.g. before leaving an agent to work.
    func grant(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        let existing = try store.list().map(\.name)
        let missing = names.filter { entry in
            if Grant.isPattern(entry) { return !existing.contains { Grant.entry(entry, matches: $0) } }
            return !Wire.isValidName(entry) || !existing.contains(entry)
        }
        guard missing.isEmpty else { return Response(ok: false, missing: missing) }
        guard !peer.isSSHForward else { return Response(ok: false, error: "grants can't be made over SSH: make them on the Mac running Pistachio") }
        let folder = Grant.normalize(req.folder ?? peer.cwd)
        guard !folder.isEmpty, folder != "/" else { return Response(ok: false, error: "a grant needs a folder other than /") }
        let duration = req.duration ?? 3600
        guard duration > 0 else { return Response(ok: false, error: "the duration must be positive") }
        if req.origin == "mcp" {
            // An agent asking for itself: only its own folder, nothing in production or a whole project, and only for its
            // session (the owner sees the duration it asked for and decides).
            if let entry = names.first(where: Self.reachesProduction) {
                return Response(ok: false, error: "an agent can't ask for \(entry): grants it asks for can't include production or a whole project. The owner can grant it with pst grant.")
            }
            guard folder == Grant.normalize(peer.cwd) else {
                return Response(ok: false, error: "an agent can only ask for a grant on the folder it runs in")
            }
            guard req.session == true else {
                return Response(ok: false, error: "a grant an agent asks for lasts only for its session; ask with session")
            }
        }
        var session: GrantSession?
        if req.session == true {
            guard let p = peer.sessionProcess else {
                return Response(ok: false, error: "no agent process to tie the grant to: run it from the agent's session, or leave out --session")
            }
            session = GrantSession(process: p.stamp, name: p.name)
        }
        if let uses = req.uses, uses < 1 { return Response(ok: false, error: "uses must be 1 or more") }
        if let commands = req.commands, commands.isEmpty || commands.contains(where: \.isEmpty) {
            return Response(ok: false, error: "each command needs at least one word")
        }
        let worktrees = Repo.commonDir(for: folder) != nil ? " (and its worktrees)" : ""
        let preview = Grant(names: names, folder: folder, expires: Date(), createdBy: "", session: session, commands: req.commands, usesLeft: req.uses)
        let limits = preview.limits.isEmpty ? "" : " (\(preview.limits))"
        let reason = "let programs in \(Self.tilde(folder))\(worktrees) read \(Self.count(names)) without asking \(GrantStore.span(duration))\(limits), asked by \(Self.who(peer))"
        guard try ask(.grant, names, peer, req, reason, duration: duration, folder: folder).allowed else {
            log("grant", names, "denied", peer, req)
            return Response(ok: false, error: "the grant was not approved")
        }
        let g = grants.add(names: names, folder: folder, duration: duration, createdBy: Self.who(peer),
                           session: session, commands: req.commands, uses: req.uses)
        log("grant", names, "approved (grant \(g.id) \(GrantStore.span(duration))\(limits))", peer, req)
        return Response(ok: true, grants: [g])
    }

    /// Moves items into a project and environment (or back to shared), keeping value and metadata. All or
    /// nothing up front: every target id must be free before anything moves. Files that reference the old ids
    /// are the caller's to update, from `moved` and each item's `usedIn`.
    func move(_ req: Request, peer: PeerInfo) throws -> Response {
        let ids = Array(Set(req.names ?? [])).sorted()
        guard !ids.isEmpty else { return Response(ok: false, error: "no names given") }
        let project = req.project ?? "", environment = project.isEmpty ? "" : (req.environment ?? "")
        let infos = Dictionary(uniqueKeysWithValues: try store.list().map { ($0.name, $0) })
        let missing = ids.filter { infos[$0] == nil }
        guard missing.isEmpty else { return Response(ok: false, missing: missing) }
        var targets: [String: String] = [:]
        for id in ids {
            let target = ItemID(project: project, environment: environment, name: infos[id]!.ref.name)
            guard target.isValid else {
                return Response(ok: false, error: "\(project)/\(environment) is not a valid project and environment")
            }
            if target.string != id { targets[id] = target.string }
        }
        guard !targets.isEmpty else { return Response(ok: true, moved: [:]) }
        let taken = targets.values.filter { infos[$0] != nil }.sorted()
        guard taken.isEmpty else { return Response(ok: false, error: "already exists: \(taken.joined(separator: ", "))") }
        guard Set(targets.values).count == targets.count else { return Response(ok: false, error: "two items would get the same id") }

        let moving = targets.keys.sorted()
        let place = project.isEmpty ? "shared items" : "\(project)/\(environment)"
        guard try ask(.move, moving, peer, req, "move \(Self.count(moving)) to \(place), asked by \(Self.who(peer))").allowed else {
            log("move", moving, "denied", peer, req)
            return Response(ok: false, error: "the move was not approved")
        }
        let values = try store.values(moving)
        var done: [String: String] = [:]
        for id in moving {
            let info = infos[id]!, to = targets[id]!
            do {
                guard let value = values[id] else { throw StoreError.notFound(id) }
                try store.save(name: to, value: value, kind: info.kind, agentSafe: info.agentSafe, note: info.note,
                               usedIn: info.usedIn, service: info.service ?? "", fillSites: info.fillSites ?? [],
                               username: info.username ?? "", url: info.url ?? "", expires: info.expires ?? "")
                _ = try store.remove(id)
                try versions.rename(from: id, to: to)
                done[id] = to
            } catch {
                try? recordMoves(done)
                log("move", done.keys.sorted(), "approved (stopped at \(id))", peer, req)
                return Response(ok: false, error: "moved \(done.count) of \(moving.count), then \(id) failed: \(error)", moved: done)
            }
        }
        try recordMoves(done)
        log("move", moving, "approved (to \(place))", peer, req)
        return Response(ok: true, moved: done)
    }

    // MARK: environment records

    /// "API_URL to https://api.example.com, DB to item shop/production/DB": what each variable will resolve to, so an
    /// approval shows where a later run's values and settings come from, not just the variable names. Plain settings
    /// are never secret (checked by `invalid`); long ones are shortened, and past eight the rest are counted.
    static func describeTargets(_ entries: [(String, EnvironmentEntry)]) -> String {
        func shown(_ e: EnvironmentEntry) -> String {
            switch e {
            case .credential(let id): return "item \(id)"
            case .literal(let v): return v.count > 80 ? String(v.prefix(77)) + "…" : v
            }
        }
        let listed = entries.prefix(8).map { "\($0.0) to \(shown($0.1))" }
        let more = entries.count - listed.count
        return listed.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    static func describeScopes(_ records: [EnvironmentRecord]) -> String {
        let scopes = Array(Set(records.map(\.scope))).sorted()
        return scopes.count == 1 ? scopes[0] : "\(scopes.count) environments"
    }

    /// Nil when every record is well formed: a valid scope, variable names and item IDs, and plain values that are
    /// plain (no references, at most 4 KB).
    static func invalid(_ records: [EnvironmentRecord]) -> String? {
        for r in records {
            guard RemoteLink.isValidScope(r.scope) else { return "\(r.scope) is not a valid project and environment" }
            for (name, entry) in r.variables {
                guard EnvironmentRecord.isValidVariable(name) else { return "\(name) is not a valid variable name" }
                switch entry {
                case .credential(let id):
                    guard Wire.isValidName(id) else { return "\(id) is not a valid item id" }
                case .literal(let v):
                    if References.mentionsReference(v) {
                        return "\(name): a plain value can't hold a pistachio:// reference; point it at the item instead"
                    }
                    if v.utf8.count > 4096 { return "\(name): plain values are limited to 4 KB" }
                    if !EnvironmentMigration.isPlainSetting(v) && EnvironmentRecord.mayBeSecret(name: name, value: v) {
                        return "\(name) looks like a secret; save it as an item (pst set) and point the variable at it"
                    }
                }
            }
        }
        return nil
    }

    /// After an import: each file's variables join its environment's record, for the items that now exist. Several
    /// files for one environment apply in order, later ones winning, as when they're loaded.
    private func applyImported(_ given: [EnvironmentRecord]) throws {
        guard !given.isEmpty else { return }
        let items = try store.list()
        let ids = Set(items.map(\.name))
        var byScope: [String: [String: EnvironmentEntry]] = [:]
        var order: [String] = []
        for r in given {
            if byScope[r.scope] == nil { order.append(r.scope) }
            for (name, entry) in r.variables where entry.item.map(ids.contains) ?? true { byScope[r.scope, default: [:]][name] = entry }
        }
        let stored = Dictionary(uniqueKeysWithValues: try records.environments().map { ($0.scope, $0) })
        for scope in order {
            guard let vars = byScope[scope], !vars.isEmpty else { continue }
            try records.save(EnvironmentRecords.applying(vars, to: stored[scope], scope: scope, items: items))
        }
    }

    /// New project items join their environment's record when it has one and the name is free. With no record yet,
    /// the environment keeps working as before until one is made.
    private func addToOwnEnvironment(_ ids: [String]) throws {
        let stored = Dictionary(uniqueKeysWithValues: try records.environments().map { ($0.scope, $0) })
        var changed: [String: EnvironmentRecord] = [:]
        for id in ids {
            guard let ref = ItemID(id), !ref.isShared else { continue }
            let scope = "\(ref.project)/\(ref.environment)"
            guard var r = changed[scope] ?? stored[scope], r.variables[ref.name] == nil else { continue }
            r.set(ref.name, .credential(id))
            r.updatedAt = Date()
            changed[scope] = r
        }
        for r in changed.values { try records.save(r) }
    }

    /// Records follow moved items to their new IDs, as files do.
    private func recordMoves(_ moved: [String: String]) throws {
        guard !moved.isEmpty else { return }
        for r in EnvironmentRecords.renaming(try records.environments(), moved) { try records.save(r) }
        try addToOwnEnvironment(Array(moved.values))
    }

    /// `env migrate`: adds variables to records where they're missing, with one approval. Never changes a stored
    /// variable, so it's safe to run again.
    func addToEnvironments(_ req: Request, peer: PeerInfo) throws -> Response {
        let given = req.environments ?? []
        guard !given.isEmpty else { return Response(ok: false, error: "no environments given") }
        if let problem = Self.invalid(given) { return Response(ok: false, error: problem) }
        guard Set(given.map(\.scope)).count == given.count else { return Response(ok: false, error: "an environment is given twice") }
        let stored = Dictionary(uniqueKeysWithValues: try records.environments().map { ($0.scope, $0) })
        let planned = given.map { EnvironmentRecords.adding($0, to: stored[$0.scope]) }
        let changed = planned.filter { $0.record != stored[$0.record.scope] }
        guard !changed.isEmpty else { return Response(ok: true, environments: []) }
        let count = changed.reduce(0) { $0 + $1.added.count }
        let scopes = changed.map(\.record.scope)
        let added = changed.flatMap { c in c.added.sorted().compactMap { n in c.record.variables[n].map { (n, $0) } } }
        let what = count == 0 ? "mark \(Self.describeScopes(changed.map(\.record))) as checked"
            : "record \(count) variable\(count == 1 ? "" : "s") in \(Self.describeScopes(changed.map(\.record))) (\(Self.describeTargets(added)))"
        guard try ask(.change, scopes, peer, req, "\(what), from your items and the files they came from, asked by \(Self.describe(peer, req))").allowed else {
            log("environment-add", scopes, "denied", peer, req)
            return Response(ok: false, error: "recording the environments was not approved")
        }
        for c in changed { try records.save(c.record) }
        log("environment-add", scopes, "approved (\(count) variable\(count == 1 ? "" : "s"))", peer, req)
        return Response(ok: true, environments: changed.map(\.record))
    }

    /// `env set`, `env unset`, `env confirm`: one environment, one approval.
    func setEnvironment(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let scope = req.names?.first, req.names?.count == 1, RemoteLink.isValidScope(scope) else {
            return Response(ok: false, error: "give one environment, such as shop/development")
        }
        if let r = req.environments?.first, r.scope != scope || req.environments!.count > 1 {
            return Response(ok: false, error: "the variables given are for another environment")
        }
        let set = req.environments?.first?.variables ?? [:]
        if let problem = Self.invalid([EnvironmentRecord(scope: scope, variables: set)]) { return Response(ok: false, error: problem) }
        let unset = Array(Set(req.unset ?? [])).sorted(), confirm = Array(Set(req.confirm ?? [])).sorted()
        guard !set.isEmpty || !unset.isEmpty || !confirm.isEmpty else { return Response(ok: false, error: "nothing to change") }
        let items = try store.list()
        let ids = Set(items.map(\.name))
        let missing = set.values.compactMap(\.item).filter { !ids.contains($0) }
        guard missing.isEmpty else { return Response(ok: false, missing: Array(Set(missing)).sorted()) }
        var record = try records.environments().first { $0.scope == scope } ?? EnvironmentRecords.seeded(scope: scope, items: items, now: Date())
        let unknown = (unset + confirm).filter { record.variables[$0] == nil && set[$0] == nil }
        guard unknown.isEmpty else { return Response(ok: false, error: "\(scope) has no variable \(unknown.joined(separator: ", "))") }
        var parts: [String] = []
        if !set.isEmpty { parts.append("set \(Self.describeTargets(set.keys.sorted().map { ($0, set[$0]!) }))") }
        if !unset.isEmpty { parts.append("remove \(unset.joined(separator: ", "))") }
        if !confirm.isEmpty { parts.append("confirm \(confirm.joined(separator: ", "))") }
        let reason = "\(parts.joined(separator: " and ")) in \(scope), asked by \(Self.describe(peer, req))"
        guard try ask(.change, [scope], peer, req, reason).allowed else {
            log("environment-set", [scope], "denied", peer, req)
            return Response(ok: false, error: "the change to \(scope) was not approved")
        }
        for (name, entry) in set { record.set(name, entry) }
        for name in unset { record.unset(name) }
        record.inferred.removeAll { confirm.contains($0) }
        record.updatedAt = Date()
        try records.save(record)
        log("environment-set", [scope], "approved (\(parts.joined(separator: "; ")))", peer, req)
        return Response(ok: true, environments: [record])
    }

    /// `env rm`: forgets an environment's record. Its items stay; `run --env` goes back to finding them by ID.
    func removeEnvironment(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let scope = req.names?.first, req.names?.count == 1, RemoteLink.isValidScope(scope) else {
            return Response(ok: false, error: "give one environment, such as shop/development")
        }
        guard try records.environments().contains(where: { $0.scope == scope }) else { return Response(ok: true, missing: [scope]) }
        guard try ask(.delete, [scope], peer, req, "forget the record of \(scope) (its items stay), asked by \(Self.describe(peer, req))").allowed else {
            log("environment-remove", [scope], "denied", peer, req)
            return Response(ok: false, error: "removing the record of \(scope) was not approved")
        }
        try records.removeEnvironment(scope)
        log("environment-remove", [scope], "approved", peer, req)
        return Response(ok: true)
    }

    /// Values for `pst export --values`, which writes them to a file in plain text, or with `clipboard` puts them on the
    /// clipboard. Always asks, naming the file or the environment: no grant, agent-safe setting or earlier approval
    /// stands in, because the values leave Latchkey for good (a file can at least be found again; a copy can't). The
    /// file is the caller's claim, shown as such; an agent through `pst mcp` can't ask at all.
    func export(_ req: Request, peer: PeerInfo) throws -> Response {
        guard req.origin != "mcp" else {
            return Response(ok: false, error: "an agent can't export values in plain text; it can export references (pst export without --values)")
        }
        guard !peer.isWebExtension else { return Response(ok: false, error: "export isn't available to Safari") }
        let clipboard = req.clipboard == true
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        if clipboard {
            guard req.project != nil else { return Response(ok: false, error: "copying to the clipboard needs the environment") }
            guard !peer.isSSHForward else { return Response(ok: false, error: "the clipboard is on the other computer; copy there, or write a file with pst export --values --out") }
        } else {
            guard let dest = req.destination, dest.hasPrefix("/") else { return Response(ok: false, error: "export needs the full path of the file it writes") }
        }
        let existing = Set(try store.list().map(\.name))
        let missing = names.filter { !existing.contains($0) }
        guard missing.isEmpty else { return Response(ok: false, missing: missing) }
        let scope = req.project.map { " from \($0)" } ?? ""
        let dest = req.destination ?? ""
        let reason: String
        if clipboard {
            reason = "copy \(Self.count(names))\(scope) to the clipboard in plain text, for this Mac only and cleared after \(AppPreferences.clipboardSeconds(req.clearAfter)) seconds, asked by \(Self.describe(peer, req))"
        } else {
            let place = peer.isSSHForward ? "\(dest) on another computer" : Self.tilde(dest)
            reason = "write \(Self.count(names))\(scope) in plain text to \(place), asked by \(Self.describe(peer, req))"
        }
        guard try ask(.read, names, peer, req, reason).allowed else {
            log("export", names, clipboard ? "denied (copy to the clipboard)" : "denied (plain text to \(dest))", peer, req)
            return Response(ok: false, error: "the export was not approved")
        }
        let values = try store.values(names)
        log("export", names, clipboard ? "approved (copied to the clipboard)" : ExportedFile.decision + dest + ")", peer, req)
        return Response(ok: true, values: values)
    }

    /// Remembers remotes as a project's, so its checkouts elsewhere are recognized. A remote belongs to one project.
    func linkProject(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let name = req.project, ItemID.isValidPart(name) else { return Response(ok: false, error: "give a project name") }
        let origins = Array(Set(req.origins ?? [])).sorted()
        guard !origins.isEmpty else { return Response(ok: false, error: "no remotes given") }
        if let bad = origins.first(where: { GitRemotes.normalize($0) != $0 }) { return Response(ok: false, error: "\(bad) is not a normalized remote") }
        let all = try records.projects()
        if let other = all.first(where: { $0.name != name && !Set($0.origins).isDisjoint(with: origins) }) {
            let shared = origins.filter(other.origins.contains)
            return Response(ok: false, error: "\(shared.joined(separator: ", ")) belongs to project \(other.name); unlink it there first (pst project unlink \(other.name) \(shared[0]))")
        }
        var project = all.first { $0.name == name } ?? ProjectRecord(name: name, origins: [])
        let new = origins.filter { !project.origins.contains($0) }
        guard !new.isEmpty else { return Response(ok: true, projects: [project]) }
        guard try ask(.change, [name], peer, req, "remember \(new.joined(separator: ", ")) as project \(name), so its checkouts on your Macs are recognized, asked by \(Self.describe(peer, req))").allowed else {
            log("project-link", [name], "denied", peer, req)
            return Response(ok: false, error: "linking \(name) was not approved")
        }
        project.origins = Array(Set(project.origins + new)).sorted()
        try records.save(project)
        log("project-link", [name], "approved (\(new.joined(separator: ", ")))", peer, req)
        return Response(ok: true, projects: [project])
    }

    func unlinkProject(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let name = req.project, var project = try records.projects().first(where: { $0.name == name }) else {
            return Response(ok: false, error: "no project \(req.project ?? "") is linked")
        }
        let origins = Set(req.origins ?? [])
        let removing = project.origins.filter(origins.contains)
        guard !removing.isEmpty else { return Response(ok: false, error: "\(name) isn't linked to \(origins.sorted().joined(separator: ", "))") }
        guard try ask(.change, [name], peer, req, "forget \(removing.joined(separator: ", ")) as project \(name), asked by \(Self.describe(peer, req))").allowed else {
            log("project-unlink", [name], "denied", peer, req)
            return Response(ok: false, error: "unlinking \(name) was not approved")
        }
        project.origins.removeAll { origins.contains($0) }
        // With no remotes left there's nothing to recognize it by.
        if project.origins.isEmpty { try records.removeProject(project.id) } else { try records.save(project) }
        log("project-unlink", [name], "approved (\(removing.joined(separator: ", ")))", peer, req)
        return Response(ok: true, projects: [project])
    }

    // MARK: duplicates

    /// Which items hold the same value. The values are compared here and never returned, but reading them all is still
    /// reading them, so this asks every time (no grant or agent-safe setting stands in), and agents can't ask at all:
    /// which keys are shared is itself worth knowing.
    func duplicates(_ req: Request, peer: PeerInfo) throws -> Response {
        guard req.origin != "mcp" else { return Response(ok: false, error: "an agent can't compare values; ask the owner to run pst duplicates") }
        guard !peer.isWebExtension else { return Response(ok: false, error: "finding duplicates isn't available to Safari") }
        let items = try store.list().filter { $0.kind.isSecret }
        guard !items.isEmpty else { return Response(ok: true, groups: []) }
        let names = items.map(\.name)
        guard try ask(.compare, names, peer, req, "compare the values of \(Self.count(names)) to find duplicates (no value leaves Pistachio), asked by \(Self.describe(peer, req))").allowed else {
            log("duplicates", [], "denied", peer, req)
            return Response(ok: false, error: "finding duplicates was not approved")
        }
        let values = try store.values(names)
        let groups = Duplicates.groups(values: values, items: items)
        let identifiers = groups.joined().filter { id in
            values[id].map { Duplicates.looksLikeIdentifier(name: ItemID(id)?.name ?? id, value: $0) } ?? false
        }
        log("duplicates", groups.flatMap { $0 }, "approved (\(groups.count) group\(groups.count == 1 ? "" : "s"))", peer, req)
        return Response(ok: true, groups: groups, identifiers: identifiers)
    }

    /// Which values found in files equal a stored item. Like `duplicates`, the comparison happens here: the caller sends
    /// the values it found (`items`, each named by its position) and gets back only the IDs of the items they equal,
    /// never a stored value. It asks every time, and agents can't ask.
    func scan(_ req: Request, peer: PeerInfo) throws -> Response {
        guard req.origin != "mcp" else { return Response(ok: false, error: "an agent can't compare values; ask the owner to run pst scan") }
        guard !peer.isWebExtension else { return Response(ok: false, error: "scanning files isn't available to Safari") }
        let found = (req.items ?? []).filter { $0.value.count >= Duplicates.shortest && !References.containsReference($0.value) }
        let items = try store.list().filter { $0.kind.isSecret }
        guard !found.isEmpty, !items.isEmpty else { return Response(ok: true, matches: [:]) }
        let names = items.map(\.name)
        guard try ask(.scan, names, peer, req, "compare \(found.count) value\(found.count == 1 ? "" : "s") found in files with the values of \(Self.count(names)) (no stored value leaves Pistachio), asked by \(Self.describe(peer, req))").allowed else {
            log("scan", [], "denied", peer, req)
            return Response(ok: false, error: "scanning was not approved")
        }
        var byValue: [String: [String]] = [:]
        for (id, value) in try store.values(names) where value.count >= Duplicates.shortest { byValue[value, default: []].append(id) }
        var matches: [String: [String]] = [:]
        for item in found { if let ids = byValue[item.value] { matches[item.name] = ids.sorted() } }
        log("scan", Set(matches.values.joined()).sorted(), "approved (\(matches.count) of \(found.count) match)", peer, req)
        return Response(ok: true, matches: matches)
    }

    /// Makes items holding one value into one shared item, `into`: it's created from them (or must already hold the same
    /// value), the others are deleted (kept in Recently Deleted), and environment records follow. Files are the caller's
    /// to update, from `moved` and each item's `usedIn`, as after a move.
    func combine(_ req: Request, peer: PeerInfo) throws -> Response {
        guard req.origin != "mcp" else { return Response(ok: false, error: "an agent can't combine items; ask the owner to run pst combine") }
        let ids = Array(Set(req.names ?? [])).sorted()
        guard ids.count >= 2 || (ids.count == 1 && req.into != ids.first) else { return Response(ok: false, error: "give the items to combine") }
        // Into a shared item, or into one item of the environment they're all in (two names for one value there).
        guard let into = req.into, let target = ItemID(into), Wire.isValidName(into),
              target.isShared || ids.allSatisfy({ ItemID($0).map { $0.project == target.project && $0.environment == target.environment } ?? false }) else {
            return Response(ok: false, error: "combine needs a shared item name, such as OPENAI_API_KEY, or an item in the environment they're all in")
        }
        let infos = Dictionary(uniqueKeysWithValues: try store.list().map { ($0.name, $0) })
        let missing = ids.filter { infos[$0] == nil }
        guard missing.isEmpty else { return Response(ok: false, missing: missing) }
        let sources = ids.filter { $0 != into }
        let what = "combine \(Self.count(ids)) into \(target.isShared ? "the shared item " : "")\(into)\(infos[into] != nil ? "" : " (new)")"
        // Ask before reading any value: comparing them is reading them, and whether two secrets match is itself worth
        // knowing (as for duplicates and scan), so no answer about their values comes back unapproved.
        guard try ask(.move, ids, peer, req, "\(what); the others are deleted and references follow, asked by \(Self.who(peer))").allowed else {
            log("combine", ids, "denied", peer, req)
            return Response(ok: false, error: "combining was not approved")
        }
        let values = try store.values(ids + (infos[into] != nil ? [into] : []))
        guard Set(ids.compactMap { values[$0] }).count == 1, let value = values[ids[0]] else {
            log("combine", ids, "approved, not combined (values differ)", peer, req)
            return Response(ok: false, error: "these items don't all hold the same value; nothing was combined")
        }
        if infos[into] != nil, values[into] != value {
            log("combine", ids, "approved, not combined (\(into) differs)", peer, req)
            return Response(ok: false, error: "\(into) already exists with a different value; choose another name")
        }
        if infos[into] == nil {
            let parts = ids.compactMap { infos[$0] }
            // The strictest settings among them: agents may read it only if they could read every one.
            let kind = parts.first?.kind ?? .token
            let services = Set(parts.compactMap(\.service))
            try store.save(name: into, value: value, kind: kind, agentSafe: parts.allSatisfy(\.agentSafe),
                           note: "combined from \(ids.joined(separator: ", "))", usedIn: parts.flatMap { $0.usedIn ?? [] },
                           service: services.count == 1 ? services.first! : "", fillSites: nil, username: nil, url: nil,
                           // One value, so one expiry: the earliest anyone entered.
                           expires: parts.compactMap(\.expires).min())
        } else {
            try store.save(name: into, value: nil, kind: nil, agentSafe: nil, note: nil, usedIn: sources.compactMap { infos[$0]?.usedIn }.flatMap { $0 })
        }
        var moved: [String: String] = [:]
        for id in sources {
            try keepCurrent(id, reason: .deleted, by: Self.who(peer))
            _ = try store.remove(id)
            moved[id] = into
        }
        for r in EnvironmentRecords.renaming(try records.environments(), moved) { try records.save(r) }
        pruneVersions()
        log("combine", ids, "approved (into \(into))", peer, req)
        return Response(ok: true, moved: moved)
    }

    // MARK: versions

    /// Saves the item's current value as a version before it's replaced or deleted. Skipped when the new value
    /// is the same as the old, so re-importing an unchanged file adds no history.
    private func keepCurrent(_ name: String, reason: Version.Reason, by: String, unlessEqualTo new: String? = nil) throws {
        guard let info = try store.info(name), let current = try store.values([name])[name], current != new else { return }
        try versions.record(info, value: current, reason: reason, by: by)
    }

    /// The expiry date to save with a new value: the one given, else none when the value really changes, since the
    /// stored date was the old value's. Nil keeps what's stored.
    private func expiry(of name: String, with value: String?, given: String?) throws -> String? {
        if let given { return ItemExpiry.normalize(given) }
        guard let value, let current = try store.values([name])[name], current != value else { return nil }
        return ""
    }

    /// Prunes old versions. Never fails a request: history is a safety net, not the record.
    func pruneVersions() {
        guard let existing = try? Set(store.list().map(\.name)) else { return }
        try? versions.prune(existing: existing)
    }

    func history(_ req: Request) throws -> Response {
        guard let name = req.names?.first, req.names?.count == 1 else { return Response(ok: false, error: "history takes one item") }
        return Response(ok: true, versions: try versions.list(item: name))
    }

    private func version(_ req: Request) throws -> Version? {
        guard let id = req.version, let item = id.split(separator: "#").first.map(String.init) else { return nil }
        return try versions.list(item: item).first { $0.id == id }
    }

    /// An earlier value, for showing in the app. Always asks: grants and agent-safe don't cover history.
    func versionValue(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let v = try version(req) else { return Response(ok: false, error: "no such version") }
        let when = v.savedAt.formatted(date: .abbreviated, time: .shortened)
        guard try ask(.readVersion, [v.item], peer, req, "show the value \(v.item) had until \(when), asked by \(Self.who(peer))").allowed else {
            log("version", [v.item], "denied", peer, req)
            return Response(ok: false, denied: [v.item])
        }
        log("version", [v.item], "approved (value from \(when))", peer, req)
        return Response(ok: true, values: [v.id: try versions.value(v.id) ?? ""])
    }

    /// Puts a version back. If the item exists, its current value becomes a version first and only the value changes
    /// (with the expiry date that belongs to it): its settings stay as they are now, so a restore can't quietly undo a later tightening. If it was deleted, it
    /// comes back with the settings it had, which the approval names when they let agents read it.
    func restore(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let v = try version(req), let value = try versions.value(v.id) else { return Response(ok: false, error: "no such version") }
        let exists = try store.info(v.item) != nil
        let when = v.savedAt.formatted(date: .abbreviated, time: .shortened)
        let back = exists ? "restore \(v.item) to its value from \(when)"
                          : "bring back \(v.item), deleted \(when)" + Self.settingChanges(agentSafe: v.agentSafe, kind: v.kind, from: nil)
        let reason = "\(back), asked by \(Self.who(peer))"
        guard try ask(.restore, [v.item], peer, req, reason).allowed else {
            log("restore", [v.item], "denied", peer, req)
            return Response(ok: false, error: "the restore was not approved")
        }
        if exists {
            let expires = try expiry(of: v.item, with: value, given: nil).map { _ in v.expires ?? "" }
            try keepCurrent(v.item, reason: .restored, by: Self.who(peer), unlessEqualTo: value)
            try store.save(name: v.item, value: value, kind: nil, agentSafe: nil, note: nil, usedIn: nil, service: nil, fillSites: nil,
                           username: nil, url: nil, expires: expires)
        } else {
            try store.save(name: v.item, value: value, kind: v.kind, agentSafe: v.agentSafe, note: v.note, usedIn: v.usedIn,
                           service: v.service ?? "", fillSites: v.fillSites ?? [], username: v.username ?? "", url: v.url ?? "",
                           expires: v.expires ?? "")
        }
        log("restore", [v.item], "approved (value from \(when))", peer, req)
        pruneVersions()
        return Response(ok: true)
    }

    /// Deletes every version of the named items.
    func forget(_ req: Request, peer: PeerInfo) throws -> Response {
        let names = Array(Set(req.names ?? [])).sorted()
        guard !names.isEmpty else { return Response(ok: false, error: "no names given") }
        let found = try names.flatMap { try versions.list(item: $0) }
        guard !found.isEmpty else { return Response(ok: true, missing: names) }
        let what = names.count == 1 ? names[0] : Self.count(names)
        guard try ask(.delete, names, peer, req, "forget the earlier values of \(what) for good, asked by \(Self.who(peer))").allowed else {
            log("forget", names, "denied", peer, req)
            return Response(ok: false, error: "forgetting the history was not approved")
        }
        for v in found { try versions.remove(v.id) }
        log("forget", names, "approved (\(found.count) version\(found.count == 1 ? "" : "s"))", peer, req)
        return Response(ok: true)
    }

    // MARK: remote locations

    func link(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let scope = req.names?.first, RemoteLink.isValidScope(scope) else {
            return Response(ok: false, error: "link takes a project/environment, such as acp/production")
        }
        guard let target = req.target else { return Response(ok: false, error: "no target given") }
        if let problem = target.problem { return Response(ok: false, error: problem) }
        if let item = target.tokenItem {
            // The token item is read for pushes only. It must exist, and must not be one of the values the link pushes.
            guard ItemID(item) != nil else { return Response(ok: false, error: "\(item) is not a valid item ID for a token") }
            guard !item.hasPrefix(scope + "/") else { return Response(ok: false, error: "the token item can't be inside \(scope), or it would be pushed with the rest") }
            guard try store.list().contains(where: { $0.name == item }) else { return Response(ok: false, error: "no item \(item) to use as the token; create it first") }
            if let problem = target.nativeProblem { return Response(ok: false, error: problem) }
        } else if nativeOnly {
            return Response(ok: false, error: "this build pushes through each service's API: name an item that holds the access token (token=ITEM)")
        }
        // The same place again is a change to how plain values are sent there, or nothing.
        let variables = target.plainAsVariables == true
        func place(_ t: RemoteTarget) -> RemoteTarget { var t = t; t.plainAsVariables = nil; return t }
        if let existing = try remotes.all().first(where: { $0.scope == scope && place($0.target) == place(target) }) {
            guard (existing.target.plainAsVariables == true) != variables else {
                return Response(ok: false, error: "\(scope) is already linked to \(target.label)")
            }
            return try changeVariables(existing, to: variables, peer: peer, req)
        }
        guard try ask(.link, [scope], peer, req, "link \(scope) to \(target.approvalLabel)\(target.tokenItem.map { " using the token in \($0)" } ?? ""), asked by \(Self.who(peer))", targets: [target.approvalLabel + (target.tokenItem.map { " (token: \($0))" } ?? "")]).allowed else {
            log("link", [scope], "denied", peer, req)
            return Response(ok: false, error: "the link was not approved")
        }
        let link = RemoteLink(scope: scope, target: target)
        try remotes.save(link)
        log("link", [scope], "approved (\(target.label))", peer, req)
        return Response(ok: true, links: [link])
    }

    /// Removing a link takes nothing away from you, so it doesn't ask.
    func unlink(_ req: Request, peer: PeerInfo) throws -> Response {
        guard let id = req.names?.first else { return Response(ok: false, error: "unlink takes a link id") }
        guard let link = try remotes.all().first(where: { $0.id == id }) else { return Response(ok: true, missing: [id]) }
        try remotes.remove(id)
        log("unlink", [link.scope], "unlinked \(link.target.label)", peer, req)
        return Response(ok: true)
    }

    /// Switches a link between sending plain values as GitHub variables and as secrets. Copies already there stay; status
    /// reports them. Plain values count as not pushed until they're sent the new way.
    private func changeVariables(_ link: RemoteLink, to variables: Bool, peer: PeerInfo, _ req: Request) throws -> Response {
        var link = link
        link.target.plainAsVariables = variables ? true : nil
        let how = variables ? "send plain values as variables" : "send plain values as secrets"
        var request = approvalRequest(.link, [link.scope], peer, req, "\(how) from \(link.scope) to \(link.target.label), asked by \(Self.who(peer))")
        request.targets = [link.target.approvalLabel]
        request.effect = variables ? RemoteTarget.variablesNote : "Variables already on GitHub stay there, and Pistachio stops checking them."
        guard try decide(request).allowed else {
            log("link", [link.scope], "denied", peer, req)
            return Response(ok: false, error: "the change was not approved")
        }
        for e in try pushEntries(link.scope) where !e.secret { link.pushed[e.key] = nil }
        try remotes.save(link)
        log("link", [link.scope], "approved (\(link.target.label): \(how))", peer, req)
        return Response(ok: true, links: [link])
    }

    /// When an item's current value was set: its newest version is the value it replaced.
    func valueChangedAt(_ item: String) -> Date? { try? versions.list(item: item).first?.savedAt }

    /// How a link reaches its service: nil for the service's command-line tool, or the token item whose value
    /// authorizes requests to its API (with what stops it from working, if anything).
    struct NativeRoute {
        var item: String
        var problem: String?
    }

    func nativeRoute(_ link: RemoteLink) -> NativeRoute? {
        if let item = link.target.tokenItem { return NativeRoute(item: item, problem: link.target.nativeProblem) }
        if link.target.service.needsToken { return NativeRoute(item: "", problem: link.target.problem) }
        if nativeOnly { return NativeRoute(item: "", problem: "this build pushes through the service's API: link it again with a token item (token=ITEM)") }
        return nil
    }

    /// One variable an environment sends to its links: an item (wherever it lives) under the variable's name, or a plain
    /// setting. `key` is what a link records the push under: the item's ID, or `project/environment/NAME` for a setting.
    struct PushEntry {
        var name: String
        var item: String?
        var literal: String?
        var secret: Bool
        var unconfirmed: Bool
        var key: String
    }

    /// What `scope` sends to its links. With a record: each of its variables, shared items and plain settings included,
    /// plus, until `env migrate` has checked it, the environment's own items the record doesn't name yet. Without one:
    /// the environment's own items, as before records.
    func pushEntries(_ scope: String) throws -> [PushEntry] {
        let all = try store.list()
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
        let own = all.filter { $0.name.hasPrefix(scope + "/") }
        func item(_ i: SecretInfo, as name: String, unconfirmed: Bool = false) -> PushEntry {
            PushEntry(name: name, item: i.name, literal: nil, secret: i.kind.isSecret, unconfirmed: unconfirmed, key: i.name)
        }
        guard let record = try records.environments().first(where: { $0.scope == scope }) else {
            return own.map { item($0, as: $0.ref.name) }
        }
        var out: [PushEntry] = record.variables.keys.sorted().map { name in
            let unconfirmed = record.inferred.contains(name)
            switch record.variables[name]! {
            case .credential(let id):
                return byID[id].map { item($0, as: name, unconfirmed: unconfirmed) }
                    ?? PushEntry(name: name, item: id, literal: nil, secret: true, unconfirmed: unconfirmed, key: id)
            case .literal(let v):
                return PushEntry(name: name, item: nil, literal: v, secret: false, unconfirmed: unconfirmed, key: "\(scope)/\(name)")
            }
        }
        if !record.legacyChecked {
            out += own.filter { record.variables[$0.ref.name] == nil }.map { item($0, as: $0.ref.name) }
        }
        return out
    }

    /// What a link's service holds, or why it couldn't be read: names, and for a GitHub link that uses variables, whether
    /// each is a secret or a variable. Such a link is asked for both, since a value sent the other way before is still there.
    private func copiesThere(_ link: RemoteLink) throws -> (copies: Set<RemoteCopy>, error: String?) {
        var out = Set<RemoteCopy>()
        for variables in link.target.plainAsVariables == true ? [false, true] : [false] {
            let there = try namesThere(link, variables: variables)
            if let error = there.error { return ([], error) }
            out.formUnion(there.names.map { RemoteCopy(name: link.target.canonical($0), variable: variables) })
        }
        return (out, nil)
    }

    /// Reads names only: with a token item, the token is read for the request, and nothing the service returns is kept
    /// except names.
    private func namesThere(_ link: RemoteLink, variables: Bool) throws -> (names: [String], error: String?) {
        if let route = nativeRoute(link) {
            if let problem = route.problem { return ([], problem) }
            guard let token = try store.values([route.item])[route.item] else { return ([], NativeRemoteError.badToken.message) }
            do { return (try native.names(link.target, token: token, variables: variables), nil) } catch {
                return ([], Self.redact((error as? NativeRemoteError ?? .network).message, [token]))
            }
        }
        let r = runner.run(link.target.listCommand(variables: variables), timeout: 60)
        if r.status == 0, let names = link.target.names(fromListOutput: r.stdout) { return (names, nil) }
        // A list command's output can hold values (Railway's does), so its error never quotes standard output.
        return ([], r.status == 0 ? "\(link.target.service.tool): its list output wasn't in the expected form"
                    : Self.toolError(r, link.target, quotingOutput: false))
    }

    /// How a link's service stands against what its environment sends.
    private struct RemoteComparison {
        var missing: [String]
        /// There, and sent by neither this environment nor another linked to the same place.
        var extra: [String]
        /// Of `extra`, what this environment pushed there before.
        var removable: [String]
        /// There, and sent by another environment linked to the same place.
        var elsewhere: [String]
        /// There as what this environment sends it as, secret or variable, with a copy as the other that nothing sends.
        var misplaced: [String]
        /// What removing each name in `extra` or `misplaced` deletes.
        var copies: [String: [RemoteCopy]]
    }

    /// Where each entry is held once sent.
    private func copies(_ entries: [PushEntry], at t: RemoteTarget) -> Set<RemoteCopy> {
        Set(entries.map { RemoteCopy(name: t.canonical($0.name), variable: t.sendsAsVariable(secret: $0.secret)) })
    }

    private func compare(_ link: RemoteLink, _ entries: [PushEntry], there held: Set<RemoteCopy>, links: [RemoteLink]) throws -> RemoteComparison {
        let t = link.target
        let sent = copies(entries, at: t), sentNames = Set(sent.map(\.name))
        var others = Set<RemoteCopy>()
        for other in links where other.id != link.id && other.target.mayBeSamePlace(as: t) {
            others.formUnion(copies(try pushEntries(other.scope), at: other.target))
        }
        // Railway lists its own variables with yours. Vercel doesn't, so one of its names there was set by someone.
        let unsent = held.subtracting(sent).filter { t.service != .railway || !t.isProvided($0.name) }
        // A push is recorded under the item's ID. This environment's own items were sent under the ID's last part; a key
        // still being sent went under another name, and a shared item's name there isn't recorded, so neither is claimed.
        let sending = Set(entries.map(\.key)), prefix = link.scope + "/"
        let pushed = Set(link.pushed.keys.filter { $0.hasPrefix(prefix) && !sending.contains($0) }.map { t.canonical(String($0.dropFirst(prefix.count))) })
        // A copy sent the other way before may be the only one until a push, so it isn't offered before then.
        let replaced = Set(held.intersection(sent).map(\.name))
        let stray = Dictionary(grouping: unsent.subtracting(others).filter { !sentNames.contains($0.name) || replaced.contains($0.name) }, by: \.name)
            .mapValues { $0.sorted { !$0.variable && $1.variable } }
        let extra = Set(stray.keys).subtracting(sentNames)
        // With no items at all here, they may just not have synced yet, so nothing is offered without being named.
        return RemoteComparison(missing: entries.filter { held.isDisjoint(with: copies([$0], at: t)) && !t.isProvided($0.name) }.map(\.name).sorted(), extra: extra.sorted(),
                                // Held both ways, only one copy can be from here, and which isn't recorded.
                                removable: entries.isEmpty ? [] : extra.intersection(pushed).filter { t.accepts($0) && stray[$0]?.count == 1 }.sorted(),
                                elsewhere: unsent.intersection(others).map(\.name).sorted(),
                                misplaced: Set(stray.keys).intersection(sentNames).sorted(), copies: stray)
    }

    func remoteStatus(_ req: Request) throws -> Response {
        guard let scope = req.names?.first, RemoteLink.isValidScope(scope) else { return Response(ok: false, error: "status takes a project/environment") }
        let entries = try pushEntries(scope)
        let links = try remotes.all()
        var out: [RemoteStatus] = []
        for link in links where link.scope == scope {
            let stale = entries.filter { e in e.item.map { link.state(of: $0, valueChangedAt: valueChangedAt($0)) == .outOfDate } ?? false }
                .map(\.name).sorted()
            if !link.target.canList {
                // Nothing to ask: what's there is what Latchkey pushed, by its own record.
                let never = entries.filter { link.pushed[$0.key] == nil }.map(\.name).sorted()
                out.append(RemoteStatus(link: link.id, label: link.target.label, missing: never, outOfDate: stale))
                continue
            }
            let there = try copiesThere(link)
            if let error = there.error {
                out.append(RemoteStatus(link: link.id, label: link.target.label, error: error, outOfDate: stale))
                continue
            }
            let c = try compare(link, entries, there: there.copies, links: links)
            out.append(RemoteStatus(link: link.id, label: link.target.label, missing: c.missing, extra: c.extra, removable: c.removable,
                                    misplaced: c.misplaced.isEmpty ? nil : c.misplaced, outOfDate: stale))
        }
        return Response(ok: true, remoteStatus: out)
    }

    /// Deletes variables at one link's service that this environment no longer sends: the ones named, or else the ones
    /// it pushed there before. The service is asked what it holds on every pass, so what's approved is what's there.
    /// Like a push, it always asks, no grant covers it, production needs its own confirmation, and only the app does it.
    func removeRemote(_ req: Request, peer: PeerInfo) throws -> Response {
        guard allowsPush else { return Response(ok: false, error: "removals run in the Pistachio app, where production can be confirmed; open it and try again") }
        guard let scope = req.names?.first, RemoteLink.isValidScope(scope) else { return Response(ok: false, error: "push-remove takes a project/environment") }
        let links = try remotes.all()
        guard let id = req.link, var link = links.first(where: { $0.id == id && $0.scope == scope }) else {
            return Response(ok: false, error: "no such link for \(scope)")
        }
        let target = link.target
        func refuse(_ why: String) -> Response { Response(ok: false, error: "\(target.label): \(why); nothing was removed") }
        // A link synced from another Mac is only checked where it was made, so it's checked again before it's used.
        if let problem = target.problem ?? nativeRoute(link)?.problem { return refuse(problem) }
        guard target.canList else { return refuse("it can't list what it holds, so remove it on the host") }
        let route = nativeRoute(link)
        if let route, try !store.list().contains(where: { $0.name == route.item }) {
            return refuse("the token item \(route.item) doesn't exist; create it, or link again with another item")
        }
        let there = try copiesThere(link)
        if let error = there.error { return refuse("couldn't check what's there (\(error))") }
        let entries = try pushEntries(scope)
        let c = try compare(link, entries, there: there.copies, links: links)
        let names: [String]
        if let only = req.only {
            names = Array(Set(only.map(target.canonical))).sorted()
            let sent = Set(entries.map { target.canonical($0.name) })
            for n in names where c.copies[n] == nil || !target.accepts(n) {
                let waiting = sent.contains(n) && there.copies.contains { $0.name == n } && c.missing.contains { target.canonical($0) == n }
                return refuse(waiting ? "\(n) is there only the old way; push it first"
                              : sent.contains(n) ? "\(n) is still in \(scope); remove it there first"
                              : c.elsewhere.contains(n) ? "another environment linked there sends \(n)"
                              : !target.accepts(n) || (target.service == .railway && target.isProvided(n)) ? "\(n.debugDescription) can't be removed from here" : "\(n) isn't there")
            }
        } else { names = c.removable }
        guard !names.isEmpty else { return refuse(c.extra.isEmpty ? "nothing is left over there" : "nothing there is known to be from \(scope); name what to remove") }

        let label = target.approvalLabel + (route.map { " (token: \($0.item))" } ?? "")
        var request = approvalRequest(.removeRemote, names, peer, req, "remove \(names.joined(separator: ", ")) from \(label), asked by \(Self.who(peer))")
        request.targets = [label]
        request.production = target.isProduction
        let jobs = names.flatMap { c.copies[$0] ?? [] }
        if target.plainAsVariables == true {
            let parts = [("Secrets", false), ("Variables", true)].compactMap { label, variable -> String? in
                let n = jobs.filter { $0.variable == variable }.map(\.name)
                return n.isEmpty ? nil : "\(label) removed: \(n.joined(separator: ", "))."
            }
            request.effect = (parts + [target.removalEffect]).joined(separator: " ")
        } else { request.effect = target.removalEffect }
        let logged = names.map { "\(scope)/\($0)" }
        guard try decide(request).allowed else {
            log("push-remove", logged, "denied", peer, req)
            return Response(ok: false, error: "the removal was not approved")
        }

        var failures: [String: String] = [:]
        if let route {
            let token = try store.values([route.item])[route.item] ?? ""
            for variables in [false, true] {
                let batch = jobs.filter { $0.variable == variables }.map(\.name)
                if batch.isEmpty { continue }
                for (name, result) in zip(batch, native.remove(target, token: token, names: batch, variables: variables)) {
                    if case .failure(let e) = result { failures[name] = Self.redact(e.message, [token]) }
                }
            }
        } else {
            for job in jobs {
                guard let command = target.removeCommand(job.name, variable: job.variable) else { failures[job.name] = "can't be removed from here"; continue }
                let r = runner.run(command, timeout: 120)
                if r.status != 0 { failures[job.name] = Self.toolError(r, target, quotingOutput: false) }
            }
        }
        let errors = names.map { failures[$0] }
        let gone = Set(zip(names, errors).filter { $0.1 == nil }.map(\.0)), sending = Set(entries.map(\.key))
        for key in link.pushed.keys where key.hasPrefix(scope + "/") && !sending.contains(key) {
            if gone.contains(target.canonical(String(key.dropFirst(scope.count + 1)))) { link.pushed[key] = nil }
        }
        try remotes.save(link)
        let failed = names.count - gone.count
        log("push-remove", logged, "approved (\(target.label)\(route.map { ", token \($0.item)" } ?? ""): \(gone.count) removed\(failed > 0 ? ", \(failed) failed" : ""))", peer, req)
        return Response(ok: failed == 0, error: failed == 0 ? nil : "some variables weren't removed",
                        pushResults: zip(logged, errors).map { PushResult(link: link.id, item: $0, ok: $1 == nil, error: $1) })
    }

    /// Saves variables that are at one link's service and that this environment doesn't have. Never overwrites an item,
    /// and nothing changes at the service. Values go from the service to the keychain inside the app; the caller gets
    /// names, kinds and why others were left. Like a push, it always asks, no grant covers it, production needs its own
    /// confirmation, and only the app does it. A dry run answers without asking, as `remoteStatus` does.
    func pull(_ req: Request, peer: PeerInfo) throws -> Response {
        let dryRun = req.dryRun == true
        guard dryRun || allowsPush else { return Response(ok: false, error: "values are brought in by the Pistachio app, where production can be confirmed; open it and try again") }
        guard let scope = req.names?.first, RemoteLink.isValidScope(scope) else { return Response(ok: false, error: "pull takes a project/environment") }
        guard let id = req.link, let link = try remotes.all().first(where: { $0.id == id && $0.scope == scope }) else {
            return Response(ok: false, error: "no such link for \(scope)")
        }
        let target = link.target, route = nativeRoute(link)
        func refuse(_ why: String) -> Response { Response(ok: false, error: "\(target.label): \(why); nothing was saved") }
        guard target.canPull else { return refuse("values can only be brought in from Railway and Vercel") }
        if let problem = target.problem ?? route?.problem { return refuse(problem) }
        let infos = try store.list()
        if let route, !infos.contains(where: { $0.name == route.item }) {
            return refuse("the token item \(route.item) doesn't exist; create it, or link again with another item")
        }
        let have = Set(try pushEntries(scope).map(\.name)).union(infos.filter { $0.name.hasPrefix(scope + "/") }.map(\.ref.name))
        func isName(_ n: String) -> Bool { target.accepts(n) && ItemID.isValidPart(n) }
        func wanted(_ n: String) -> Bool { isName(n) && !target.isProvided(n) && !have.contains(n) && req.only?.contains(n) != false }
        let there: RemoteValues
        let token = try route.map { try store.values([$0.item])[$0.item] ?? "" }
        do {
            there = try token.map { try native.values(target, token: $0, wanted: wanted) } ?? NativeRemote.values(target, runner: runner, wanted: wanted)
        } catch let e as NativeRemoteError { return refuse(Self.redact(e.message, token.map { [$0] } ?? [])) }

        var saving: [ImportItem] = [], skipped: [String] = [], ignored: [String: String] = [:]
        for name in there.names.sorted() {
            if let why = there.unreadable[name] { ignored[name] = why; continue }
            // The name is the service's text until it's checked, so an odd one is only ever shown quoted.
            guard isName(name) else { ignored[String(name.debugDescription.prefix(80))] = "not a name Pistachio can hold"; continue }
            if target.isProvided(name) { ignored[name] = "\(target.service.label) sets this itself"; continue }
            if have.contains(name) { skipped.append(name); continue }
            guard let value = there.values[name] else { continue }   // outside `only`, so it wasn't read
            if value.isEmpty { ignored[name] = "empty"; continue }
            if value.contains("${{") { ignored[name] = target.service == .railway ? "a reference Railway fills in" : "a Railway reference, which only Railway fills in"; continue }
            let cls = EnvImport.classify(key: name, value: value)
            if cls == .reference { ignored[name] = "holds a pistachio:// reference"; continue }
            saving.append(ImportItem(name: "\(scope)/\(name)", value: value, kind: cls == .secret ? EnvImport.guessKind(name, value) ?? .token : .value,
                                     agentSafe: false, note: "brought in from \(target.label)", service: Services.guess(key: name, value: value)))
        }
        if let only = req.only {
            let wanted = Set(only), offered = Set(saving.map { ItemID($0.name)?.name ?? $0.name })
            if let n = wanted.subtracting(offered).sorted().first {
                return refuse(have.contains(n) ? "\(n) is already in \(scope)" : ignored[n].map { "\(n) isn't brought in (\($0))" } ?? "\(n.debugDescription) isn't there")
            }
            saving.removeAll { !wanted.contains(ItemID($0.name)?.name ?? $0.name) }
        }
        func answer(_ saved: [ImportItem], error: String? = nil) -> Response {
            var r = Response(ok: error == nil, error: error, added: saved.map(\.name), skipped: skipped)
            r.secrets = saved.map { SecretInfo(name: $0.name, kind: $0.kind ?? .token, agentSafe: false, note: $0.note ?? "", updatedAt: Date(), service: $0.service) }
            r.ignored = ignored
            return r
        }
        if dryRun || saving.isEmpty { return answer(saving) }

        let names = saving.map(\.name), plain = saving.filter { $0.kind == .value }.map(\.name)
        let label = target.approvalLabel + (route.map { " (token: \($0.item))" } ?? "")
        var what = "add \(Self.count(names)) from \(label)"
        if !plain.isEmpty { what += " and save \(Self.count(plain)) as plain values (not masked, pushed as plain text)" }
        var request = approvalRequest(.pull, names, peer, req, "\(what), asked by \(Self.who(peer))")
        request.targets = [label]
        request.production = target.isProduction
        request.effect = "Nothing changes at \(target.service.label), and items you already have stay as they are."
        guard try decide(request).allowed else {
            log("pull", names, "denied", peer, req)
            return Response(ok: false, error: "bringing the values in was not approved")
        }
        var done: [ImportItem] = [], failure: String?
        for i in saving {
            do {
                try store.save(name: i.name, value: i.value, kind: i.kind, agentSafe: i.agentSafe, note: i.note, usedIn: nil,
                               service: i.service, fillSites: nil, username: nil, url: nil, expires: nil)
                done.append(i)
            } catch { failure = "saved \(done.count) of \(saving.count), then \(i.name) failed: \(error)"; break }
        }
        log("pull", done.map(\.name), "approved (\(target.label)\(route.map { ", token \($0.item)" } ?? "")\(failure == nil ? "" : ", stopped early"))", peer, req)
        try addToOwnEnvironment(done.map(\.name))
        return answer(done, error: failure)
    }

    /// Sends an environment's values to its links with the services' own tools. Always asks, every time: no
    /// grant covers a push, production needs its own confirmation, and only the app does it.
    func push(_ req: Request, peer: PeerInfo) throws -> Response {
        guard allowsPush else { return Response(ok: false, error: "pushes run in the Pistachio app, where production can be confirmed; open it and try again") }
        guard let scope = req.names?.first, RemoteLink.isValidScope(scope) else { return Response(ok: false, error: "push takes a project/environment") }
        let links = try remotes.all().filter { $0.scope == scope && (req.link == nil || $0.id == req.link) }
        guard !links.isEmpty else { return Response(ok: false, error: req.link == nil ? "\(scope) isn't linked anywhere" : "no such link for \(scope)") }
        var entries = try pushEntries(scope)
        if let only = req.only { entries = entries.filter { e in only.contains(e.key) || only.contains(e.name) || e.item.map(only.contains) == true } }
        // Unconfirmed variables (found through old file locations) aren't sent until someone confirms them.
        let held = entries.filter(\.unconfirmed)
        entries = entries.filter { !$0.unconfirmed }
        guard !entries.isEmpty else {
            return Response(ok: false, error: held.isEmpty ? "nothing to push in \(scope)"
                            : "\(scope) has only unconfirmed variables: \(held.map(\.name).joined(separator: ", ")) (pst env confirm \(scope))")
        }
        // A link synced from another Mac is only checked where it was made, so each is checked again before it's used.
        for link in links { if let problem = link.target.problem { return Response(ok: false, error: "\(link.target.label): \(problem); nothing was pushed") } }
        // Names reach each service's tool as arguments or `NAME=value` lines; a record synced from elsewhere is only
        // checked when written there, so every route checks the names it sends (the API route also does in NativeRemote).
        for link in links {
            if let bad = entries.first(where: { !link.target.accepts($0.name) }) {
                let rule = link.target.service == .ssh ? "a credential name (ADAPTER.ACCOUNT)" : "a valid variable name"
                return Response(ok: false, error: "\(scope) has a variable named \(bad.name.debugDescription), which isn't \(rule) for \(link.target.label); nothing was pushed")
            }
        }

        // Links that push through an API say which item holds their token, and it has to exist before anyone is asked.
        for link in links { if let problem = nativeRoute(link)?.problem { return Response(ok: false, error: "\(link.target.label): \(problem)") } }
        let tokenItems = Array(Set(links.compactMap { nativeRoute($0)?.item })).sorted()
        let known = Set(try store.list().map(\.name))
        if let missing = tokenItems.first(where: { !known.contains($0) }) {
            return Response(ok: false, error: "the token item \(missing) doesn't exist; create it, or link again with another item")
        }
        let labels = links.map { link in link.target.approvalLabel + (nativeRoute(link).map { " (token: \($0.item))" } ?? "") }
        let names = entries.map(\.key)
        var request = approvalRequest(.push, names, peer, req,
                                      "push \(Self.count(names.map { ItemID($0)?.name ?? $0 })) to \(labels.joined(separator: ", ")), asked by \(Self.who(peer))")
        request.targets = labels
        request.production = links.contains { $0.target.isProduction }
        let readable = links.contains { $0.target.plainAsVariables == true } ? entries.filter { !$0.secret }.map(\.name).sorted() : []
        var notes = readable.isEmpty ? [] : ["Sent to GitHub as variables: \(readable.joined(separator: ", ")). \(RemoteTarget.variablesNote)"]
        if links.contains(where: { $0.target.service == .cloudflare }) { notes.append("Cloudflare adds a new version of the Worker, made from its latest upload.") }
        if links.contains(where: { $0.target.service == .netlify }) { notes.append("A secret that's new to Netlify is marked secret there; a variable already there keeps its own setting.") }
        if links.contains(where: { $0.target.service == .gitlab }) { notes.append("GitLab masks secrets in job logs. One that's already there stays readable in the project's settings; a new one is hidden.") }
        if !notes.isEmpty { request.effect = (notes + ["Nothing is deployed; new values apply on the next run or deploy."]).joined(separator: " ") }
        guard try decide(request).allowed else {
            log("push", names, "denied", peer, req)
            return Response(ok: false, error: "the push was not approved")
        }

        let stored = try store.values(entries.compactMap(\.item))
        let tokens = try store.values(tokenItems)
        var values: [String: String] = [:]
        for e in entries { values[e.key] = e.item.flatMap { stored[$0] } ?? e.literal }
        var results: [PushResult] = []
        for var link in links {
            var batch: [(name: String, value: String, secret: Bool)] = []
            var ids: [String] = []
            for e in held {
                results.append(PushResult(link: link.id, item: e.key, ok: false, error: "not sent: unconfirmed in the environment's record (pst env confirm \(scope) \(e.name))"))
            }
            for e in entries {
                guard let value = values[e.key] else { results.append(PushResult(link: link.id, item: e.key, ok: false, error: "no value")); continue }
                if let why = link.target.refusal(e.name, value: value) {
                    results.append(PushResult(link: link.id, item: e.key, ok: false, error: why))
                    continue
                }
                if link.target.service == .fly && nativeRoute(link) == nil && value.contains("\n") {
                    results.append(PushResult(link: link.id, item: e.key, ok: false, error: "Fly secrets import takes one line per value"))
                    continue
                }
                if link.target.service == .ssh && (value.isEmpty || value.utf8.count + 1 > RemoteTarget.sshValueLimit) {
                    results.append(PushResult(link: link.id, item: e.key, ok: false,
                                              error: value.isEmpty ? "an empty value isn't sent" : "longer than the script reads (64 KiB)"))
                    continue
                }
                if link.target.service == .cloudflare && value.utf8.count > RemoteTarget.workerValueLimit {
                    results.append(PushResult(link: link.id, item: e.key, ok: false, error: "longer than a Worker variable can be (5 KB)"))
                    continue
                }
                if link.target.service == .gitlab && e.secret && !RemoteTarget.gitlabCanMask(value) {
                    results.append(PushResult(link: link.id, item: e.key, ok: false, error: "not sent: GitLab can't mask it in job logs (a secret has to be one line with no spaces, at least 8 characters)"))
                    continue
                }
                if link.target.service == .netlify && value.unicodeScalars.count > RemoteTarget.netlifyValueLimit {
                    results.append(PushResult(link: link.id, item: e.key, ok: false, error: "longer than a Netlify variable can be (5,000 characters)"))
                    continue
                }
                batch.append((e.name, value, e.secret))
                ids.append(e.key)
            }
            if let route = nativeRoute(link) {
                let secrets = ids.compactMap { values[$0] }
                let outcomes: [Result<Void, NativeRemoteError>]
                if let token = tokens[route.item] { outcomes = native.push(link.target, token: token, values: batch) }
                else { outcomes = ids.map { _ in .failure(.badToken) } }
                for (id, outcome) in zip(ids, outcomes) {
                    switch outcome {
                    case .success:
                        link.pushed[id] = Date()
                        results.append(PushResult(link: link.id, item: id, ok: true))
                    case .failure(let e):
                        results.append(PushResult(link: link.id, item: id, ok: false, error: Self.redact(e.message, secrets + [tokens[route.item] ?? ""])))
                    }
                }
            } else {
                let commands = link.target.pushCommands(batch)
                // One command per item, except Fly, where one command carries them all.
                let groups: [[String]] = commands.count == ids.count ? ids.map { [$0] } : [ids]
                let nameOf = Dictionary(entries.map { ($0.key, $0.name) }, uniquingKeysWith: { a, _ in a })
                for (command, group) in zip(commands, groups) {
                    let r = runner.run(command, timeout: 120)
                    let secrets = group.compactMap { values[$0] }
                    let confirmed = link.target.confirms(r.stdout, storing: group.compactMap { nameOf[$0] })
                    for id in group {
                        if r.status == 0 && !confirmed {
                            results.append(PushResult(link: link.id, item: id, ok: false,
                                                      error: "\(link.target.service.tool): \(link.target.host ?? "the host") didn't confirm storing it"))
                        } else if r.status == 0 {
                            link.pushed[id] = Date()
                            results.append(PushResult(link: link.id, item: id, ok: true))
                        } else {
                            results.append(PushResult(link: link.id, item: id, ok: false, error: Self.redact(Self.toolError(r, link.target), secrets)))
                        }
                    }
                }
            }
            try remotes.save(link)
            let ok = results.filter { $0.link == link.id && $0.ok }.count, failed = results.filter { $0.link == link.id && !$0.ok }.count
            log("push", ids, "approved (\(link.target.label)\(nativeRoute(link).map { ", token \($0.item)" } ?? ""): \(ok) pushed\(failed > 0 ? ", \(failed) failed" : ""))", peer, req)
        }
        let anyFailed = results.contains { !$0.ok }
        return Response(ok: !anyFailed, error: anyFailed ? "some values didn't reach their target" : nil, pushResults: results)
    }

    /// A tool's complaint, shortened, or why it couldn't run.
    static func toolError(_ r: (status: Int32, stdout: String, stderr: String), _ target: RemoteTarget,
                          quotingOutput: Bool = true) -> String {
        if r.status == 127 { return r.stderr }
        let text = (r.stderr.isEmpty && quotingOutput ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let line = text.split(separator: "\n").last.map(String.init) ?? "exit status \(r.status)"
        return "\(target.service.tool): \(line.prefix(300))"
    }

    /// Belt and braces: no value appears in an error message, even if a tool echoed it.
    static func redact(_ text: String, _ secrets: [String]) -> String {
        secrets.filter { $0.count >= 4 }.reduce(text) { $0.replacingOccurrences(of: $1, with: "<value>") }
    }

    static let unsavedUse = "couldn't save a grant's use to the keychain, so nothing was released; unlock the keychain and try again"

    /// Taking access away never needs approval.
    func revoke(_ req: Request, peer: PeerInfo) -> Response {
        guard let id = req.names?.first else { return Response(ok: false, error: "revoke takes a grant id or all") }
        let gone = grants.all().filter { id == "all" || $0.id == id }
        let n = grants.revoke(id)
        guard n > 0 else { return Response(ok: true, missing: [id]) }
        log("revoke", Array(Set(gone.flatMap(\.names))).sorted(), "revoked \(n) grant\(n == 1 ? "" : "s")", peer, req)
        // Ended for now, but not stored: say so rather than report a revoke that a restart would undo.
        if grants.saveFailed {
            return Response(ok: false, error: "revoked \(n) grant\(n == 1 ? "" : "s") until Pistachio restarts, but couldn't save that to the keychain; revoke again after unlocking it")
        }
        return Response(ok: true, info: ["revoked": String(n)])
    }

    private func ask(_ action: ApprovalRequest.Action, _ names: [String], _ peer: PeerInfo, _ req: Request,
                     _ reason: String, duration: TimeInterval? = nil, folder: String? = nil, targets: [String] = [],
                     offersGrant: Bool = false) throws -> ApprovalDecision {
        var request = approvalRequest(action, names, peer, req, reason, duration: duration, folder: folder)
        request.targets = targets
        request.offersGrant = offersGrant
        return try decide(request)
    }

    // MARK: approval outside the lock

    /// What a first pass recorded: the question it would ask, and the log lines it wrote before asking, held back
    /// because the second pass writes them again.
    private struct FirstPass {
        var asked: ApprovalRequest?
        var held: [() -> Void] = []
    }

    /// What was approved, the digest of each item's value when it was shown, and the decision.
    private struct Answer {
        let request: ApprovalRequest
        let seen: [String: Data]
        let decision: ApprovalDecision
        var used = false
        /// The second pass asked something else, or an item changed: ask again.
        var stale = false
    }

    /// Stops a pass at its question; `run` turns it into a response that `handle` sets aside.
    private struct Interrupted: Error {}

    /// The answer to a request's question. In a first pass it records the question and stops; in a second pass it
    /// gives the decision made outside the lock, if that still answers what's asked.
    private func decide(_ request: ApprovalRequest) throws -> ApprovalDecision {
        if firstPass != nil {
            firstPass?.asked = request
            throw Interrupted()
        }
        if var given = answer, !given.used {
            given.used = true
            let now = digests(request.names)
            if Self.covers(given.request, request), request.names.allSatisfy({ now[$0] == given.seen[$0] }) {
                answer = given
                return given.decision
            }
            given.stale = true
            answer = given
            throw Interrupted()
        }
        // A second question in the same request (none asks one today) is asked here, under the lock.
        return approver.approve(request)
    }

    /// Whether approving `approved` answers `asked`: the same question, or for releasing values the same question
    /// about fewer of the same items, as when a grant made from an approval in the same group now covers the rest.
    static func covers(_ approved: ApprovalRequest, _ asked: ApprovalRequest) -> Bool {
        if approved == asked { return true }
        guard approved.action == .read, asked.action == .read, Set(asked.names).isSubset(of: approved.names) else { return false }
        var a = approved, b = asked
        (a.names, b.names, a.reason, b.reason, a.what, b.what) = ([], [], "", "", nil, nil)
        return a == b
    }

    /// A digest of each named item's value, kept in memory only to notice a change while an approval waits.
    private func digests(_ names: [String]) -> [String: Data] {
        ((try? store.values(names)) ?? [:]).mapValues { Data(SHA256.hash(data: Data($0.utf8))) }
    }

    /// What the approval panel shows. Everything about the caller comes from the kernel: its folder, its command
    /// line, its parents, and whether it's Latchkey's own signed tool. Nothing the request says about itself is
    /// shown, except `folder` for a grant, which is what's being granted.
    private func approvalRequest(_ action: ApprovalRequest.Action, _ names: [String], _ peer: PeerInfo, _ req: Request,
                                 _ reason: String, duration: TimeInterval? = nil, folder: String? = nil) -> ApprovalRequest {
        let place = folder ?? peer.cwd
        var request = ApprovalRequest(action: action, names: names, chain: peer.chain,
                                      folder: place.isEmpty ? "" : Grant.normalize(place),
                                      command: peer.redactedCommandLine.isEmpty ? nil : peer.redactedCommandLine, duration: duration, reason: reason)
        request.fromApp = peer.pid == getpid()
        request.sessionName = peer.sessionProcess?.name
        request.runCommand = peer.runCommand
        // Strip exactly the "asked by" clause this broker appended, so caller text inside the reason can't cut it short.
        for suffix in [", asked by \(Self.describe(peer, req))", ", asked by \(Self.who(peer))"] where reason.hasSuffix(suffix) {
            request.what = String(reason.dropLast(suffix.count))
            break
        }
        // A caller the kernel can't identify (it exited, or its details couldn't be read) is not Latchkey's own tool:
        // name it as unidentified so the warning shows and its requests are never grouped with others.
        request.program = request.fromApp || peer.isPistachioTool ? nil
            : peer.path.isEmpty ? Self.unidentifiedProgram : peer.path
        if peer.isWebExtension {
            request.fromSafari = peer.isSafariExtension
            request.browserName = peer.nativeBrowser
            request.page = req.page
            request.program = nil
            request.folder = ""
            request.command = nil
        }
        if peer.isSSHForward {
            request.overSSH = true
            request.remote = req.remote
            request.program = nil
            request.sessionName = nil
        }
        request.byAgent = req.origin == "mcp"
        if !peer.isSSHForward, !peer.isWebExtension, !peer.path.isEmpty, !peer.ancestors.isEmpty {
            request.caller = peer.ancestors.map { "\($0.pid)@\($0.started)" }.joined(separator: " ")
        }
        return request
    }


    /// A grant entry that reaches a production environment: `project/*` (every environment) or an item or
    /// environment pattern whose environment is production. Shared items don't say, so they don't count.
    static func reachesProduction(_ entry: String) -> Bool {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 2: return true
        case 3: return Environments.isProduction(String(parts[1]))
        default: return false
        }
    }

    /// "zsh › claude" or "the Pistachio app".
    static let unidentifiedProgram = "an unidentified program (it exited or couldn't be read before Pistachio checked it)"

    static func who(_ peer: PeerInfo) -> String {
        let w = peer.chain.prefix(3).joined(separator: " › ")
        return w.isEmpty ? "a process" : w
    }

    /// "3 items (A, B, C)", shortened past a handful so the system sheet stays readable.
    /// Items as the system authentication sheet can show them, which cuts long text off: a few names from one
    /// place ("DATABASE_URL and STRIPE_KEY from shop/development"), or a count by place ("17 items from
    /// acp-gateway/development", "5 items from shop/development and shop/preview"). The approval panel lists them all.
    static func count(_ names: [String]) -> String {
        var places: [String] = []
        var byPlace: [String: [String]] = [:]
        for n in names {
            let id = ItemID(n)
            let place = id.map { $0.isShared ? "shared" : "\($0.project)/\($0.environment)" } ?? "shared"
            if byPlace[place] == nil { places.append(place) }
            byPlace[place, default: []].append(id?.name ?? n)
        }
        func items(_ k: Int) -> String { "\(k) item\(k == 1 ? "" : "s")" }
        func from(_ place: String) -> String { place == "shared" ? "shared" : "from \(place)" }
        if places.count == 1, let place = places.first, let short = byPlace[place], short.count <= 3 {
            let list = short.count < 3 ? short.joined(separator: " and ") : "\(short[0]), \(short[1]) and \(short[2])"
            return place == "shared" ? list : "\(list) \(from(place))"
        }
        switch places.count {
        case 1: return places[0] == "shared" ? "\(items(names.count)), shared" : "\(items(names.count)) \(from(places[0]))"
        case 2: return "\(items(names.count)) from \(places[0]) and \(places[1])"
        default: return "\(items(names.count)) from \(places[0]) and \(places.count - 1) other places"
        }
    }

    /// A folder short enough for the system sheet: the last two parts of a long path ("…/latchkey/grants").
    static func shortFolder(_ path: String) -> String {
        let t = tilde(path)
        let parts = t.split(separator: "/")
        return t.count > 32 && parts.count > 2 ? "…/" + parts.suffix(2).joined(separator: "/") : t
    }

    /// A folder as a shell word for a command someone is told to paste: `~/Projects/site` when it holds only
    /// ordinary path characters, else the full path in single quotes. A folder name can't become shell syntax.
    public static func shellWord(_ path: String) -> String {
        let shown = tilde(path)
        let plain = shown.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "~/._-+,@%=").contains($0)
            || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
        if plain && !shown.isEmpty { return shown }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// "zsh › claude in ~/Projects/site (running npm test)"
    static func describe(_ peer: PeerInfo, _ req: Request) -> String {
        if peer.isWebExtension { return "Pistachio for " + (peer.webExtensionName ?? "Browser") + (req.page.map { " on " + $0 } ?? "") }
        let who = peer.chain.prefix(3).joined(separator: " › ")
        let cwd = shortFolder(peer.cwd)
        var s = (who.isEmpty ? "a process" : who) + (cwd.isEmpty ? "" : " in \(cwd)")
        let c = peer.redactedCommandLine
        if !c.isEmpty { s += " (running \(c.count > 48 ? String(c.prefix(45)) + "…" : c))" }
        return s
    }

    // MARK: log

    public struct LogEntry: Codable, Sendable {
        public var time: Date
        public var op: String
        public var names: [String]
        public var decision: String
        public var chain: [String]
        public var cwd: String
        public var command: String?
        /// The asking program, when it isn't Latchkey's own command-line tool or the app.
        public var program: String?
        /// The MAC of the entry before this one, and this entry's own (see LogChain).
        public var prev: String?
        public var mac: String?
    }

    private func log(_ op: String, _ names: [String], _ decision: String, _ peer: PeerInfo, _ req: Request) {
        // A first pass's lines wait until it's known whether it asks (`handle`); if it does, the second pass writes them.
        if firstPass != nil {
            firstPass?.held.append { [self] in writeLog(op, names, decision, peer, req) }
            return
        }
        writeLog(op, names, decision, peer, req)
    }

    private func writeLog(_ op: String, _ names: [String], _ decision: String, _ peer: PeerInfo, _ req: Request) {
        guard let url = logURL else { return }
        var entry = LogEntry(time: Date(), op: op, names: names, decision: decision,
                             chain: peer.chain, cwd: peer.cwd, command: peer.redactedCommandLine.isEmpty ? nil : peer.redactedCommandLine,
                             program: peer.isWebExtension ? "Pistachio for " + (peer.webExtensionName ?? "Browser") + (req.page.map { " on " + $0 } ?? "")
                                 : peer.isPistachioTool || peer.pid == getpid() || peer.path.isEmpty ? nil : peer.path)
        var head: LogHead?
        if let keys = logKeys, let key = keys.key() {
            let last = keys.head()
            entry.prev = last?.mac
            let mac = LogChain.mac(entry, key: key)
            entry.mac = mac
            head = LogHead(mac: mac, count: (last?.count ?? 0) + 1)
        }
        guard var line = try? Wire.encoder().encode(entry) else { return }
        line.append(0x0A)
        defer { if let head { logKeys?.setHead(head) } }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(line)
            try? h.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: line, attributes: [.posixPermissions: 0o600])
        }
        onChange?()
    }

    /// Whether the access log is as Latchkey wrote it.
    func verifyLog() -> Response {
        guard let url = logURL, let keys = logKeys else { return Response(ok: false, error: "this broker keeps no signed log") }
        switch LogChain.verify(url, keys: keys) {
        case .intact(let signed, let unsigned):
            return Response(ok: true, info: ["result": "intact", "signed": String(signed), "unsigned": String(unsigned)])
        case .broken(let line, let reason):
            return Response(ok: true, info: ["result": "broken", "line": String(line), "reason": reason])
        }
    }

    public static func readLog(limit: Int = 50, from url: URL = Paths.accessLog) -> [LogEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = Wire.decoder()
        return text.split(separator: "\n").suffix(limit).compactMap { try? dec.decode(LogEntry.self, from: Data($0.utf8)) }
    }

    // MARK: socket

    public enum ServeError: Error, CustomStringConvertible {
        case alreadyRunning(String)
        public var description: String {
            switch self { case .alreadyRunning(let p): return "another broker is already answering on \(p)" }
        }
    }

    /// Listens until the process exits. Accepts only connections from this user.
    /// Who may use a socket, and for what: the Safari extension's socket admits only Latchkey's signed extension, and
    /// only to see item names, save a value (which asks, like any change) and fill one item into the page you're on
    /// (which asks every time, and only on sites the broker allows).
    public struct Gate: Sendable {
        public var identifier: String
        public var ops: Set<String>
        /// This endpoint has the complete CLI API, but admits only our signed terminal client. It does not
        /// accept a client's claimed cwd, argv or ancestry in place of the kernel-derived PeerInfo.
        public static let commandLineTool = Gate(identifier: CodeIdentity.toolIdentifier, ops: [
            "status", "list", "check", "verify-log", "log", "get", "set", "rm", "import", "grants", "grant", "revoke",
            "move", "update", "history", "deleted", "version", "restore", "forget", "links", "link", "unlink", "remote-status", "push", "push-remove", "pull",
            "environments", "environment-add", "environment-set", "environment-remove", "export", "projects", "project-link", "project-unlink",
            "duplicates", "combine", "scan", "sign-in", "sign-in-status", "accounts"
        ])
        public static let browserExtension = Gate(identifier: CodeIdentity.browserHostIdentifier, ops: ["status", "list", "set", "fill",
            "sign-in-next", "sign-in-claim", "sign-in-report", "login-offer", "login-decline"])
        public static let safariExtension = Gate(identifier: CodeIdentity.safariExtensionIdentifier, ops: ["status", "list", "set", "fill",
            "sign-in-next", "sign-in-claim", "sign-in-report", "login-offer", "login-decline"])
    }

    /// `handle`, limited to what a gate allows.
    public func handle(_ req: Request, peer: PeerInfo, gate: Gate?) -> Response {
        activity.withLock { lastRequest = Date() }
        // While a request is answered (an approval may be showing, a value may be written) the process must not be
        // ended without notice. The calls are counted, so concurrent requests nest.
        ProcessInfo.processInfo.disableSuddenTermination()
        defer {
            ProcessInfo.processInfo.enableSuddenTermination()
            activity.withLock { lastRequest = Date() }
        }
        if let gate, !gate.ops.contains(req.op) { return Response(ok: false, error: "\(req.op) isn't available here") }
        return handle(req, peer: peer)
    }

    /// Writes a reply. The access log says a request was allowed when its values are read, which is before they're
    /// sent; when a reply that carries values can't be written (the caller hung up while it waited for approval), the
    /// log says so too (#200). Returns whether it was written.
    @discardableResult
    func deliver(_ response: Response, to fd: Int32, req: Request?, peer: PeerInfo) -> Bool {
        guard let data = try? Wire.encoder().encode(response) else { return false }
        do {
            try UnixSocket.writeLine(fd, data)
            return true
        } catch {
            if let req, let names = response.values?.keys.sorted(), !names.isEmpty {
                log(req.op, names, "not delivered (the caller hung up)", peer, req)
            }
            return false
        }
    }

    private let activity = NSLock()
    private var lastRequest = Date()
    /// When a request on one of the broker's sockets last started or finished (or when the broker was made). The app
    /// uses it to quit when it was started only to answer requests and none have come for a while.
    public var lastRequestAt: Date { activity.withLock { lastRequest } }

    public func serve(socketPath requestedPath: String? = nil, gate: Gate? = nil) throws -> Never {
        let socketPath = requestedPath ?? self.socketPath
        // A client that hangs up before reading its reply (a "is it up yet?" probe, a Ctrl-C) must cost one
        // failed write, not the whole process: by default writing to a closed socket raises SIGPIPE, which kills it.
        signal(SIGPIPE, SIG_IGN)
        try Paths.ensureSupportDir()
        pruneVersions()
        if let fd = try? UnixSocket.connect(socketPath) {
            close(fd)
            throw ServeError.alreadyRunning(socketPath)
        }
        let listener = try UnixSocket.listen(socketPath)
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 { continue }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); continue }
            if let gate {
                guard let team = CodeIdentity.ownTeam, CodeIdentity.peer(fd, is: gate.identifier, team: team) else { close(fd); continue }
            }
            var peer = PeerInfo.of(socket: fd)
            // The second audit-token validation brackets PID-based context collection. If it failed or
            // the process disappeared/reused its PID, the CLI-only listener must not handle the request.
            if gate?.identifier == CodeIdentity.toolIdentifier, !peer.isPistachioTool { close(fd); continue }
            peer.isSafariExtension = gate?.identifier == CodeIdentity.safariExtensionIdentifier
            if gate?.identifier == CodeIdentity.browserHostIdentifier {
                peer.nativeBrowser = peer.chain.contains { $0.lowercased().contains("firefox") } ? "Firefox"
                    : peer.chain.contains { $0.lowercased().contains("chrome") } ? "Chrome" : "Browser"
            }
            let caller = peer
            DispatchQueue.global().async { [self] in
                defer { close(fd) }
                var nosig: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
                let response: Response
                var req: Request?
                do {
                    let line = try UnixSocket.readLine(fd)
                    req = try Wire.decoder().decode(Request.self, from: line)
                    response = handle(req!, peer: caller, gate: gate)
                } catch {
                    response = Response(ok: false, error: "bad request: \(error)")
                }
                deliver(response, to: fd, req: req, peer: caller)
            }
        }
    }
}
