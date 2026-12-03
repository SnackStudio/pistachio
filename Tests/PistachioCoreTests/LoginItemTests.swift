import XCTest
@testable import PistachioCore

final class LoginItemTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/latchkey", cwd: "/tmp/project", chain: ["zsh"])

    func makeBroker() -> (Broker, MemoryStore) {
        let store = MemoryStore()
        return (Broker(store: store, approver: FixedApprover(true), logURL: nil), store)
    }

    func testSetKeepsUserNameAndURLAndUpdateClearsThem() throws {
        let (b, store) = makeBroker()
        XCTAssertTrue(b.handle(Request(op: "set", names: ["shop/development/ADMIN"], value: "fixture-password", kind: .login,
                                       username: "admin@example.test", url: "https://shop.example.test/login"), peer: peer).ok)
        var info = try XCTUnwrap(try store.info("shop/development/ADMIN"))
        XCTAssertEqual(info.kind, .login)
        XCTAssertEqual(info.username, "admin@example.test")
        XCTAssertEqual(info.url, "https://shop.example.test/login")

        // A new value keeps them; an empty update clears one and leaves the other.
        XCTAssertTrue(b.handle(Request(op: "set", names: ["shop/development/ADMIN"], value: "fixture-password-2"), peer: peer).ok)
        XCTAssertTrue(b.handle(Request(op: "update", names: ["shop/development/ADMIN"], url: ""), peer: peer).ok)
        info = try XCTUnwrap(try store.info("shop/development/ADMIN"))
        XCTAssertEqual(info.username, "admin@example.test")
        XCTAssertNil(info.url)
        XCTAssertEqual(try store.values(["shop/development/ADMIN"]), ["shop/development/ADMIN": "fixture-password-2"])
    }

    func testUserNameAndURLAreListedNeverTheValue() throws {
        let (b, _) = makeBroker()
        _ = b.handle(Request(op: "set", names: ["ADMIN"], value: "fixture-password", kind: .login, username: "admin"), peer: peer)
        let listed = try XCTUnwrap(b.handle(Request(op: "list"), peer: peer).secrets?.first)
        XCTAssertEqual(listed.username, "admin")
        let json = String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
        XCTAssertFalse(json.contains("fixture-password"))
    }

    func testMoveAndRestoreKeepLoginFields() throws {
        let (b, store) = makeBroker()
        _ = b.handle(Request(op: "set", names: ["ADMIN"], value: "fixture-password", kind: .login,
                             username: "admin", url: "https://example.test"), peer: peer)
        XCTAssertTrue(b.handle(Request(op: "move", names: ["ADMIN"], project: "shop", environment: "production"), peer: peer).ok)
        let moved = try XCTUnwrap(try store.info("shop/production/ADMIN"))
        XCTAssertEqual(moved.username, "admin")
        XCTAssertEqual(moved.url, "https://example.test")
    }

    func testRefusesSignInPagesThatArentWebAddresses() throws {
        let (b, store) = makeBroker()
        for bad in ["ftp://example.test", "example.test", "https://user:pw@example.test", "javascript:alert(1)"] {
            let r = b.handle(Request(op: "set", names: ["ADMIN"], value: "fixture-password", kind: .login, url: bad), peer: peer)
            XCTAssertFalse(r.ok, bad)
            XCTAssertNotNil(Services.loginURLProblem(bad), bad)
        }
        XCTAssertNil(try store.info("ADMIN"))
        XCTAssertNil(Services.loginURLProblem("http://localhost:3000/login"))
        XCTAssertNil(Services.loginURLProblem(""))
        XCTAssertNil(Services.loginURLProblem(nil))
    }

    func testSafariFillsALoginOnlyOnItsSignInSite() {
        let login = SecretInfo(name: "ADMIN", kind: .login, agentSafe: false, note: "", updatedAt: Date(),
                               url: "https://shop.example.test/login")
        XCTAssertTrue(Services.mayFill(origin: "https://shop.example.test", item: login))
        XCTAssertTrue(Services.mayFill(origin: "https://eu.shop.example.test", item: login))
        XCTAssertFalse(Services.mayFill(origin: "https://example.test", item: login))
        XCTAssertFalse(Services.mayFill(origin: "https://vercel.com", item: login), "not the deployment platforms")
        XCTAssertFalse(Services.mayFill(origin: "http://shop.example.test", item: login), "https only")

        var noURL = login
        noURL.url = nil
        XCTAssertFalse(Services.mayFill(origin: "https://shop.example.test", item: noURL))

        var sites = login
        sites.fillSites = ["admin.example.test"]
        XCTAssertTrue(Services.mayFill(origin: "https://admin.example.test", item: sites))
        XCTAssertFalse(Services.mayFill(origin: "https://shop.example.test", item: sites), "its own fill sites win")
    }

    func testNotesAreSecretAndMultiline() {
        XCTAssertTrue(ItemKind.note.isSecret)
        XCTAssertTrue(ItemKind.note.isMultiline)
        XCTAssertTrue(ItemKind.login.isSecret)
        XCTAssertFalse(ItemKind.login.isMultiline)
    }
}
