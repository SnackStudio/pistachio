import XCTest
@testable import PistachioCore

/// #181, level one: two copies of Pistachio (a direct download and an App Store or TestFlight copy) running at once
/// share the keychain access group. These tests give two stores one shared backing, as the keychain would, and check
/// what each copy sees after the other writes. The grant cases were wrong until GrantStore reloaded before every read
/// and change; they stay as regression tests.
final class TwoBrokerTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pst", cwd: "/tmp/shop", chain: ["zsh"])

    // MARK: grants (each GrantStore reloads the shared backing before every read and change)

    func testAGrantAddedInOneCopySurvivesTheOthersWrite() {
        let shared = MemoryGrantBacking()
        let direct = GrantStore(backing: shared), store = GrantStore(backing: shared)
        direct.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "direct")
        store.add(names: ["shop/dev/DB"], folder: "/tmp/shop", duration: 3600, createdBy: "store")
        let stored = GrantStore(backing: shared).all().flatMap(\.names)
        XCTAssertEqual(Set(stored), ["shop/dev/API", "shop/dev/DB"])
    }

    func testAGrantRevokedInOneCopyStopsInTheOther() {
        let shared = MemoryGrantBacking()
        let direct = GrantStore(backing: shared)
        let grant = direct.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "direct")
        let store = GrantStore(backing: shared)   // starts after the grant exists
        XCTAssertNotNil(store.covering("shop/dev/API", cwd: "/tmp/shop"))
        direct.revoke(grant.id)
        XCTAssertNil(store.covering("shop/dev/API", cwd: "/tmp/shop"))
    }

    func testASingleUseGrantIsUsedOnceAcrossBothCopies() {
        let shared = MemoryGrantBacking()
        let direct = GrantStore(backing: shared)
        let grant = direct.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "direct", uses: 1)
        let store = GrantStore(backing: shared)
        direct.used([grant.id])
        XCTAssertNil(store.covering("shop/dev/API", cwd: "/tmp/shop"))
    }

    // MARK: items (one shared store; the real KeychainStore reads metadata, merges, then updates)

    func testSettingsChangedInEachCopyBothSurvive() throws {
        let shared = MemoryStore()
        try shared.save(name: "shop/dev/API", value: "fixture-value", kind: .token, agentSafe: false, note: "")
        let direct = Broker(store: shared, approver: FixedApprover(true), logURL: nil)
        let store = Broker(store: shared, approver: FixedApprover(true), logURL: nil)
        XCTAssertTrue(direct.handle(Request(op: "update", names: ["shop/dev/API"], note: "from direct"), peer: peer).ok)
        XCTAssertTrue(store.handle(Request(op: "update", names: ["shop/dev/API"], service: "Stripe"), peer: peer).ok)
        let info = try XCTUnwrap(try shared.info("shop/dev/API"))
        // Sequential updates through one store keep both. Concurrent ones against the keychain are level two in #181,
        // since MemoryStore's save is atomic and can't show a read-modify-write race.
        XCTAssertEqual(info.note, "from direct")
        XCTAssertEqual(info.service, "Stripe")
    }

    func testAValueChangedInOneCopyIsReadByTheOther() throws {
        let shared = MemoryStore()
        try shared.save(name: "shop/dev/API", value: "fixture-old", kind: .token, agentSafe: true, note: "")
        let direct = Broker(store: shared, approver: FixedApprover(true), logURL: nil)
        let store = Broker(store: shared, approver: FixedApprover(true), logURL: nil)
        XCTAssertTrue(direct.handle(Request(op: "set", names: ["shop/dev/API"], value: "fixture-new"), peer: peer).ok)
        XCTAssertEqual(store.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer).values?["shop/dev/API"], "fixture-new")
    }

    // MARK: one read of the grant list per pass of a request

    final class CountingBacking: GrantBacking, @unchecked Sendable {
        let inner = MemoryGrantBacking()
        private let lock = NSLock()
        private var count = 0
        var loads: Int { lock.withLock { count } }
        func load() -> Data? { lock.withLock { count += 1 }; return inner.load() }
        func save(_ data: Data) -> Bool { inner.save(data) }
    }

    func testARequestReadsTheGrantListOncePerPass() throws {
        let store = MemoryStore()
        let names = (0..<20).map { "shop/dev/K\($0)" }
        for n in names { try store.save(name: n, value: "fixture-\(n)", kind: .token, agentSafe: false, note: "") }
        let backing = CountingBacking()
        let grants = GrantStore(backing: backing)
        grants.add(names: names, folder: "/tmp/shop", duration: 3600, createdBy: "t")
        let broker = Broker(store: store, approver: FixedApprover(false), logURL: nil, grants: grants)
        let before = backing.loads
        let r = broker.handle(Request(op: "get", names: names), peer: peer)
        XCTAssertEqual(r.values?.count, 20, "all 20 released under the grant, with no approval")
        XCTAssertEqual(backing.loads - before, 1, "one read for the request's one pass, not one per item")
        // Outside a request, each call still reads the list, so a second copy's change is seen (TwoBrokerTests above).
        _ = grants.covering(names[0], cwd: "/tmp/shop")
        XCTAssertEqual(backing.loads - before, 2)
    }
}
