import XCTest
@testable import PistachioCore

final class RotationImpactTests: XCTestCase {
    let pushedAt = Date(timeIntervalSince1970: 1_800_000_000)
    func item(_ name: String) -> SecretInfo { SecretInfo(name: name, agentSafe: false, note: "", updatedAt: pushedAt, usedIn: ["/tmp/shop/.env"]) }
    func link(_ scope: String, _ id: String, pushed: [String: Date] = [:]) -> RemoteLink {
        RemoteLink(id: id, scope: scope, target: RemoteTarget(service: .fly, app: id), pushed: pushed)
    }

    func testASharedItemReachesEveryEnvironmentThatNamesIt() {
        let records = [
            EnvironmentRecord(scope: "shop/production", variables: ["OPENAI_KEY": .credential("OPENAI"), "PORT": .literal("OPENAI")], legacyChecked: true),
            EnvironmentRecord(scope: "blog/production", variables: ["AI": .credential("OPENAI"), "AI_2": .credential("OPENAI")], legacyChecked: true),
            EnvironmentRecord(scope: "site/preview", variables: ["KEY": .credential("OPENAI")], inferred: ["KEY"], legacyChecked: true),
            EnvironmentRecord(scope: "other/production", variables: ["KEY": .credential("OPENAI_OTHER")], legacyChecked: true),
        ]
        let links = [link("shop/production", "shop", pushed: ["OPENAI": pushedAt]), link("blog/production", "blog"),
                     link("site/preview", "site"), link("other/production", "other"), link("old/production", "old", pushed: ["OPENAI": pushedAt])]
        let impact = RotationImpact(of: item("OPENAI"), records: records, links: links)
        XCTAssertEqual(impact.uses.map { "\($0.scope) \($0.variable) \($0.unconfirmed)" },
                       ["blog/production AI false", "blog/production AI_2 false", "shop/production OPENAI_KEY false", "site/preview KEY true"])
        XCTAssertEqual(impact.remotes.map(\.link.id), ["blog", "old", "shop"], "an unconfirmed variable isn't pushed")
        XCTAssertEqual(impact.remotes.map(\.sends), [true, false, true], "an old copy that nothing sends any more")
        XCTAssertEqual(impact.remotes.map(\.pushed), [nil, pushedAt, pushedAt])
        XCTAssertEqual(impact.references, ["/tmp/shop/.env"])

        let pushes = RotationImpact.pushes([impact, RotationImpact(of: item("shop/production/DB"), records: [], links: links)])
        XCTAssertEqual(pushes.map(\.scope), ["blog/production", "shop/production"])
        XCTAssertEqual(pushes.map(\.items), [["OPENAI"], ["OPENAI", "shop/production/DB"]])
    }

    func testAnItemsOwnEnvironmentUsesItAsAPushDoes() throws {
        let own = item("shop/production/DB")
        func uses(_ record: EnvironmentRecord?) -> [String] { RotationImpact.uses(of: own, records: record.map { [$0] } ?? []).map(\.variable) }
        XCTAssertEqual(uses(nil), ["DB"])
        XCTAssertEqual(uses(EnvironmentRecord(scope: "shop/production")), ["DB"])
        XCTAssertEqual(uses(EnvironmentRecord(scope: "shop/production", legacyChecked: true)), [], "a checked record leaves it out")
        XCTAssertEqual(uses(EnvironmentRecord(scope: "shop/production", variables: ["DB": .literal("x")])), [], "the name is taken")
        XCTAssertEqual(uses(EnvironmentRecord(scope: "shop/production", variables: ["URL": .credential("shop/production/DB")], legacyChecked: true)), ["URL"])

        // The broker's own list for a push agrees in each case.
        for record in [nil, EnvironmentRecord(scope: "shop/production"), EnvironmentRecord(scope: "shop/production", legacyChecked: true),
                       EnvironmentRecord(scope: "shop/production", variables: ["DB": .literal("x")]),
                       EnvironmentRecord(scope: "shop/production", variables: ["URL": .credential("shop/production/DB")], legacyChecked: true)] {
            let store = MemoryStore(), records = MemoryEnvironmentStore()
            try store.save(name: "shop/production/DB", value: "fixture-db", kind: .token, agentSafe: false, note: "")
            if let record { try records.save(record) }
            let broker = Broker(store: store, approver: FixedApprover(true), logURL: nil, records: records)
            XCTAssertEqual(try broker.pushEntries("shop/production").filter { $0.item == own.name }.map(\.name), uses(record))
        }
    }

    func testExportsAndGrantsThatCoverTheItem() {
        let log = [Broker.LogEntry(time: pushedAt, op: "export", names: ["shop/production/DB"], decision: "approved (plain text to /tmp/out.env)", chain: [], cwd: "/tmp"),
                   Broker.LogEntry(time: pushedAt, op: "export", names: ["OTHER"], decision: "approved (plain text to /tmp/other.env)", chain: [], cwd: "/tmp")]
        let grants = [Grant(id: "g-1", names: ["shop/*"], folder: "/tmp", expires: .distantFuture, createdBy: "zsh"),
                      Grant(id: "g-2", names: ["blog/*"], folder: "/tmp", expires: .distantFuture, createdBy: "zsh")]
        let impact = RotationImpact(of: item("shop/production/DB"), records: [], links: [], grants: grants, log: log)
        XCTAssertEqual(impact.exports.map(\.path), ["/tmp/out.env"])
        XCTAssertEqual(impact.grants.map(\.id), ["g-1"])
    }
}
