import XCTest
@testable import PistachioCore

final class ItemExpiryTests: XCTestCase {
    final class Asked: Approver, @unchecked Sendable {
        var reasons: [String] = []
        var method: String { "test" }
        var groupsRequests: Bool { false }
        func approve(_ request: ApprovalRequest) -> ApprovalDecision { reasons.append(request.reason); return .once }
    }

    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let store = MemoryStore()
    let versions = MemoryVersionStore()
    let asked = Asked()
    lazy var broker = Broker(store: store, approver: asked, logURL: nil, versions: versions)

    @discardableResult
    func ask(_ request: Request, ok: Bool = true, line: UInt = #line) -> Response {
        let r = broker.handle(request, peer: peer)
        XCTAssertEqual(r.ok, ok, r.error ?? "", line: line)
        return r
    }

    func expires(_ name: String = "KEY") throws -> String? { try store.info(name)?.expires }

    func testOnlyRealDaysAreAccepted() {
        XCTAssertEqual(ItemExpiry.normalize(" 2028-02-29 "), "2028-02-29")
        XCTAssertEqual(ItemExpiry.normalize(""), "")
        for bad in ["2027-02-29", "2027-13-01", "2027-1-31", "27-01-31", "0207-01-31", "31/01/2027", "2027-01-31T00:00", "tomorrow", "2027-01-", "-2027-01-31", "٢٠٢٧-٠١-٣١"] {
            XCTAssertNil(ItemExpiry.normalize(bad), bad)
        }
    }

    func testDaysLeftCountsCalendarDaysWhereYouAre() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // 11 p.m. on 13 March 2027 in Los Angeles, already the 14th in UTC; the clocks change that night.
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-14T07:00:00Z"))
        XCTAssertEqual(ItemExpiry.daysLeft("2027-03-13", now: now, in: zone), 0)
        XCTAssertEqual(ItemExpiry.daysLeft("2027-03-15", now: now, in: zone), 2)
        XCTAssertEqual(ItemExpiry.daysLeft("2027-03-12", now: now, in: zone), -1)
        XCTAssertEqual(ItemExpiry.summary("2027-03-13", now: now, in: zone), "Expires today")
        XCTAssertEqual(ItemExpiry.summary("2027-03-10", now: now, in: zone), "Expired 3 days ago")
    }

    func testReviewWarnsFromTheLeadTimeUntilThePassedDay() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(ItemExpiry.date("2027-01-15", in: utc))
        func item(_ name: String, _ day: String?) -> SecretInfo {
            SecretInfo(name: name, agentSafe: false, note: "", updatedAt: now, expires: day)
        }
        let items = [item("LATER", "2027-01-30"), item("EDGE", "2027-01-29"), item("TODAY", "2027-01-15"),
                     item("PAST", "2027-01-14"), item("LONG_PAST", "2026-06-01"), item("NONE", nil)]
        let found = CredentialHealth.expiring(items, days: 14, now: now, in: utc)
        XCTAssertEqual(found.expired.map(\.name), ["LONG_PAST", "PAST"])
        XCTAssertEqual(found.soon.map(\.name), ["TODAY", "EDGE"])
        let off = CredentialHealth.expiring(items, days: 0, now: now, in: utc)
        XCTAssertTrue(off.expired.isEmpty && off.soon.isEmpty)
    }

    func testSetChangeAndClearWithTheApprovalNamingTheDay() throws {
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one", expires: "2027-01-31"))
        XCTAssertTrue(asked.reasons.last!.contains("set it to expire on 2027-01-31"), asked.reasons.last!)
        XCTAssertEqual(try expires(), "2027-01-31")
        ask(Request(op: "update", names: ["KEY"], note: "billing"))
        XCTAssertEqual(try expires(), "2027-01-31", "another setting leaves it")
        ask(Request(op: "update", names: ["KEY"], expires: "2027-06-30"))
        XCTAssertTrue(asked.reasons.last!.contains("set the expiry date to 2027-06-30"), asked.reasons.last!)
        XCTAssertEqual(try expires(), "2027-06-30")
        ask(Request(op: "update", names: ["KEY"], expires: ""))
        XCTAssertNil(try expires())
        XCTAssertEqual(try store.values(["KEY"]), ["KEY": "fixture-one"])
    }

    func testABadDayIsRefusedBeforeAsking() throws {
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one", expires: "2027-02-30"), ok: false)
        XCTAssertNil(try store.info("KEY"))
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one"))
        let before = asked.reasons.count
        ask(Request(op: "update", names: ["KEY"], expires: "soon"), ok: false)
        XCTAssertEqual(asked.reasons.count, before)
    }

    func testTheDateBelongsToTheValue() throws {
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one", expires: "2027-01-31"))
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one"))
        XCTAssertEqual(try expires(), "2027-01-31", "the same value keeps it")
        ask(Request(op: "import", items: [ImportItem(name: "KEY", value: "fixture-one")], replace: true))
        XCTAssertEqual(try expires(), "2027-01-31")
        ask(Request(op: "import", items: [ImportItem(name: "KEY", value: "fixture-two")], replace: true))
        XCTAssertNil(try expires(), "a new value doesn't inherit the old one's")
        ask(Request(op: "update", names: ["KEY"], expires: "2028-01-31"))

        let old = try XCTUnwrap(try versions.list(item: "KEY").first)
        XCTAssertEqual(old.expires, "2027-01-31")
        ask(Request(op: "restore", version: old.id))
        XCTAssertEqual(try store.values(["KEY"]), ["KEY": "fixture-one"])
        XCTAssertEqual(try expires(), "2027-01-31", "an earlier value brings its own back")
    }

    func testDeleteRestoreMoveCombineAndMigrationKeepIt() throws {
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one", expires: "2027-01-31"))
        ask(Request(op: "rm", names: ["KEY"]))
        ask(Request(op: "restore", version: try XCTUnwrap(try versions.list(item: "KEY").first).id))
        XCTAssertEqual(try expires(), "2027-01-31")
        ask(Request(op: "move", names: ["KEY"], project: "shop", environment: "production"))
        XCTAssertEqual(try expires("shop/production/KEY"), "2027-01-31")

        ask(Request(op: "set", names: ["shop/preview/KEY"], value: "fixture-one", expires: "2026-12-31"))
        ask(Request(op: "combine", names: ["shop/preview/KEY", "shop/production/KEY"], into: "KEY"))
        XCTAssertEqual(try expires(), "2026-12-31", "the earliest")

        try store.save(name: "ADMIN", value: "fixture-password", kind: .login, agentSafe: false, note: "", usedIn: nil, service: nil,
                       fillSites: nil, username: "admin", url: "https://example.test", expires: "2027-05-01")
        let new = MemoryStore()
        XCTAssertTrue(try StoreMigration.move(from: store, to: new).failed.isEmpty)
        let moved = try XCTUnwrap(try new.info("ADMIN"))
        XCTAssertEqual([moved.expires, moved.username, moved.url], ["2027-05-01", "admin", "https://example.test"])
    }

    func testAnExpiredItemIsStillReleased() throws {
        ask(Request(op: "set", names: ["KEY"], value: "fixture-one", agentSafe: true, expires: "2020-01-01"))
        XCTAssertEqual(ask(Request(op: "get", names: ["KEY"])).values, ["KEY": "fixture-one"])
    }

    func testRecordsFromBeforeExpiryDatesStillRead() throws {
        let item = try Wire.decoder().decode(SecretInfo.self, from: Data(#"{"name":"KEY","kind":"token","agentSafe":false,"note":"","updatedAt":"2026-01-01T00:00:00Z"}"#.utf8))
        XCTAssertNil(item.expires)
    }
}
