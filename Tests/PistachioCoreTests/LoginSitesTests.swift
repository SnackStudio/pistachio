import Foundation
import XCTest
@testable import PistachioCore

/// Saving a sign-in from its page (#204): where the extension may offer, and what it may save.
final class LoginSitesTests: XCTestCase {
    private let password = "s3cret-password-value"
    private var store = MemoryStore()
    private let agent = PeerInfo(pid: 4242, path: "/Users/me/.local/bin/pst", cwd: "/tmp/shop", chain: ["pst"], isPistachioTool: true)
    private var safari: PeerInfo {
        var p = PeerInfo(pid: 78, path: "/Applications/Pistachio.app/Contents/PlugIns/PistachioSafari.appex", cwd: "/", chain: [])
        p.isSafariExtension = true
        return p
    }

    override func setUp() { store = MemoryStore() }

    private func broker(_ allow: Bool = true) -> Broker { Broker(store: store, approver: FixedApprover(allow), logURL: nil) }

    private func send(_ b: Broker, _ m: [String: Any]) -> [String: Any] {
        BrowserExtensionMessages.answer(m, browserName: "Safari") { b.handle($0, peer: safari, gate: .safariExtension) }
    }
    private func offer(_ b: Broker, _ page: String) -> String? { send(b, ["op": "login-offer", "page": page])["offer"] as? String }
    private func signIn(_ b: Broker, _ site: String) -> SignInState? {
        b.handle(Request(op: "sign-in", origin: "mcp", signIn: SignInMessage(site: site)), peer: agent, gate: .commandLineTool).signIn
    }

    func testOffersOnlyWhereAnAgentFoundNoLoginOrYouListedTheSite() throws {
        let b = broker()
        XCTAssertNil(offer(b, "https://github.com"), "silent until something asks")
        XCTAssertEqual(signIn(b, "github.com")?.status, .noAccount)
        XCTAssertEqual(offer(b, "https://github.com"), "save")
        XCTAssertNil(offer(b, "https://gitlab.com"))
        XCTAssertNil(offer(b, "https://github.com.evil.example"))
        XCTAssertNil(offer(b, "http://github.com"))
        b.loginSites.change { $0.offer("gitlab.com") }
        XCTAssertEqual(offer(b, "https://gitlab.com"), "save")
        try store.save(name: "GL", value: password, kind: .login, agentSafe: false, note: "", usedIn: nil, service: nil,
                       fillSites: nil, username: "me", url: "https://gitlab.com/users/sign_in")
        XCTAssertNil(offer(b, "https://gitlab.com"), "it has a login now")
    }

    func testAnOfferLastsADay() {
        let r = SignInRegistry(), then = Date()
        r.noteNoAccount(host: "github.com", now: then)
        XCTAssertEqual(r.wantedSite(for: "github.com", now: then.addingTimeInterval(86_000)), "github.com")
        XCTAssertNil(r.wantedSite(for: "github.com", now: then.addingTimeInterval(86_500)))
    }

    func testSavingKeepsTheLoginAndTheAgentCanThenSignIn() throws {
        let b = broker()
        _ = signIn(b, "github.com")
        let name = try XCTUnwrap(send(b, ["op": "login-offer", "page": "https://github.com"])["id"] as? String)
        XCTAssertEqual(name, "GITHUB_LOGIN")
        var m: [String: Any] = ["op": "login-save", "id": name, "username": "me", "password": password,
                                "page": "https://github.com", "url": "https://github.com/login"]
        XCTAssertEqual(send(b, m)["ok"] as? Bool, true)
        let info = try XCTUnwrap(store.info(name))
        XCTAssertEqual([info.kind.rawValue, info.username, info.url], ["login", "me", "https://github.com/login"])
        XCTAssertFalse(info.agentSafe)
        XCTAssertEqual(try store.values([name])[name], password)
        XCTAssertNil(offer(b, "https://github.com"))
        XCTAssertEqual(signIn(b, "github.com")?.status, .inProgress)
        m["password"] = "another"
        XCTAssertEqual(send(b, m)["ok"] as? Bool, false, "a save never replaces an item")
        XCTAssertEqual(try store.values([name])[name], password)
    }

    func testNothingIsSavedWithoutApprovalAUserNameOrThePagesOwnAddress() throws {
        let m: [String: Any] = ["op": "login-save", "id": "X_LOGIN", "username": "me", "password": password,
                                "page": "https://github.com", "url": "https://github.com/login"]
        XCTAssertEqual(send(broker(false), m)["ok"] as? Bool, false)
        for (key, value) in [("username", " "), ("password", ""), ("url", "https://evil.example/login"), ("page", "http://github.com"), ("id", "")] {
            let answer = send(broker(), m.merging([key: value]) { $1 })
            XCTAssertEqual(answer["ok"] as? Bool, false, key)
            XCTAssertFalse("\(answer)".contains(password), key)
        }
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testALoginSavedOnASubdomainCoversTheSiteTheAgentAskedFor() throws {
        let b = broker()
        _ = signIn(b, "google.com")
        XCTAssertEqual(offer(b, "https://accounts.google.com"), "save")
        XCTAssertEqual(send(b, ["op": "login-save", "id": "GOOGLE_LOGIN", "username": "me", "password": password,
                                "page": "https://accounts.google.com", "url": "https://accounts.google.com/"])["ok"] as? Bool, true)
        XCTAssertEqual(try store.info("GOOGLE_LOGIN")?.fillSites, ["google.com"])
        XCTAssertEqual(signIn(b, "google.com")?.status, .inProgress)
    }

    func testARefusedPasswordIsOfferedAnUpdateForThatUserOnly() throws {
        try store.save(name: "GH", value: "old", kind: .login, agentSafe: false, note: "mine", usedIn: nil, service: nil,
                       fillSites: nil, username: "me", url: "https://github.com/login")
        let b = broker()
        let id = try XCTUnwrap(signIn(b, "github.com")?.id)
        _ = send(b, ["op": "sign-in-next", "wait": 0.0])
        _ = send(b, ["op": "sign-in-claim", "id": id, "tab": ["active": true, "form": true, "signedIn": false]])
        XCTAssertNil(offer(b, "https://github.com"))
        _ = send(b, ["op": "sign-in-report", "id": id, "status": "site_rejected", "detail": "Incorrect password."])
        let asked = send(b, ["op": "login-offer", "page": "https://github.com"])
        XCTAssertEqual([asked["offer"] as? String, asked["id"] as? String, asked["username"] as? String], ["update", "GH", "me"])
        var m: [String: Any] = ["op": "login-save", "id": "GH", "username": "someone-else", "password": password, "update": true, "page": "https://github.com"]
        XCTAssertEqual(send(b, m)["ok"] as? Bool, false)
        XCTAssertEqual(try store.values(["GH"])["GH"], "old")
        m["username"] = "Me"
        XCTAssertEqual(send(b, m)["ok"] as? Bool, true)
        XCTAssertEqual(try store.values(["GH"])["GH"], password)
        XCTAssertEqual([try store.info("GH")?.username, try store.info("GH")?.note], ["me", "mine"])
        XCTAssertNil(offer(b, "https://github.com"))
    }

    func testNotNowAndNever() {
        let b = broker()
        _ = signIn(b, "github.com")
        _ = send(b, ["op": "login-decline", "page": "https://github.com"])
        XCTAssertNil(offer(b, "https://github.com"))
        _ = signIn(b, "github.com")
        XCTAssertEqual(offer(b, "https://github.com"), "save", "asked again")
        _ = send(b, ["op": "login-decline", "page": "https://github.com", "never": true])
        _ = signIn(b, "github.com")
        XCTAssertNil(offer(b, "https://github.com"))
        XCTAssertEqual(b.loginSites.sites.never, ["github.com"])
        b.loginSites.change { $0.offer("github.com") }
        XCTAssertEqual(offer(b, "https://github.com"), "save", "listing it again wins")
    }

    func testOnlyTheExtensionMayAsk() {
        for op in ["login-offer", "login-decline"] {
            XCTAssertFalse(broker().handle(Request(op: op, page: "https://github.com"), peer: agent, gate: .commandLineTool).ok, op)
        }
    }

    func testNamesHostsAndKeeping() throws {
        XCTAssertEqual(LoginSites.itemName(for: "github.com", taken: ["GITHUB_LOGIN"]), "GITHUB_LOGIN_2")
        XCTAssertEqual(LoginSites.itemName(for: "accounts.google.com", taken: []), "GOOGLE_LOGIN")
        XCTAssertEqual(LoginSites.itemName(for: "my-site.vercel.app", taken: []), "MY_SITE_VERCEL_LOGIN")
        XCTAssertEqual(LoginSites.itemName(for: "1password.com", taken: []), "SITE_1PASSWORD_LOGIN")
        XCTAssertEqual(LoginSites.host(" https://GitHub.com/login "), "github.com")
        for bad in ["", "localhost", "not a site", "https://me:pw@github.com"] { XCTAssertNil(LoginSites.host(bad), bad) }
        let suite = "pistachio-login-sites-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LoginSiteStore(defaults: defaults).change { $0.offer("github.com"); $0.decline("bank.example") }
        XCTAssertEqual(LoginSiteStore(defaults: defaults).sites, LoginSites(offered: ["github.com"], never: ["bank.example"]))
    }
}
