import XCTest
@testable import PistachioCore

/// #199 and #200: what a grant's limits and an approval are worth once they have to last (a restart, a second copy of
/// Pistachio) and once a reply has to reach its caller. Synthetic items in memory only; no keychain, no real values.
final class GrantDeliveryTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pst", cwd: "/tmp/shop", chain: ["zsh", "claude"])

    /// Memory backing whose saves can be made to fail, as a locked keychain would.
    final class FlakyBacking: GrantBacking, @unchecked Sendable {
        let inner = MemoryGrantBacking()
        private let lock = NSLock()
        private var failing = false
        var failSaves: Bool {
            get { lock.withLock { failing } }
            set { lock.withLock { failing = newValue } }
        }
        func load() -> Data? { inner.load() }
        func save(_ data: Data) -> Bool { failSaves ? false : inner.save(data) }
    }

    func store(_ names: [String], agentSafe: Set<String> = []) throws -> MemoryStore {
        let s = MemoryStore()
        for n in names { try s.save(name: n, value: "fixture-\(n)", kind: .token, agentSafe: agentSafe.contains(n), note: "") }
        return s
    }

    func logURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("grant-delivery-\(UUID().uuidString).jsonl")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: #199, grant durability

    func testUsedReportsWhetherTheUseWasStored() {
        let backing = FlakyBacking()
        let grants = GrantStore(backing: backing)
        let limited = grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 2)
        let open = grants.add(names: ["shop/dev/DB"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        XCTAssertTrue(grants.used([limited.id]))
        backing.failSaves = true
        XCTAssertFalse(grants.used([limited.id]))
        // Nothing to store for a grant without a use limit.
        XCTAssertTrue(grants.used([open.id]))
    }

    func testAOneUseGrantReleasesNothingWhenItsUseCantBeSaved() throws {
        let backing = FlakyBacking()
        let grants = GrantStore(backing: backing)
        grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 1)
        let approver = RecordingApprover()
        let url = logURL()
        let broker = Broker(store: try store(["shop/dev/API"]), approver: approver, logURL: url, grants: grants)
        backing.failSaves = true
        let r = broker.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer)
        XCTAssertFalse(r.ok)
        XCTAssertNil(r.values)
        XCTAssertTrue(approver.requests.isEmpty)
        XCTAssertEqual(Broker.readLog(from: url).last?.decision, "refused (couldn't save the grant's use)")
        // What's stored still shows the use unspent: a restart would honour it once more, which is why nothing went out.
        XCTAssertEqual(GrantStore(backing: backing.inner).all().first?.usesLeft, 1)
    }

    func testAGrantWithoutAUseLimitStillReleasesWhenSavesFail() throws {
        let backing = FlakyBacking()
        let grants = GrantStore(backing: backing)
        grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        let broker = Broker(store: try store(["shop/dev/API"]), approver: FixedApprover(false), logURL: nil, grants: grants)
        backing.failSaves = true
        XCTAssertEqual(broker.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer).values?["shop/dev/API"], "fixture-shop/dev/API")
    }

    func testAOneUseGrantReleasesExactlyOnceAcrossRestartsAndCopies() throws {
        let shared = MemoryGrantBacking()
        GrantStore(backing: shared).add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 1)
        let items = try store(["shop/dev/API"])
        let first = Broker(store: items, approver: FixedApprover(false), logURL: nil, grants: GrantStore(backing: shared))
        let second = Broker(store: items, approver: FixedApprover(false), logURL: nil, grants: GrantStore(backing: shared))
        let restarted = Broker(store: items, approver: FixedApprover(false), logURL: nil, grants: GrantStore(backing: shared))
        let released = [first, second, restarted, first].filter {
            $0.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer).values?["shop/dev/API"] != nil
        }
        XCTAssertEqual(released.count, 1)
    }

    func testConcurrentRequestsShareAOneUseGrantOnce() throws {
        let grants = GrantStore()
        grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 1)
        let broker = Broker(store: try store(["shop/dev/API"]), approver: FixedApprover(false), logURL: nil, grants: grants)
        let lock = NSLock()
        var delivered = 0
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            if broker.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer).values?["shop/dev/API"] != nil {
                lock.withLock { delivered += 1 }
            }
        }
        XCTAssertEqual(delivered, 1)
    }

    func testARevokeThatCantBeSavedEndsTheGrantHereAndSaysSo() throws {
        let backing = FlakyBacking()
        let grants = GrantStore(backing: backing)
        let g = grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        let broker = Broker(store: try store(["shop/dev/API"]), approver: FixedApprover(false), logURL: nil, grants: grants)
        backing.failSaves = true
        let r = broker.handle(Request(op: "revoke", names: [g.id]), peer: peer)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.error?.contains("until Pistachio restarts") == true)
        // Ended in this copy, in memory only...
        XCTAssertNil(grants.covering("shop/dev/API", cwd: "/tmp/shop"))
        XCTAssertNil(broker.handle(Request(op: "get", names: ["shop/dev/API"]), peer: peer).values?["shop/dev/API"])
        // ...while a restart or a second copy still reads it from the store. This is the remaining risk the reply names.
        XCTAssertNotNil(GrantStore(backing: backing.inner).covering("shop/dev/API", cwd: "/tmp/shop"))
    }

    // MARK: #200, from approval to delivery

    func testAReplyWithValuesThatCantBeWrittenIsLoggedAsNotDelivered() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        var nosig: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        close(fds[1])   // the caller hung up while it waited
        defer { close(fds[0]) }
        let url = logURL()
        let broker = Broker(store: MemoryStore(), approver: FixedApprover(true), logURL: url)
        let reply = Response(ok: true, values: ["shop/dev/API": "fixture-value"])
        XCTAssertFalse(broker.deliver(reply, to: fds[0], req: Request(op: "get", names: ["shop/dev/API"]), peer: peer))
        let entry = try XCTUnwrap(Broker.readLog(from: url).last)
        XCTAssertEqual(entry.decision, "not delivered (the caller hung up)")
        XCTAssertEqual(entry.names, ["shop/dev/API"])
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("fixture-value"))
    }

    func testAReplyThatArrivesIsNotLoggedAgain() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        let url = logURL()
        let broker = Broker(store: MemoryStore(), approver: FixedApprover(true), logURL: url)
        let reply = Response(ok: true, values: ["shop/dev/API": "fixture-value"])
        XCTAssertTrue(broker.deliver(reply, to: fds[0], req: Request(op: "get", names: ["shop/dev/API"]), peer: peer))
        XCTAssertTrue(Broker.readLog(from: url).isEmpty)
        XCTAssertEqual(try Wire.decoder().decode(Response.self, from: UnixSocket.readLine(fds[1])).values?["shop/dev/API"], "fixture-value")
    }

    func testAMixedRequestWithADenialReleasesNothingAndSpendsNoUse() throws {
        let grants = GrantStore()
        grants.add(names: ["shop/dev/GRANTED"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 1)
        let items = try store(["shop/dev/SAFE", "shop/dev/GRANTED", "shop/dev/ASKED"], agentSafe: ["shop/dev/SAFE"])
        let broker = Broker(store: items, approver: FixedApprover(false), logURL: nil, grants: grants)
        let r = broker.handle(Request(op: "get", names: ["shop/dev/SAFE", "shop/dev/GRANTED", "shop/dev/ASKED"]), peer: peer)
        XCTAssertEqual(r.values ?? [:], [:])
        XCTAssertEqual(r.denied, ["shop/dev/ASKED"])
        XCTAssertEqual(grants.all().first?.usesLeft, 1)
    }

    /// Revokes the grant while the person is being asked about another item, then refuses whatever it's asked next.
    final class RevokingApprover: Approver, @unchecked Sendable {
        var method: String { "test" }
        var onFirst: () -> Void = {}
        private(set) var asked: [[String]] = []
        func approve(_ request: ApprovalRequest) -> ApprovalDecision {
            asked.append(request.names.sorted())
            if asked.count == 1 { onFirst(); return .once }
            return .deny
        }
    }

    func testAGrantRevokedWhileAnApprovalWaitsNoLongerReleases() throws {
        let grants = GrantStore()
        let g = grants.add(names: ["shop/dev/GRANTED"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        let approver = RevokingApprover()
        approver.onFirst = { grants.revoke(g.id) }
        let broker = Broker(store: try store(["shop/dev/GRANTED", "shop/dev/ASKED"]), approver: approver, logURL: nil, grants: grants)
        let r = broker.handle(Request(op: "get", names: ["shop/dev/GRANTED", "shop/dev/ASKED"]), peer: peer)
        XCTAssertNil(r.values?["shop/dev/GRANTED"])
        // The approval was for ASKED alone; with the grant gone the request asks about both, and that answer decides.
        XCTAssertEqual(approver.asked, [["shop/dev/ASKED"], ["shop/dev/ASKED", "shop/dev/GRANTED"]])
    }
}
