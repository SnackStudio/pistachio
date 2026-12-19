import XCTest
@testable import PistachioCore

final class CredentialHealthTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func days(_ n: Double) -> Date { now.addingTimeInterval(-n * 86400) }
    func item(_ name: String, _ kind: ItemKind = .token, changed: Double) -> SecretInfo {
        SecretInfo(name: name, kind: kind, agentSafe: false, note: "", updatedAt: days(changed))
    }
    func entry(_ op: String, _ names: [String], _ decision: String, at d: Double) -> Broker.LogEntry {
        Broker.LogEntry(time: days(d), op: op, names: names, decision: decision, chain: ["zsh"], cwd: "/tmp")
    }

    func testAgentSafeProductionItemsAndPasswordsAreRisky() {
        func item(_ name: String, _ kind: ItemKind, safe: Bool = true) -> SecretInfo {
            SecretInfo(name: name, kind: kind, agentSafe: safe, note: "", updatedAt: now)
        }
        let items = [item("shop/production/API_KEY", .token), item("shop/vercel.production/API_KEY", .token),
                     item("shop/development/DATABASE_URL", .password), item("shop/development/SITE", .login),
                     // Not risky: asks already, isn't a secret, or is a development token.
                     item("shop/production/DATABASE_URL", .password, safe: false), item("shop/production/HOST", .value),
                     item("shop/development/API_KEY", .token), item("SHARED_TOKEN", .token)]
        XCTAssertEqual(CredentialHealth.riskyAgentSafe(items).map(\.name),
                       ["shop/production/API_KEY", "shop/vercel.production/API_KEY", "shop/development/DATABASE_URL", "shop/development/SITE"])
    }

    func testLastReleaseCountsOnlyValuesHandedOut() {
        let log = [entry("get", ["A"], "approved", at: 50), entry("get", ["A"], "denied", at: 10),
                   entry("list", ["A"], "allowed", at: 5), entry("fill", ["B"], "allowed (agent-safe)", at: 3),
                   entry("get", ["A"], "approved (grant g-1 1h)", at: 20)]
        let last = CredentialHealth.lastReleases(log)
        XCTAssertEqual(last["A"], days(20))
        XCTAssertEqual(last["B"], days(3))
    }

    func testUnusedNeedsALogThatReachesBackFarEnough() {
        let items = [item("OLD_UNUSED", changed: 200), item("OLD_USED", changed: 200), item("NEW", changed: 10),
                     item("HOST", .value, changed: 200)]
        let last = ["OLD_USED": days(5)]
        XCTAssertEqual(CredentialHealth.unused(items, lastReleases: last, logStart: days(120), days: 90, now: now)?.map(\.name),
                       ["OLD_UNUSED"])
        XCTAssertNil(CredentialHealth.unused(items, lastReleases: last, logStart: days(30), days: 90, now: now),
                     "a log started 30 days ago can't show 90 days of no use")
        XCTAssertNil(CredentialHealth.unused(items, lastReleases: last, logStart: nil, days: 90, now: now))
        XCTAssertEqual(CredentialHealth.unused(items, lastReleases: last, logStart: days(120), days: 0, now: now)?.count, 0, "off")
    }

    func testOldIsSecretsUnchangedForMonths() {
        let items = [item("ANCIENT", changed: 400), item("RECENT", changed: 30), item("HOST", .value, changed: 400)]
        XCTAssertEqual(CredentialHealth.old(items, months: 12, now: now).map(\.name), ["ANCIENT"])
        XCTAssertEqual(CredentialHealth.old(items, months: 0, now: now).count, 0, "off")
    }

    func testOrphansAndMissingReferences() {
        let items = [item("shop/dev/USED", changed: 1), item("shop/dev/LOOSE", changed: 1), item("SHARED", changed: 1)]
        let records = [EnvironmentRecord(scope: "shop/dev", variables: ["API": .credential("shop/dev/USED"),
                                                                         "S": .credential("SHARED"),
                                                                         "GONE": .credential("shop/dev/DELETED"),
                                                                         "PORT": .literal("3000")])]
        let result = CredentialHealth.orphans(items, records: records)
        XCTAssertEqual(result.unreferenced.map(\.name), ["shop/dev/LOOSE"])
        XCTAssertEqual(result.missing.map { "\($0.scope) \($0.name) \($0.item)" }, ["shop/dev GONE shop/dev/DELETED"])
    }

    func testNothingIsOrphanedBeforeRecordsExist() {
        let items = [item("shop/dev/A", changed: 1), item("site/prod/B", changed: 1), item("SHARED", changed: 1)]
        XCTAssertEqual(CredentialHealth.orphans(items, records: []).unreferenced.count, 0)
        let onlyShop = [EnvironmentRecord(scope: "shop/dev")]
        XCTAssertEqual(CredentialHealth.orphans(items, records: onlyShop).unreferenced.map(\.name), ["shop/dev/A", "SHARED"],
                       "site/prod has no record, so B isn't judged")
    }
}
