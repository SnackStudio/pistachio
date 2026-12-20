import Foundation
import XCTest
@testable import PistachioCore

/// Agent sign-in (#202): the agent's side gets statuses only; values go only to the browser doing the sign-in, under
/// the sign-in's approval, on the sign-in's site.
final class SignInTests: XCTestCase {
    private let password = "s3cret-password-value"
    private var store: MemoryStore!
    private let agent = PeerInfo(pid: 4242, path: "/Users/me/.local/bin/pst", cwd: "/tmp/shop", chain: ["pst", "claude"],
                                 isPistachioTool: true)
    private var chrome: PeerInfo {
        var p = PeerInfo(pid: 77, path: "/Applications/Pistachio.app/Contents/MacOS/pistachio-browser-host", cwd: "/", chain: ["Google Chrome"])
        p.nativeBrowser = "Chrome"
        return p
    }
    private var safari: PeerInfo {
        var p = PeerInfo(pid: 78, path: "/Applications/Pistachio.app/Contents/PlugIns/PistachioSafari.appex", cwd: "/", chain: [])
        p.isSafariExtension = true
        return p
    }

    override func setUpWithError() throws {
        store = MemoryStore()
        try login("web/personal/GITHUB", user: "me@example.com", url: "https://github.com/login")
    }

    private func login(_ name: String, user: String?, url: String) throws {
        try store.save(name: name, value: password, kind: .login, agentSafe: false, note: "", usedIn: nil, service: nil,
                       fillSites: nil, username: user, url: url)
    }

    private func ask(_ b: Broker, _ m: SignInMessage, peer: PeerInfo? = nil) -> SignInState? {
        b.handle(Request(op: "sign-in", origin: "mcp", signIn: m), peer: peer ?? agent, gate: .commandLineTool).signIn
    }

    /// Every agent-facing answer, encoded, must not contain the password.
    private func assertNoValue(_ r: Response, file: StaticString = #filePath, line: UInt = #line) throws {
        let text = String(decoding: try Wire.encoder().encode(r), as: UTF8.self)
        XCTAssertFalse(text.contains(password), "a value reached the agent: \(text)", file: file, line: line)
    }

    func testTheHostComesFromASiteOrAnAddress() {
        XCTAssertEqual(SignIn.host(site: "GitHub.com", url: nil), "github.com")
        XCTAssertEqual(SignIn.host(site: nil, url: "https://github.com/login?x=1"), "github.com")
        XCTAssertNil(SignIn.host(site: "https://me:pw@github.com", url: nil))
        XCTAssertNil(SignIn.host(site: "", url: nil))
    }

    func testOneAccountIsApprovedOnceAndHandedToTheBrowserWithoutAValue() throws {
        let approver = RecordingApprover()
        let b = Broker(store: store, approver: approver, logURL: nil)
        let r = b.handle(Request(op: "sign-in", origin: "mcp", signIn: SignInMessage(site: "github.com")), peer: agent, gate: .commandLineTool)
        try assertNoValue(r)
        let state = try XCTUnwrap(r.signIn)
        XCTAssertEqual(state.status, .inProgress)
        XCTAssertEqual(state.account, "web/personal/GITHUB")
        XCTAssertEqual(approver.requests.count, 1)
        XCTAssertEqual(approver.requests.first?.action, .signIn)
        XCTAssertEqual(approver.requests.first?.page, "https://github.com")
        XCTAssertEqual(approver.requests.first?.caller, "", "never grouped")

        // The browser learns of it: the host and address, no value or user name.
        let next = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        let offer = try XCTUnwrap(next.signIn?.pending?.first)
        XCTAssertEqual(offer.host, "github.com")
        XCTAssertEqual(offer.url, "https://github.com/login")
        let nextText = String(decoding: try Wire.encoder().encode(next), as: UTF8.self)
        XCTAssertFalse(nextText.contains(password) || nextText.contains("me@example.com"))
    }

    func testTheWholeSignInFromTheAgentsAndTheBrowsersSides() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com"))?.id)
        _ = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        let claim = b.handle(Request(op: "sign-in-claim", signIn: SignInMessage(id: id, tab: SignInTab(active: true, form: true, signedIn: false))),
                             peer: chrome, gate: .browserExtension)
        XCTAssertEqual(claim.signIn?.assigned, true)
        XCTAssertNil(claim.signIn?.open, "the tab is already there")

        func fill(_ field: String, page: String = "https://github.com", peer: PeerInfo? = nil) -> Response {
            b.handle(Request(op: "fill", names: ["web/personal/GITHUB"], page: page, signIn: SignInMessage(id: id, field: field)),
                     peer: peer ?? chrome, gate: .browserExtension)
        }
        XCTAssertEqual(fill("username").values?["web/personal/GITHUB"], "me@example.com")
        XCTAssertEqual(fill("password").values?["web/personal/GITHUB"], password, "the browser gets the value, without asking again")
        XCTAssertFalse(fill("password", peer: safari).ok, "only the browser doing the sign-in")

        let report = b.handle(Request(op: "sign-in-report", signIn: SignInMessage(id: id, status: .signedIn)), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(report.signIn?.status, .signedIn)
        let status = b.handle(Request(op: "sign-in-status", signIn: SignInMessage(id: id, wait: 0)), peer: agent, gate: .commandLineTool)
        try assertNoValue(status)
        XCTAssertEqual(status.signIn?.status, .signedIn)
        XCTAssertEqual(status.signIn?.browser, "Chrome")
        XCTAssertFalse(fill("password").ok, "nothing more is released once it's over")
    }

    /// The path the extensions take: their messages, translated, without the item's name, which they never learn.
    func testTheExtensionMessagesCarryASignInThroughWithoutTheItemsName() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com"))?.id)
        func send(_ m: [String: Any]) -> [String: Any] {
            BrowserExtensionMessages.answer(m, browserName: "Safari") { b.handle($0, peer: safari, gate: .safariExtension) }
        }
        XCTAssertEqual(send(["op": "sign-in-listen"])["ok"] as? Bool, true)
        let pending = try XCTUnwrap(send(["op": "sign-in-next", "wait": 0.0])["pending"] as? [[String: Any]])
        XCTAssertEqual(pending.first?["id"] as? String, id)
        XCTAssertNil(pending.first?["account"], "no item name")
        let claim = send(["op": "sign-in-claim", "id": id, "tab": ["active": true, "form": true, "signedIn": false, "lastUsed": 1.0]])
        XCTAssertEqual(claim["assigned"] as? Bool, true)
        XCTAssertEqual(send(["op": "fill", "signIn": id, "field": "username", "page": "https://github.com"])["value"] as? String, "me@example.com")
        XCTAssertEqual(send(["op": "fill", "signIn": id, "field": "password", "page": "https://github.com"])["value"] as? String, password)
        XCTAssertNil(send(["op": "fill", "signIn": id, "field": "note", "page": "https://github.com"])["value"])
        XCTAssertEqual(send(["op": "sign-in-report", "id": id, "status": "in_progress", "stage": "checking"])["status"] as? String, "in_progress")
        XCTAssertEqual(send(["op": "sign-in-report", "id": id, "status": "site_rejected",
                             "detail": "Incorrect username or password.\nTry again"])["status"] as? String, "site_rejected")
        let status = b.handle(Request(op: "sign-in-status", signIn: SignInMessage(id: id, wait: 0)), peer: agent, gate: .commandLineTool)
        try assertNoValue(status)
        XCTAssertEqual(status.signIn?.detail, "Incorrect username or password. Try again")
        XCTAssertNil(send(["op": "fill", "signIn": id, "field": "password", "page": "https://github.com"])["value"], "over")
    }

    func testAFormFilledWithoutSubmittingWaitsForThePerson() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com", submit: false))?.id)
        let offer = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(offer.signIn?.pending?.first?.submit, false)
        _ = b.handle(Request(op: "sign-in-claim", signIn: SignInMessage(id: id, tab: SignInTab(active: true, form: true, signedIn: false))),
                     peer: chrome, gate: .browserExtension)
        let r = b.handle(Request(op: "sign-in-report", signIn: SignInMessage(id: id, status: .needsYou, reason: "submit")), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(r.signIn?.reason, "submit")
        XCTAssertTrue(r.signIn?.next?.contains("without submitting") == true)
    }

    /// A code, passkey or check: the sign-in waits for the person, tells the app once, brings the tab forward when
    /// asked, and ends signed_in when the page moves on.
    func testAStepOnlyThePersonCanDoWaitsForThemAndEndsSignedIn() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        final class Told: @unchecked Sendable { let lock = NSLock(); var reasons: [String] = [] }
        let told = Told()
        b.signIns.onNeedsYou = { p in told.lock.lock(); told.reasons.append(p.state.reason ?? ""); told.lock.unlock() }
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com"))?.id)
        _ = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        _ = b.handle(Request(op: "sign-in-claim", signIn: SignInMessage(id: id, tab: SignInTab(active: true, form: true, signedIn: false))),
                     peer: chrome, gate: .browserExtension)
        func report(_ status: SignIn.Status, _ reason: String? = nil) -> Response {
            b.handle(Request(op: "sign-in-report", signIn: SignInMessage(id: id, status: status, reason: reason)), peer: chrome, gate: .browserExtension)
        }
        let code = report(.needsYou, "code")
        XCTAssertEqual(code.signIn?.status, .needsYou)
        XCTAssertEqual(code.signIn?.isWaiting, true)
        XCTAssertEqual(code.signIn?.isFinal, false)
        XCTAssertTrue(code.signIn?.next?.contains("signed_in once they do") == true)
        _ = report(.needsYou, "code")
        XCTAssertEqual(told.reasons, ["code"], "the person is told once")
        XCTAssertEqual(report(.needsYou, "timed_out").signIn?.isWaiting, true, "only Pistachio's clock ends a wait")

        XCTAssertEqual(b.signIns.requestFocus(id), "Chrome")
        XCTAssertEqual(b.signIns.next(for: "Safari", seconds: 0).focus, [], "only the browser doing it")
        let next = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(next.signIn?.focus, [id])
        XCTAssertEqual(b.signIns.next(for: "Chrome", seconds: 0).focus, [], "told once")

        XCTAssertEqual(report(.signedIn).signIn?.status, .signedIn)
        let status = b.handle(Request(op: "sign-in-status", signIn: SignInMessage(id: id, wait: 0)), peer: agent, gate: .commandLineTool)
        XCTAssertEqual(status.signIn?.status, .signedIn)
        XCTAssertNil(b.signIns.requestFocus(id), "nothing to bring forward once it's over")
    }

    func testAWaitForThePersonEndsAfterFiveMinutes() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com"))?.id)
        _ = b.handle(Request(op: "sign-in-next", signIn: SignInMessage(wait: 0)), peer: chrome, gate: .browserExtension)
        _ = b.handle(Request(op: "sign-in-claim", signIn: SignInMessage(id: id, tab: SignInTab(active: true, form: true, signedIn: false))),
                     peer: chrome, gate: .browserExtension)
        _ = b.handle(Request(op: "sign-in-report", signIn: SignInMessage(id: id, status: .needsYou, reason: "captcha")), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(b.signIns.get(id, now: Date().addingTimeInterval(SignIn.needsYouTimeout - 30))?.state.isWaiting, true)
        let later = try XCTUnwrap(b.signIns.get(id, now: Date().addingTimeInterval(SignIn.needsYouTimeout + 1)))
        XCTAssertEqual(later.state.status, .needsYou)
        XCTAssertEqual(later.state.reason, "timed_out")
        XCTAssertTrue(later.state.isFinal)
        let message = BrowserExtensionMessages.answer(["op": "sign-in-report", "id": id, "status": "signed_in"], browserName: "Chrome") {
            b.handle($0, peer: chrome, gate: .browserExtension)
        }
        XCTAssertEqual(message["status"] as? String, "needs_you", "a report after the wait ended changes nothing")
        XCTAssertEqual(message["waiting"] as? Bool, false)
    }

    func testAPageOffTheSiteEndsTheSignIn() throws {
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let id = try XCTUnwrap(ask(b, SignInMessage(site: "github.com"))?.id)
        _ = b.handle(Request(op: "sign-in-claim", signIn: SignInMessage(id: id, tab: SignInTab(active: true, form: true, signedIn: false))),
                     peer: chrome, gate: .browserExtension)
        for page in ["https://github.com.evil.example", "http://github.com", "https://gist.example.com"] {
            let r = b.handle(Request(op: "fill", names: ["web/personal/GITHUB"], page: page, signIn: SignInMessage(id: id, field: "password")),
                             peer: chrome, gate: .browserExtension)
            XCTAssertNil(r.values, page)
        }
        XCTAssertEqual(b.signIns.get(id)?.state.status, .blocked)
    }

    func testDenialAndRefusalsInARowPauseSignIns() throws {
        struct Deny: Approver { var method: String { "t" }; func approve(_ r: ApprovalRequest) -> ApprovalDecision { .deny } }
        let b = Broker(store: store, approver: Deny(), logURL: nil)
        for _ in 0..<SignIn.refusalsBeforePause { XCTAssertEqual(ask(b, SignInMessage(site: "github.com"))?.status, .refused) }
        let paused = try XCTUnwrap(ask(b, SignInMessage(site: "github.com")))
        XCTAssertEqual(paused.status, .blocked)
        XCTAssertTrue(paused.next?.contains("refused in a row") == true)
    }

    func testChoosingAnAccountAndHavingNone() throws {
        try login("web/work/GITHUB", user: "me@work.example", url: "https://github.com/login")
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        let choose = try XCTUnwrap(ask(b, SignInMessage(site: "github.com")))
        XCTAssertEqual(choose.status, .chooseAccount)
        XCTAssertEqual(choose.accounts?.map(\.account), ["web/personal/GITHUB", "web/work/GITHUB"])
        XCTAssertEqual(choose.accounts?.map(\.username), ["me@example.com", "me@work.example"])
        XCTAssertEqual(ask(b, SignInMessage(site: "github.com", account: "web/work/GITHUB"))?.status, .inProgress)
        XCTAssertEqual(ask(b, SignInMessage(site: "gitlab.com"))?.isWaitingForLogin, true)
        XCTAssertEqual(ask(b, SignInMessage(site: "gitlab.com", account: "web/work/GITHUB"))?.status, .blocked, "not this item's site")

        let accounts = b.handle(Request(op: "accounts", signIn: SignInMessage(site: "github.com")), peer: agent, gate: .commandLineTool)
        try assertNoValue(accounts)
        XCTAssertEqual(accounts.signIn?.accounts?.count, 2)
    }

    func testOnlyLoginsWithAUserNameAndNeverFromAnExtension() throws {
        try store.save(name: "web/dev/GITHUB_TOKEN", value: password, kind: .token, agentSafe: true, note: "", usedIn: nil, service: nil,
                       fillSites: ["github.com"], username: nil, url: nil)
        let b = Broker(store: store, approver: RecordingApprover(), logURL: nil)
        XCTAssertEqual(ask(b, SignInMessage(site: "github.com", account: "web/dev/GITHUB_TOKEN"))?.status, .blocked, "a token isn't a sign-in")
        try login("web/dev/EXAMPLE", user: nil, url: "https://example.com/login")
        XCTAssertEqual(ask(b, SignInMessage(site: "example.com"))?.status, .noAccount)
        let fromSafari = b.handle(Request(op: "sign-in", signIn: SignInMessage(site: "github.com")), peer: safari, gate: .safariExtension)
        XCTAssertFalse(fromSafari.ok, "the extension gate doesn't offer sign-in")
        let ungated = b.handle(Request(op: "sign-in", signIn: SignInMessage(site: "github.com")), peer: safari)
        XCTAssertFalse(ungated.ok)
    }

    func testASignInGrantSkipsTheTouchButNeverReleasesAValue() throws {
        final class GrantOnce: Approver, @unchecked Sendable {
            var asked = 0
            var method: String { "t" }
            var groupsRequests: Bool { false }
            func approve(_ r: ApprovalRequest) -> ApprovalDecision { asked += 1; return r.action == .signIn ? .grant(GrantChoice(duration: 3600)) : .deny }
        }
        let approver = GrantOnce()
        let b = Broker(store: store, approver: approver, logURL: nil)
        XCTAssertEqual(ask(b, SignInMessage(site: "github.com"))?.status, .inProgress)
        XCTAssertEqual(ask(b, SignInMessage(site: "github.com"))?.status, .inProgress)
        XCTAssertEqual(approver.asked, 1, "the second sign-in uses the grant")
        let g = try XCTUnwrap(b.grants.all().first)
        XCTAssertEqual(g.names, [], "a build that doesn't know sign-in grants matches nothing")
        XCTAssertEqual(g.signIn, ["web/personal/GITHUB"])
        XCTAssertEqual(g.shownNames, ["web/personal/GITHUB"], "shown by its login in the app and pst grants")
        XCTAssertTrue(g.limits.contains("sign in to github.com as web/personal/GITHUB"))
        XCTAssertEqual(g.hosts, ["github.com"])

        // The grant doesn't cover reading the value.
        let get = b.handle(Request(op: "get", names: ["web/personal/GITHUB"]), peer: agent, gate: .commandLineTool)
        XCTAssertEqual(approver.asked, 2, "get still asks")
        XCTAssertNil(get.values?["web/personal/GITHUB"])
        XCTAssertNil(b.grants.covering("web/personal/GITHUB", cwd: "/tmp/shop"), "the sign-in grant doesn't count as a read grant")
        // Nor another site, folder or item.
        XCTAssertNil(b.grants.coveringSignIn("web/personal/GITHUB", host: "gitlab.com", cwd: "/tmp/shop"))
        XCTAssertNil(b.grants.coveringSignIn("web/personal/GITHUB", host: "github.com", cwd: "/tmp/other"))
        XCTAssertNil(b.grants.coveringSignIn("web/work/GITHUB", host: "github.com", cwd: "/tmp/shop"))
    }

    /// Fill grants (Always fill here): made from a fill approval for a login on its host, then used by the extension on
    /// page load with nothing asked, for that login and exact host only.
    func testAlwaysFillHereLetsTheExtensionFillThatLoginOnThatSiteWithoutAsking() throws {
        final class GrantFill: Approver, @unchecked Sendable {
            var requests: [ApprovalRequest] = []
            var method: String { "t" }
            var groupsRequests: Bool { false }
            func approve(_ r: ApprovalRequest) -> ApprovalDecision { requests.append(r); return .grant(GrantChoice(duration: GrantStore.untilRevoked)) }
        }
        let approver = GrantFill()
        let b = Broker(store: store, approver: approver, logURL: nil)
        func autofill(_ page: String, peer: PeerInfo? = nil) -> Response {
            var r = Request(op: "fill", page: page)
            r.autofill = true
            return b.handle(r, peer: peer ?? chrome, gate: .browserExtension)
        }
        XCTAssertFalse(autofill("https://github.com").ok, "no grant yet")
        XCTAssertTrue(approver.requests.isEmpty, "autofill never asks")

        let filled = b.handle(Request(op: "fill", names: ["web/personal/GITHUB"], page: "https://github.com"), peer: chrome, gate: .browserExtension)
        XCTAssertEqual(filled.values?["web/personal/GITHUB"], password)
        let question = try XCTUnwrap(approver.requests.first)
        XCTAssertEqual(question.autofillHost, "github.com")
        XCTAssertTrue(question.canGrant, "an extension has no folder, but a login fill offers Always fill here")
        let g = try XCTUnwrap(b.grants.all().first)
        XCTAssertEqual(g.autofill, ["web/personal/GITHUB"])
        XCTAssertEqual(g.hosts, ["github.com"])
        XCTAssertEqual(g.names, [], "it lets no command read the item")
        XCTAssertNil(g.signIn, "nor an agent sign in")
        XCTAssertEqual(g.place, "github.com")
        XCTAssertNil(b.grants.covering("web/personal/GITHUB", cwd: "/tmp/shop"))
        XCTAssertNil(b.grants.coveringSignIn("web/personal/GITHUB", host: "github.com", cwd: "/tmp/shop"))

        let page = autofill("https://github.com")
        XCTAssertTrue(page.ok)
        XCTAssertEqual(page.values?["web/personal/GITHUB"], password)
        XCTAssertEqual(page.info?["username"], "me@example.com")
        XCTAssertEqual(approver.requests.count, 1, "nothing asked on load")
        XCTAssertTrue(b.handle(Request(op: "fill", page: "https://github.com"), peer: chrome, gate: .browserExtension).values == nil,
                      "without autofill a fill needs a name")
        // Only that exact host, over https, from an extension.
        XCTAssertFalse(autofill("https://gist.github.com").ok)
        XCTAssertFalse(autofill("http://github.com").ok)
        XCTAssertFalse(autofill("https://github.com.evil.example").ok)
        var agentAsking = Request(op: "fill", page: "https://github.com")
        agentAsking.autofill = true
        XCTAssertNil(b.handle(agentAsking, peer: agent, gate: .commandLineTool).values, "not for agents or commands")

        // A second login granted for the site: neither fills on load; the person chooses from the field.
        try login("web/work/GITHUB", user: "work@example.com", url: "https://github.com/login")
        _ = b.handle(Request(op: "fill", names: ["web/work/GITHUB"], page: "https://github.com"), peer: chrome, gate: .browserExtension)
        XCTAssertFalse(autofill("https://github.com").ok)
    }

    func testAFillOfAKeyOffersNoAlwaysFill() throws {
        try store.save(name: "STRIPE_SECRET_KEY", value: password, kind: .key, agentSafe: false, note: "", usedIn: nil, service: "stripe",
                       fillSites: ["dashboard.stripe.com"], username: nil, url: nil)
        let approver = RecordingApprover()
        let b = Broker(store: store, approver: approver, logURL: nil)
        _ = b.handle(Request(op: "fill", names: ["STRIPE_SECRET_KEY"], page: "https://dashboard.stripe.com"), peer: chrome, gate: .browserExtension)
        XCTAssertNil(approver.requests.first?.autofillHost)
        XCTAssertFalse(approver.requests.first?.canGrant ?? true, "keys are filled with an approval every time")
    }

    func testChoosingTheBrowser() throws {
        func pending(_ claims: [String: SignInTab?], browser: String? = nil) -> SignInState {
            var p = SignInRegistry.Pending(id: "x", item: "i", host: "github.com", url: "https://github.com/", submit: true,
                                           browser: browser, asker: "a", caller: "c", created: Date(), deadline: Date().addingTimeInterval(60),
                                           state: SignInState(status: .inProgress))
            p.claims = claims
            SignInRegistry.decide(&p)
            return p.state
        }
        let form = SignInTab(active: false, form: true, signedIn: false)
        let activeForm = SignInTab(active: true, form: true, signedIn: false)
        XCTAssertEqual(pending(["Chrome": form, "Safari": nil]).browser, "Chrome", "the one with the site open")
        XCTAssertEqual(pending(["Chrome": form, "Safari": activeForm]).browser, "Safari", "the active tab wins")
        XCTAssertEqual(pending(["Chrome": form, "Safari": form]).status, .ambiguous)
        XCTAssertEqual(pending(["Chrome": nil]).browser, "Chrome", "the only browser opens a tab")
        XCTAssertEqual(pending(["Chrome": nil, "Safari": nil]).status, .ambiguous)
        XCTAssertEqual(pending([:]).status, .noBrowser)
        XCTAssertEqual(pending(["Chrome": form, "Safari": form], browser: "safari").browser, "Safari")
        XCTAssertEqual(pending(["Chrome": form], browser: "Firefox").status, .noBrowser)
        XCTAssertEqual(pending(["Chrome": SignInTab(active: true, form: false, signedIn: true)]).status, .alreadySignedIn)
    }

    func testWithNoBrowserAnsweringTheAgentHearsSo() throws {
        let r = SignInRegistry()
        let p = r.start(item: "i", host: "github.com", url: "https://github.com/", submit: true, browser: nil, asker: "a", caller: "c",
                        account: "i", now: Date().addingTimeInterval(-SignIn.noAnswer - 1))
        XCTAssertEqual(r.get(p.id)?.state.status, .noBrowser)
        XCTAssertNil(r.unansweredPage(p.id), "it has ended")
    }

    func testEverySignInsEndIsLoggedOnceUnderTheProgramThatAsked() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("sign-in-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        let b = Broker(store: store, approver: RecordingApprover(), logURL: log)
        func lines(_ text: String) throws -> Int {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { $0.contains(text) }.count
        }
        func start(ago: TimeInterval) -> String {
            b.signIns.start(item: "web/personal/GITHUB", host: "github.com", url: "https://github.com/login", submit: true, browser: nil,
                            asker: "a", caller: "c", account: "web/personal/GITHUB",
                            asked: .init(peer: agent, request: Request(op: "sign-in")), now: Date().addingTimeInterval(-ago)).id
        }
        // Noticed hours later, by any request, it is still logged.
        let quiet = start(ago: 7200)
        for _ in 0..<2 { _ = b.handle(Request(op: "status"), peer: safari) }
        XCTAssertEqual(try lines("no_browser (github.com, sign-in \(quiet.prefix(8)))"), 1)
        XCTAssertEqual(try lines("claude"), 1, "under the program that asked, not the one that noticed")
        XCTAssertNil(b.signIns.get(quiet), "gone once logged")

        let slow = start(ago: 0)
        _ = b.signIns.claim(slow, browser: "Safari", tab: nil)
        b.signIns.update(slow) { $0.deadline = Date().addingTimeInterval(-1) }
        _ = b.handle(Request(op: "status"), peer: safari)
        XCTAssertEqual(try lines("timed_out (github.com, sign-in \(slow.prefix(8)))"), 1)

        // One the browser reported is logged by the report alone.
        let done = start(ago: 0)
        _ = b.signIns.claim(done, browser: "Safari", tab: nil)
        _ = b.handle(Request(op: "sign-in-report", signIn: SignInMessage(id: done, status: .signedIn)), peer: safari)
        _ = b.handle(Request(op: "status"), peer: safari)
        XCTAssertEqual(try lines("sign-in \(done.prefix(8))"), 1)
    }

    func testThePageToOpenInSafariWhenItDidNotHear() throws {
        let r = SignInRegistry()
        func start(_ url: String = "https://github.com/login", browser: String? = nil) -> String {
            r.start(item: "i", host: "github.com", url: url, submit: true, browser: browser, asker: "a", caller: "c", account: "i").id
        }
        XCTAssertEqual(r.unansweredPage(start())?.absoluteString, "https://github.com/login")
        XCTAssertNotNil(r.unansweredPage(start(browser: "Safari")))
        XCTAssertNil(r.unansweredPage(start(browser: "chrome")), "another browser was asked for")
        XCTAssertNil(r.unansweredPage(start("http://github.com/login")), "https only")
        XCTAssertNil(r.unansweredPage("unknown"))
        let answered = start()
        _ = r.claim(answered, browser: "Safari", tab: nil)
        XCTAssertNil(r.unansweredPage(answered), "Safari answered")
        XCTAssertLessThan(SignIn.wakeAfterOpening, SignIn.noAnswer, "time to answer after the page opens")
    }

    func testPageTextIsTrimmedAndMasked() {
        XCTAssertEqual(SignIn.trimmed("Incorrect password for s3cret-password-value\n", masking: [password]),
                       "Incorrect password for <concealed by pistachio>")
        XCTAssertEqual(SignIn.trimmed(String(repeating: "x", count: 500), masking: [])?.count, SignIn.detailLimit)
        XCTAssertNil(SignIn.trimmed("   ", masking: []))
    }

    func testTheSignInPageIsTheItemsOwnOnlyOnItsHost() throws {
        let item = try XCTUnwrap(store.info("web/personal/GITHUB"))
        XCTAssertEqual(SignIn.openURL(item: item, host: "github.com"), "https://github.com/login")
        XCTAssertEqual(SignIn.openURL(item: item, host: "example.com"), "https://example.com/")
    }

    /// In a terminal the next step is written for the person there, not for an agent.
    func testTheNextStepInATerminalSpeaksToThePerson() throws {
        let agentOnly = ["Ask the person", "ask the person", "tell the person", "Tell the person", "pistachio_", "Don't retry"]
        func text(_ status: SignIn.Status, id: String? = nil, reason: String? = nil, account: String? = nil, next: String? = nil) -> String? {
            let t = SignInState(id: id, status: status, reason: reason, host: "github.com", account: account, browser: "Safari", next: next).nextInTerminal
            for words in agentOnly { XCTAssertFalse(t?.contains(words) == true, "\(status): \(t ?? "")") }
            return t
        }
        XCTAssertNil(text(.signedIn))
        XCTAssertNil(text(.alreadySignedIn))
        XCTAssertTrue(try XCTUnwrap(text(.noAccount)).contains("https://github.com as the sign-in URL"))
        XCTAssertTrue(try XCTUnwrap(text(.noAccount, account: "A/b/C")).hasPrefix("A/b/C can't sign in"))
        XCTAssertTrue(try XCTUnwrap(text(.needsYou, id: "X1", reason: "code")).hasSuffix("pst sign-in --id X1"))
        XCTAssertTrue(try XCTUnwrap(text(.needsYou, id: "X1", reason: "submit")).contains("submit it there"))
        XCTAssertTrue(try XCTUnwrap(text(.needsYou, id: "X1", reason: "save_login")).contains("press Save in Pistachio's panel"))
        XCTAssertTrue(try XCTUnwrap(text(.needsYou, id: "X1", reason: "sign_in", account: "GH")).hasPrefix("GH is saved."))
        XCTAssertTrue(try XCTUnwrap(text(.needsYou, id: "X1", reason: "timed_out")).contains("stopped waiting"))
        for s in [SignIn.Status.inProgress, .chooseAccount, .ambiguous, .noBrowser, .refused, .siteRejected] { XCTAssertNotNil(text(s)) }
        XCTAssertEqual(text(.blocked, next: "The sign-in page left github.com, so Pistachio stopped. Don't retry; tell the person."),
                       "The sign-in page left github.com, so Pistachio stopped.")
    }

    func testWhatIsAskedAndSuggestedForALogin() {
        XCTAssertEqual(SignIn.site(of: "https://GitHub.com/login"), "github.com")
        for bad in [nil, "", "http://github.com/login", "github.com", "https://"] { XCTAssertNil(SignIn.site(of: bad), bad ?? "nil") }
        XCTAssertEqual(SignIn.passwordPrompt(item: "GITHUB_LOGIN", username: "me", url: "https://github.com/login"), "Password for me at github.com (hidden as you type): ")
        XCTAssertEqual(SignIn.passwordPrompt(item: "GITHUB_LOGIN", username: "", url: nil), "Password for GITHUB_LOGIN (hidden as you type): ")
    }

    /// A tab on the site with no form, such as its home page after signing out: the sign-in page is opened.
    func testATabWithNothingToFillOpensTheSignInPage() throws {
        func claim(_ tab: SignInTab?) throws -> SignInState {
            let r = SignInRegistry(), url = "https://github.com/login"
            let p = r.start(item: "GH", host: "github.com", url: url, submit: true, browser: nil, asker: "a", caller: "c", account: "GH")
            _ = r.next(for: "Safari", seconds: 0)
            return try XCTUnwrap(r.claim(p.id, browser: "Safari", tab: tab))
        }
        for tab in [nil, SignInTab(active: true, form: false, signedIn: false)] {
            let s = try claim(tab)
            XCTAssertEqual(s.assigned, true)
            XCTAssertEqual(s.open, "https://github.com/login")
            XCTAssertEqual(s.stage, "opening")
        }
        let form = try claim(SignInTab(active: true, form: true, signedIn: false))
        XCTAssertNil(form.open)
        XCTAssertEqual(form.stage, "filling")
        let done = try claim(SignInTab(active: true, form: false, signedIn: true))
        XCTAssertNil(done.open)
        XCTAssertEqual(done.status, .alreadySignedIn)
    }
}
