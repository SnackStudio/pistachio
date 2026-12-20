import Foundation

/// Agent sign-in (SnackStudio/pistachio#202): an agent asks Pistachio to sign in to a site, and Pistachio's browser
/// extension fills the form in the person's browser. The agent gets statuses, never a value.
///
/// The broker approves the sign-in when the agent asks (`sign-in`), then keeps it here as a pending sign-in: in memory
/// only, gone after its deadline or a restart. Extensions take it (`sign-in-next`), say which tabs match
/// (`sign-in-claim`), fetch each value with `fill` naming its id, and report each step (`sign-in-report`). The agent
/// follows along with `sign-in-status`. Values pass only from the broker to the extension, as for any approved fill.
public enum SignIn {
    /// The statuses an agent can see.
    public enum Status: String, Codable, Sendable {
        case signedIn = "signed_in", alreadySignedIn = "already_signed_in", inProgress = "in_progress"
        case needsYou = "needs_you", chooseAccount = "choose_account", noAccount = "no_account"
        case siteRejected = "site_rejected", refused, noBrowser = "no_browser", ambiguous, blocked
    }

    /// How long the person has to approve, a step has to happen, and the whole sign-in has.
    public static let stepTimeout: TimeInterval = 60
    public static let totalTimeout: TimeInterval = 300
    /// How long a sign-in waits at a step only the person can do (a code, a passkey, a check) before it ends.
    public static let needsYouTimeout: TimeInterval = 300
    /// How long the broker waits for every running browser to say which of its tabs match.
    public static let claimWindow: TimeInterval = 1.5
    /// With no browser answering by then, none with the extension is running. Long enough for Safari to open first.
    public static let noAnswer: TimeInterval = 20
    /// How long Safari has to answer the app's wake-up before the app opens the sign-in page in it: when it was
    /// running, and when it has to open first.
    public static let wakeAfter: TimeInterval = 2.5
    public static let wakeAfterOpening: TimeInterval = 8
    /// The longest a status or next-sign-in request waits for a change before answering.
    public static let maxWait: TimeInterval = 45
    /// Sign-ins a caller may start per minute, and refusals in a row (per caller and site) before a pause.
    public static let perMinute = 5
    public static let refusalsBeforePause = 3
    public static let pause: TimeInterval = 600
    /// How long after a sign-in found no login, or one the site refused, the extension offers to save it there.
    public static let offerFor: TimeInterval = 86_400
    /// The longest error text from a page that goes back to the agent.
    public static let detailLimit = 200

    /// The host an agent named, from "github.com", "https://github.com/login" or "GitHub.com".
    public static func host(site: String?, url: String?) -> String? {
        for raw in [url, site].compactMap({ $0?.trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty {
            let text = raw.contains("://") ? raw : "https://" + raw
            guard let u = URL(string: text), let host = u.host?.lowercased(), !host.isEmpty, u.user == nil, u.password == nil else { continue }
            return host
        }
        return nil
    }

    /// The https sign-in address Pistachio may open for this item on `host`: the item's own sign-in page when it's on
    /// that host, else the site's root. Never an address on another host.
    public static func openURL(item: SecretInfo, host: String) -> String {
        if let s = item.url, let u = URL(string: s), u.scheme == "https", let h = u.host?.lowercased(), h == host || h.hasSuffix("." + host) {
            return s
        }
        return "https://\(host)/"
    }

    /// The host `pst sign-in` takes for a login with this sign-in URL; nil when Pistachio can't sign in there.
    public static func site(of url: String?) -> String? {
        guard let url, url.hasPrefix("https://"), let host = host(site: nil, url: url), Services.fillHost("https://" + host) != nil else { return nil }
        return host
    }

    /// What to ask for when a login's password is typed in a terminal, where nothing shows as it's typed.
    public static func passwordPrompt(item: String, username: String?, url: String?) -> String {
        let who = username.flatMap { $0.isEmpty ? nil : $0 } ?? item
        return "Password for \(who)\(site(of: url).map { " at \($0)" } ?? "") (hidden as you type): "
    }

    /// Error text from a page, trimmed for the agent: one line, at most `detailLimit` characters, with any value
    /// Pistachio released for this sign-in masked out.
    public static func trimmed(_ detail: String?, masking released: [String]) -> String? {
        guard var text = detail?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        for v in released where v.count >= 4 { text = text.replacingOccurrences(of: v, with: "<concealed by pistachio>") }
        return text.count > detailLimit ? String(text.prefix(detailLimit - 1)) + "…" : text
    }
}

/// What an agent or extension sends about a sign-in, in `Request.signIn`.
public struct SignInMessage: Codable, Sendable, Equatable {
    public var id: String?
    /// sign-in, accounts: the site ("github.com") or a sign-in page's address.
    public var site: String?
    public var url: String?
    /// sign-in: the login item to use, when several could.
    public var account: String?
    /// sign-in: Safari, Chrome or Firefox; sign-in-next, sign-in-claim: the browser asking.
    public var browser: String?
    /// sign-in: submit each step's form (default true).
    public var submit: Bool?
    /// sign-in-status, sign-in-next: seconds to wait for a change, at most `SignIn.maxWait`.
    public var wait: Double?
    /// fill: which value a step needs, "username" or "password".
    public var field: String?
    /// sign-in-claim: what the browser's best tab for the site shows. Nil when no tab is on the site.
    public var tab: SignInTab?
    /// sign-in-report: what the extension saw after a step.
    public var status: SignIn.Status?
    public var stage: String?
    public var reason: String?
    public var detail: String?

    public init(id: String? = nil, site: String? = nil, url: String? = nil, account: String? = nil, browser: String? = nil,
                submit: Bool? = nil, wait: Double? = nil, field: String? = nil, tab: SignInTab? = nil,
                status: SignIn.Status? = nil, stage: String? = nil, reason: String? = nil, detail: String? = nil) {
        self.id = id
        self.site = site
        self.url = url
        self.account = account
        self.browser = browser
        self.submit = submit
        self.wait = wait
        self.field = field
        self.tab = tab
        self.status = status
        self.stage = stage
        self.reason = reason
        self.detail = detail
    }
}

/// A browser's best tab for a pending sign-in, as its extension describes it: no page content beyond these flags.
public struct SignInTab: Codable, Sendable, Equatable {
    /// The tab is the active one in the front window.
    public var active: Bool
    /// It shows a sign-in form (a password, user name or code field in the main frame).
    public var form: Bool
    /// It shows signs of being signed in and no sign-in form.
    public var signedIn: Bool
    /// Whether the sign-in can go on in this tab. One on the site with neither, such as the home page a site shows after
    /// you sign out, has nothing to fill, so the browser opens the sign-in page instead.
    public var usable: Bool { form || signedIn }
    /// When it was last used, in seconds since 1970, for choosing between tabs.
    public var lastUsed: Double?

    public init(active: Bool, form: Bool, signedIn: Bool, lastUsed: Double? = nil) {
        self.active = active
        self.form = form
        self.signedIn = signedIn
        self.lastUsed = lastUsed
    }
}

/// An account an agent can choose: the item's name and its user name, which isn't secret. Never a value.
public struct SignInAccount: Codable, Sendable, Equatable {
    public var account: String
    public var username: String
    public var url: String?
}

/// What the broker answers about a sign-in, in `Response.signIn`.
public struct SignInState: Codable, Sendable, Equatable {
    public var id: String?
    public var status: SignIn.Status
    /// in_progress: approval, opening, filling, next_step or checking.
    public var stage: String?
    /// needs_you: code, passkey, captcha, consent, submit or unknown_step while it waits for the person; timed_out
    /// once it stops waiting.
    public var reason: String?
    public var host: String?
    public var account: String?
    public var browser: String?
    /// What to do next, as a sentence for the agent.
    public var next: String?
    /// Fields for the next step an agent can act on.
    public var openURL: String?
    public var accounts: [SignInAccount]?
    public var browsers: [String]?
    /// site_rejected: the page's own error text, trimmed (`SignIn.trimmed`).
    public var detail: String?

    // For extensions only, from sign-in-next and sign-in-claim.
    /// sign-in-next: the pending sign-ins this browser hasn't taken yet.
    public var pending: [SignInOffer]?
    /// sign-in-claim: this browser does the sign-in.
    public var assigned: Bool?
    /// sign-in-claim: open this address in a new tab first (an allowed host only).
    public var open: String?
    /// sign-in-next: sign-ins this browser does whose tab the person asked to see (from Pistachio's notification).
    public var focus: [String]?

    /// Whether the sign-in has ended. At needs_you it hasn't: Pistachio waits for the person to finish the step in the
    /// browser, and the extension reports signed_in when they do, until needs_you ends with reason timed_out.
    public var isFinal: Bool { status != .inProgress && !isWaiting }
    /// needs_you, waiting for the person.
    public var isWaiting: Bool { status == .needsYou && reason != "timed_out" }

    /// What to do next, for someone who ran `pst sign-in` in a terminal themselves. `next` speaks to an agent.
    public var nextInTerminal: String? {
        let site = host ?? "the site", page = browser ?? "your browser"
        let follow = id.map { " To follow it: pst sign-in --id \($0)" } ?? ""
        switch status {
        case .signedIn, .alreadySignedIn: return nil
        case .inProgress: return "Still signing in to \(site).\(follow)"
        case .noAccount:
            if let account { return "\(account) can't sign in: there's no such item, or it has no user name. To see the logins for \(site): pst accounts \(site)" }
            return "No login for \(site) is saved in Pistachio. Open its sign-in page in Safari, where Pistachio offers to save it, or add one with New Item in the app: choose Login, and give the user name, the password and https://\(site) as the sign-in URL. Then run this again."
        case .chooseAccount: return "Several logins can sign in to \(site). Run this again with --account and one of these."
        case .ambiguous: return "Several browsers could do this. Run it again with --browser and one of these."
        case .noBrowser: return "No browser with Pistachio's extension answered. Open Safari, turn Pistachio on in Settings › Extensions, then run this again."
        case .refused: return "The request was denied, so nothing was filled."
        case .siteRejected: return "\(site) didn't accept the saved login. Check its user name and password in Pistachio, or open the sign-in page in Safari, where Pistachio offers to update it."
        case .needsYou:
            guard isWaiting else { return "Pistachio stopped waiting for that step. Run this again when you're ready." }
            if reason == "submit" { return "The form is filled in \(page). Check it and submit it there.\(follow)" }
            return "Finish the step \(site) is asking for in \(page).\(follow)"
        case .blocked:
            // The sentence that says why; what follows it tells an agent not to try again.
            return next.map { text in text.range(of: " Don't retry").map { String(text[..<$0.lowerBound]) } ?? text }
        }
    }

    public init(id: String? = nil, status: SignIn.Status, stage: String? = nil, reason: String? = nil, host: String? = nil,
                account: String? = nil, browser: String? = nil, next: String? = nil) {
        self.id = id
        self.status = status
        self.stage = stage
        self.reason = reason
        self.host = host
        self.account = account
        self.browser = browser
        self.next = next
    }
}

/// A pending sign-in as an extension is told of it: where, and whether to submit. No value, no user name.
public struct SignInOffer: Codable, Sendable, Equatable {
    public var id: String
    public var host: String
    public var url: String
    public var submit: Bool
}

/// Pending sign-ins, shared by the broker's request threads. Waiting (`wait`) happens outside the broker's lock.
public final class SignInRegistry: @unchecked Sendable {
    public struct Pending: Sendable {
        public var id: String
        public var item: String
        public var host: String
        public var url: String
        public var submit: Bool
        public var browser: String?
        /// Who asked, as the approval described them, for the log.
        public var asker: String
        /// The caller, for the rate limit and refusal count.
        public var caller: String
        public var created: Date
        public var deadline: Date
        public var state: SignInState
        /// Browsers told of it, and those that answered with their tabs.
        public var offered: Set<String> = []
        public var claims: [String: SignInTab?] = [:]
        public var firstClaim: Date?
        /// Set once the claims are decided.
        public var decided = false
        /// Values released for it, kept only to mask them out of page text.
        public var released: [String] = []
        public var releases = 0
        /// Changes each time the state changes, so a waiter knows something happened.
        public var revision = 0
        /// The person asked to see the tab; the browsers already told.
        public var focus = false
        public var focusTold: Set<String> = []
        /// The request that started it, for the log, and whether its end has been logged.
        public var asked: Asked?
        public var logged = false
    }

    public struct Asked: Sendable {
        public var peer: PeerInfo
        public var request: Request
    }

    /// What a browser waiting for sign-ins hears: new sign-ins, and tabs to bring forward.
    public struct Next: Sendable, Equatable {
        public var offers: [SignInOffer]
        public var focus: [String]
    }

    private let condition = NSCondition()
    private var pending: [String: Pending] = [:]
    private var started: [String: [Date]] = [:]
    private var refusals: [String: (count: Int, last: Date)] = [:]
    /// Called with each new pending sign-in, so the app can wake its Safari extension.
    public var onPending: (@Sendable (SignInOffer) -> Void)?
    /// Called when a sign-in starts waiting for the person, so the app can tell them (outside the lock).
    public var onNeedsYou: (@Sendable (Pending) -> Void)?

    public init() {}

    // MARK: limits

    /// Whether `caller` may start a sign-in to `host` now; nil when it may, else why not.
    public func limited(caller: String, host: String, now: Date = Date()) -> String? {
        condition.lock(); defer { condition.unlock() }
        let recent = (started[caller] ?? []).filter { now.timeIntervalSince($0) < 60 }
        started[caller] = recent
        if recent.count >= SignIn.perMinute { return "more than \(SignIn.perMinute) sign-ins in a minute" }
        if let r = refusals[caller + " " + host], r.count >= SignIn.refusalsBeforePause, now.timeIntervalSince(r.last) < SignIn.pause {
            return "\(r.count) sign-ins to \(host) were refused in a row; wait 10 minutes"
        }
        return nil
    }

    public func noteStart(caller: String, now: Date = Date()) {
        condition.lock(); defer { condition.unlock() }
        started[caller, default: []].append(now)
    }

    public func noteRefusal(caller: String, host: String, now: Date = Date()) {
        condition.lock(); defer { condition.unlock() }
        let key = caller + " " + host
        let count = (refusals[key].map { now.timeIntervalSince($0.last) < SignIn.pause ? $0.count : 0 } ?? 0) + 1
        refusals[key] = (count, now)
    }

    public func noteSuccess(caller: String, host: String) {
        condition.lock(); defer { condition.unlock() }
        refusals[caller + " " + host] = nil
    }

    // MARK: sites whose login could be saved

    private var wanted: [String: Date] = [:]
    private var rejected: [String: (item: String, at: Date)] = [:]

    /// A sign-in to `host` found no login. Keeps the 50 most recent.
    public func noteNoAccount(host: String, now: Date = Date()) {
        condition.lock(); defer { condition.unlock() }
        wanted[host] = now
        if wanted.count > 50, let oldest = wanted.min(by: { $0.value < $1.value })?.key { wanted[oldest] = nil }
    }

    /// `host` refused the saved login `item`.
    public func noteRejected(host: String, item: String, now: Date = Date()) {
        condition.lock(); defer { condition.unlock() }
        rejected[host] = (item, now)
    }

    /// The site an agent lately asked for that covers the page's host and had no login.
    public func wantedSite(for host: String, now: Date = Date()) -> String? {
        condition.lock(); defer { condition.unlock() }
        wanted = wanted.filter { now.timeIntervalSince($0.value) < SignIn.offerFor }
        return LoginSites.covering(host, in: wanted.keys)
    }

    /// The login a site covering the page's host lately refused.
    public func rejectedItem(for host: String, now: Date = Date()) -> String? {
        condition.lock(); defer { condition.unlock() }
        rejected = rejected.filter { now.timeIntervalSince($0.value.at) < SignIn.offerFor }
        return LoginSites.covering(host, in: rejected.keys).flatMap { rejected[$0]?.item }
    }

    /// Stops offering on the page's host, until an agent asks again.
    public func forgetOffers(for host: String) {
        condition.lock(); defer { condition.unlock() }
        wanted = wanted.filter { !LoginSites.covers($0.key, host) }
        rejected = rejected.filter { !LoginSites.covers($0.key, host) }
    }

    /// `item` has a new value, so what a site said about the old one no longer holds.
    public func noteChanged(item: String) {
        condition.lock(); defer { condition.unlock() }
        rejected = rejected.filter { $0.value.item != item }
    }

    // MARK: pending sign-ins

    /// Starts an approved sign-in and tells the extensions.
    @discardableResult
    public func start(item: String, host: String, url: String, submit: Bool, browser: String?, asker: String, caller: String,
                      account: String, asked: Asked? = nil, now: Date = Date()) -> Pending {
        let id = UUID().uuidString.lowercased()
        var state = SignInState(id: id, status: .inProgress, stage: "opening", host: host, account: account, browser: browser)
        state.next = "Pistachio is finding the sign-in page. Call pistachio_sign_in_status with this id."
        var p = Pending(id: id, item: item, host: host, url: url, submit: submit, browser: browser, asker: asker,
                        caller: caller, created: now, deadline: now.addingTimeInterval(SignIn.stepTimeout), state: state)
        p.asked = asked
        condition.lock()
        pending[id] = p
        condition.broadcast()
        condition.unlock()
        onPending?(SignInOffer(id: id, host: host, url: url, submit: submit))
        return p
    }

    /// The pending sign-in, after ending it if its deadline has passed.
    public func get(_ id: String, now: Date = Date()) -> Pending? {
        condition.lock(); defer { condition.unlock() }
        expire(now: now)
        return pending[id]
    }

    /// The https page to open in Safari for a sign-in no browser has answered yet; nil once one has, when it ended, or
    /// when another browser was asked for.
    public func unansweredPage(_ id: String, now: Date = Date()) -> URL? {
        guard let p = get(id, now: now), !p.decided, p.claims.isEmpty, !p.state.isFinal,
              p.browser == nil || p.browser?.lowercased() == "safari",
              let url = URL(string: p.url), url.scheme == "https" else { return nil }
        return url
    }

    /// Changes a pending sign-in under the lock and wakes every waiter. Returns the result, or nil when it's gone.
    @discardableResult
    public func update(_ id: String, now: Date = Date(), _ change: (inout Pending) -> Void) -> Pending? {
        condition.lock(); defer { condition.unlock() }
        expire(now: now)
        guard var p = pending[id] else { return nil }
        let before = p.state
        change(&p)
        if p.state != before { p.revision += 1 }
        pending[id] = p
        condition.broadcast()
        return p
    }

    /// The sign-ins that have ended and aren't in the log yet; marks them logged. A browser's report is logged as it
    /// arrives, so these ended here: no browser answered, several did, or the time ran out.
    public func takeEnded(now: Date = Date()) -> [Pending] {
        condition.lock(); defer { condition.unlock() }
        expire(now: now)
        let ended = pending.values.filter { $0.state.isFinal && !$0.logged && $0.asked != nil }.sorted { $0.created < $1.created }
        for p in ended { pending[p.id]?.logged = true }
        return ended
    }

    /// Ends sign-ins past their deadline, as refused (no approval or step in time). Called under the lock.
    private func expire(now: Date) {
        // No browser said anything about its tabs in time: none with the extension is running.
        for (id, p) in pending where !p.decided && p.claims.isEmpty && !p.state.isFinal
            && now.timeIntervalSince(p.created) >= SignIn.noAnswer {
            var q = p
            Self.decide(&q)
            q.decided = true
            q.revision += 1
            pending[id] = q
        }
        for (id, p) in pending where p.deadline <= now {
            if p.state.isFinal {
                if p.logged || p.asked == nil, now.timeIntervalSince(p.deadline) > SignIn.totalTimeout { pending[id] = nil }
                continue
            }
            var q = p
            q.state.next = p.state.isWaiting
                ? "The person didn't finish signing in to \(p.host) within five minutes. Ask them whether they're signed in, and call pistachio_sign_in again if not."
                : "Nothing happened on \(p.host) for a minute. Check the browser, tell the person what it shows, and call pistachio_sign_in again when it's ready."
            q.state.status = .needsYou
            q.state.stage = nil
            q.state.reason = "timed_out"
            q.revision += 1
            q.deadline = now
            pending[id] = q
        }
    }

    /// Waits until the sign-in's state changes from `revision`, it ends, or `seconds` pass, then returns it.
    public func wait(_ id: String, after revision: Int, seconds: Double) -> Pending? {
        let until = Date().addingTimeInterval(min(max(seconds, 0), SignIn.maxWait))
        condition.lock(); defer { condition.unlock() }
        while true {
            expire(now: Date())
            guard let p = pending[id] else { return nil }
            if p.revision != revision || p.state.isFinal || Date() >= until { return p }
            var next = min(until, p.deadline > Date() ? p.deadline : until)
            let quiet = p.created.addingTimeInterval(SignIn.noAnswer)
            if !p.decided, quiet > Date() { next = min(next, quiet) }
            _ = condition.wait(until: next)
        }
    }

    /// The pending sign-ins `browser` hasn't been told of, and the tabs it should bring forward, waiting up to
    /// `seconds` for either; marks them told.
    public func next(for browser: String, seconds: Double) -> Next {
        let until = Date().addingTimeInterval(min(max(seconds, 0), SignIn.maxWait))
        condition.lock(); defer { condition.unlock() }
        while true {
            expire(now: Date())
            let fresh = pending.values.filter {
                !$0.state.isFinal && !$0.decided && !$0.offered.contains(browser)
                    && ($0.browser == nil || $0.browser?.lowercased() == browser.lowercased())
            }
            let shown = pending.values.filter {
                $0.focus && $0.state.isWaiting && !$0.focusTold.contains(browser) && $0.state.browser?.lowercased() == browser.lowercased()
            }
            if !fresh.isEmpty || !shown.isEmpty || Date() >= until {
                for p in fresh { pending[p.id]?.offered.insert(browser) }
                for p in shown { pending[p.id]?.focusTold.insert(browser) }
                return Next(offers: fresh.sorted { $0.created < $1.created }.map { SignInOffer(id: $0.id, host: $0.host, url: $0.url, submit: $0.submit) },
                            focus: shown.map(\.id).sorted())
            }
            _ = condition.wait(until: until)
        }
    }

    /// The person asked to see the tab of a sign-in waiting for them: the browser doing it brings that tab forward
    /// when it next asks (`next`). Returns the browser, or nil when the sign-in isn't waiting.
    @discardableResult
    public func requestFocus(_ id: String, now: Date = Date()) -> String? {
        condition.lock(); defer { condition.unlock() }
        expire(now: now)
        guard var p = pending[id], p.state.isWaiting else { return nil }
        p.focus = true
        p.focusTold = []
        pending[id] = p
        condition.broadcast()
        return p.state.browser
    }

    /// Records `browser`'s answer and waits for the claim window to close, then says whether it does the sign-in and
    /// whether it opens a tab first. Every browser told of the sign-in gets the same decision.
    public func claim(_ id: String, browser: String, tab: SignInTab?) -> SignInState? {
        condition.lock(); defer { condition.unlock() }
        guard var p = pending[id], !p.state.isFinal else { return pending[id]?.state }
        p.claims[browser] = .some(tab)
        if p.firstClaim == nil { p.firstClaim = Date() }
        pending[id] = p
        condition.broadcast()
        let until = (p.firstClaim ?? Date()).addingTimeInterval(SignIn.claimWindow)
        while Date() < until, let q = pending[id], !q.decided, Set(q.claims.keys) != q.offered {
            _ = condition.wait(until: until)
        }
        guard var q = pending[id] else { return nil }
        if !q.decided {
            Self.decide(&q)
            q.decided = true
            q.revision += 1
            pending[id] = q
            condition.broadcast()
        }
        var answer = q.state
        answer.assigned = q.state.browser == browser && !q.state.isFinal
        answer.open = answer.assigned == true && !(q.claims[browser].flatMap({ $0 })?.usable ?? false) ? q.url : nil
        return answer
    }

    /// Chooses the browser from the claims: the one asked for, else the one browser whose tab is on the site (the
    /// active tab first, then the most recently used), else, with no tab anywhere, the only browser that answered.
    static func decide(_ p: inout Pending) {
        let withTab = p.claims.compactMap { name, tab in tab.map { (name, $0) } }
        func choose(_ name: String) {
            p.state.browser = name
            let tab = p.claims[name].flatMap { $0 }
            if let tab, tab.signedIn, !tab.form {
                p.state.status = .alreadySignedIn
                p.state.stage = nil
                p.state.next = "The tab in \(name) is already signed in to \(p.host). Carry on there."
                return
            }
            p.state.stage = tab?.usable == true ? "filling" : "opening"
            p.state.next = "Pistachio is signing in to \(p.host) in \(name). Call pistachio_sign_in_status with this id."
            p.deadline = Date().addingTimeInterval(SignIn.stepTimeout)
        }
        if let wanted = p.browser {
            guard let name = p.claims.keys.first(where: { $0.lowercased() == wanted.lowercased() }) else {
                p.state.status = .noBrowser
                p.state.stage = nil
                p.state.next = "\(wanted) with the Pistachio extension didn't answer. Open it, or leave browser out, and call pistachio_sign_in again."
                return
            }
            return choose(name)
        }
        if withTab.count == 1 { return choose(withTab[0].0) }
        if withTab.count > 1 {
            let active = withTab.filter { $0.1.active }
            if active.count == 1 { return choose(active[0].0) }
            p.state.status = .ambiguous
            p.state.stage = nil
            p.state.browsers = withTab.map(\.0).sorted()
            p.state.next = "More than one browser has \(p.host) open. Call pistachio_sign_in again with browser set to one of these."
            return
        }
        if p.claims.count == 1, let only = p.claims.keys.first { return choose(only) }
        if p.claims.isEmpty {
            p.state.status = .noBrowser
            p.state.stage = nil
            p.state.next = "No browser with the Pistachio extension is running. Ask the person to open Safari, Chrome or Firefox with the extension turned on, then call pistachio_sign_in again."
            return
        }
        p.state.status = .ambiguous
        p.state.stage = nil
        p.state.browsers = p.claims.keys.sorted()
        p.state.next = "Several browsers could open \(p.host). Call pistachio_sign_in again with browser set to one of these."
    }
}
