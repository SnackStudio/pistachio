import XCTest
@testable import PistachioCore

/// Removing variables at a linked service that an environment no longer sends (`push-remove`).
final class RemoteRemovalTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/production"
    let github = RemoteTarget(service: .github, repo: "me/shop")

    /// DB is in the environment; OLD was pushed from it and is gone now; MANUAL is only at the service.
    func make(_ decision: ApprovalDecision = .once, target: RemoteTarget? = nil, allowsPush: Bool = true,
              list: String = #"[{"name":"DB"},{"name":"OLD"},{"name":"MANUAL"}]"#) throws -> (Broker, FakeRunner, CountingDecisions, RemoteLink) {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeRunner(), approver = CountingDecisions(decision)
        try store.save(name: "\(scope)/DB", value: "db-secret", kind: .password, agentSafe: false, note: "")
        let link = RemoteLink(scope: scope, target: target ?? github, pushed: ["\(scope)/DB": Date(), "\(scope)/OLD": Date()])
        try remotes.save(link)
        runner.listOutput = list
        return (Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: runner, allowsPush: allowsPush), runner, approver, link)
    }

    func remove(_ b: Broker, _ link: RemoteLink, only: [String]? = nil) -> Response {
        b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: only), peer: peer)
    }

    func deletions(_ r: FakeRunner) -> [RemoteCommand] { r.ran.filter { $0.args.contains("delete") || $0.args.contains("remove") || $0.args.contains("unset") } }

    func testCommandsRemoveFromOneEnvironmentOnlyAndNeverTakeAnOptionAsAName() {
        XCTAssertEqual(RemoteTarget(service: .vercel, project: "shop", environment: "preview", branch: "x").removeCommand("A")?.args,
                       ["env", "remove", "A", "--environment", "preview", "--yes", "--git-branch", "x", "--project", "shop"])
        XCTAssertEqual(RemoteTarget(service: .github, environment: "production", repo: "me/shop").removeCommand("A")?.args,
                       ["secret", "delete", "A", "--repo", "me/shop", "--env", "production"])
        XCTAssertEqual(RemoteTarget(service: .railway, project: "p", environment: "production", serviceName: "api").removeCommand("A")?.args,
                       ["variable", "delete", "A", "--project", "p", "--environment", "production", "--service", "api"])
        XCTAssertEqual(RemoteTarget(service: .fly, app: "shop").removeCommand("A")?.args, ["secrets", "unset", "A", "--stage", "--app", "shop"])
        XCTAssertNil(RemoteTarget(service: .fly, app: "shop").removeCommand("--yes"))
        XCTAssertNil(RemoteTarget(service: .ssh, host: "h", script: "/s").removeCommand("bluesky.me"))
    }

    func testRemovesOnlyWhatWasPushedFromHereAndForgetsIt() throws {
        let (b, runner, approver, link) = try make()
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.extra, ["MANUAL", "OLD"])
        XCTAssertEqual(s.removable, ["OLD"])
        let r = remove(b, link)
        XCTAssertTrue(r.ok, r.error ?? "")
        XCTAssertEqual(deletions(runner).map { $0.args[2] }, ["OLD"])
        XCTAssertEqual(r.pushResults?.map(\.item), ["\(scope)/OLD"])
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(approver.requests.count, 1)
        XCTAssertEqual(asked.action, .removeRemote)
        XCTAssertEqual(asked.names, ["OLD"])
        XCTAssertEqual(asked.targets, ["GitHub Actions me/shop"])
        XCTAssertFalse(asked.canReuseTouchID)
        XCTAssertEqual(try b.remotes.all().first?.pushed.keys.sorted(), ["\(scope)/DB"])
    }

    func testOthersGoOnlyWhenNamedAndOneBadNameStopsEverything() throws {
        let (b, runner, approver, link) = try make()
        XCTAssertTrue(remove(b, link, only: ["DB", "OLD"]).error?.contains("DB is still in") == true)
        XCTAssertTrue(remove(b, link, only: ["OLD", "NOT_THERE"]).error?.contains("isn't there") == true)
        XCTAssertFalse(remove(b, link, only: ["--yes"]).ok)
        XCTAssertFalse(remove(b, link, only: []).ok)
        XCTAssertTrue(deletions(runner).isEmpty && approver.requests.isEmpty)
        XCTAssertTrue(remove(b, link, only: ["MANUAL"]).ok)
        XCTAssertEqual(deletions(runner).map { $0.args[2] }, ["MANUAL"])
    }

    func testProductionIsFlaggedAndADenialOrAWindowlessBrokerRemovesNothing() throws {
        let production = RemoteTarget(service: .vercel, project: "shop", environment: "production")
        let list = #"{"envs":[{"key":"DB"},{"key":"OLD"}]}"#
        let (b, runner, approver, link) = try make(.deny, target: production, list: list)
        XCTAssertFalse(remove(b, link).ok)
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertTrue(asked.production)
        XCTAssertEqual(SystemApprover().approve(asked), .deny, "the system sheet never approves production")
        XCTAssertTrue(deletions(runner).isEmpty)
        XCTAssertNotNil(try b.remotes.all().first?.pushed["\(scope)/OLD"])

        let (headless, r2, a2, l2) = try make(target: production, allowsPush: false, list: list)
        XCTAssertFalse(remove(headless, l2).ok)
        XCTAssertTrue(r2.ran.isEmpty && a2.requests.isEmpty)
    }

    func testAnotherEnvironmentLinkedToTheSamePlaceKeepsItsVariables() throws {
        let (b, runner, _, link) = try make()
        try b.store.save(name: "shop/ci/OLD", value: "v", kind: .token, agentSafe: false, note: "")
        try b.remotes.save(RemoteLink(scope: "shop/ci", target: RemoteTarget(service: .github, repo: "Me/Shop", tokenItem: "T")))
        XCTAssertEqual(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first?.extra, ["MANUAL"])
        XCTAssertTrue(remove(b, link, only: ["OLD"]).error?.contains("another environment") == true)
        XCTAssertFalse(remove(b, link).ok)
        XCTAssertTrue(deletions(runner).isEmpty)
    }

    func testPlacesThatCantBeToldApartCountAsTheSame() {
        let name = RemoteTarget(service: .vercel, project: "shop", environment: "production")
        var other = name
        other.project = "prj_123"
        XCTAssertTrue(name.mayBeSamePlace(as: other), "a name and an ID")
        other.project = nil; other.directory = "/shop"
        XCTAssertTrue(name.mayBeSamePlace(as: other), "a linked folder")
        other.project = "blog"
        XCTAssertFalse(name.mayBeSamePlace(as: other))
        other = name; other.environment = "preview"
        XCTAssertFalse(name.mayBeSamePlace(as: other))
    }

    func testGitHubsCapitalsAreTheSameSecret() throws {
        let (b, runner, _, link) = try make(list: #"[{"name":"DB"},{"name":"API_KEY"}]"#)
        try b.store.save(name: "\(scope)/api_key", value: "v", kind: .token, agentSafe: false, note: "")
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.missing, [])
        XCTAssertEqual(s.extra, [], "a secret in use isn't offered for removal")
        XCTAssertFalse(remove(b, link, only: ["API_KEY"]).ok)
        XCTAssertTrue(deletions(runner).isEmpty)
    }

    func testNothingIsOfferedWhenTheEnvironmentIsEmptyOrTheOldNameIsUncertain() throws {
        let (b, runner, _, link) = try make()
        // OLD's item is still sent, under another name: whether OLD was ever sent isn't known.
        try b.store.save(name: "\(scope)/OLD", value: "v", kind: .token, agentSafe: false, note: "")
        try b.records.save(EnvironmentRecord(scope: scope, variables: ["DB": .credential("\(scope)/DB"), "NEW": .credential("\(scope)/OLD")], legacyChecked: true))
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.extra, ["MANUAL", "OLD"])
        XCTAssertEqual(s.removable, [])

        let empty = Broker(store: MemoryStore(), approver: FixedApprover(true), logURL: nil, remotes: b.remotes, runner: runner)
        XCTAssertFalse(remove(empty, link).ok, "items that haven't synced yet don't make everything removable")
        XCTAssertTrue(deletions(runner).isEmpty)
    }

    func testAChangeAtTheServiceWhileItWaitsAsksAgain() throws {
        final class Changing: Approver, @unchecked Sendable {
            let runner: FakeRunner
            var asked: [[String]] = []
            init(_ r: FakeRunner) { runner = r }
            var method: String { "test" }
            func approve(_ r: ApprovalRequest) -> ApprovalDecision {
                asked.append(r.names)
                runner.listOutput = #"[{"name":"DB"},{"name":"OLD"}]"#
                return .once
            }
        }
        let (b, runner, _, link) = try make(list: #"[{"name":"DB"},{"name":"OLD"},{"name":"OLDER"}]"#)
        var saved = link
        saved.pushed["\(scope)/OLDER"] = Date()
        try b.remotes.save(saved)
        let approver = Changing(runner)
        let asking = Broker(store: b.store, approver: approver, logURL: nil, remotes: b.remotes, runner: runner)
        XCTAssertTrue(remove(asking, link).ok)
        XCTAssertEqual(approver.asked, [["OLD", "OLDER"], ["OLD"]])
        XCTAssertEqual(deletions(runner).map { $0.args[2] }, ["OLD"])
    }

    func testAFailureIsReportedAndStaysOnRecordAndRailwaysOwnVariablesAreLeft() throws {
        let railway = RemoteTarget(service: .railway, project: "p", environment: "staging", serviceName: "api")
        let (b, runner, approver, link) = try make(target: railway, list: #"{"DB":"db-secret","OLD":"old-value","RAILWAY_PROJECT_ID":"p","RAILWAY_RUN_UID":"0"}"#)
        runner.failNames = ["OLD"]
        let r = remove(b, link)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(approver.requests.last?.effect?.contains("may redeploy"), true)
        XCTAssertEqual(r.pushResults?.map(\.ok), [false])
        XCTAssertNotNil(try b.remotes.all().first?.pushed["\(scope)/OLD"])
        XCTAssertEqual(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first?.extra, ["OLD", "RAILWAY_RUN_UID"],
                       "a Railway setting you make isn't Railway's own")
        XCTAssertFalse(remove(b, link, only: ["RAILWAY_PROJECT_ID"]).ok)
    }
}

final class NativeRemovalTests: NativeRemoteTestCase {
    func testVercelDeletesTheOneRecordAndLeavesOneSharedWithAnotherEnvironment() throws {
        StubProtocol.reset { s in
            s.method == "DELETE" ? self.ok("{}") : self.ok(#"""
                {"envs":[{"id":"e1","key":"OLD","target":["production"]},{"id":"e2","key":"SHARED","target":["production","preview"]},
                         {"id":"e3","key":"OLD","target":["preview"]},{"id":"e4","key":"CUSTOM","target":["production"],"customEnvironmentIds":["env_1"]}]}
                """#)
        }
        let t = RemoteTarget(service: .vercel, project: "p", environment: "production", tokenItem: "T", team: "acme")
        let r = remote().remove(t, token: token, names: ["OLD", "SHARED", "CUSTOM", "GONE"])
        XCTAssertNil(error(r, at: 0))
        XCTAssertEqual(error(r, at: 1)?.message.contains("shared with preview"), true)
        XCTAssertEqual(error(r, at: 2)?.message.contains("custom environment"), true)
        XCTAssertEqual(error(r, at: 3), .notFound)
        let deletes = StubProtocol.requests.filter { $0.method == "DELETE" }
        XCTAssertEqual(deletes.map(\.url.absoluteString), ["https://api.vercel.com/v9/projects/p/env/e1?slug=acme"])
    }

    func testGitHubAndFlyDeleteByName() {
        StubProtocol.reset { _ in self.ok("", status: 204) }
        XCTAssertTrue(succeeded(remote().remove(RemoteTarget(service: .github, environment: "production", repo: "me/shop", tokenItem: "T"), token: token, names: ["OLD"])))
        XCTAssertEqual(StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" }, ["DELETE https://api.github.com/repos/me/shop/environments/production/secrets/OLD"])
        let fly = RemoteTarget(service: .fly, app: "shop", tokenItem: "T")
        StubProtocol.reset { _ in self.ok(#"{"version":7}"#) }
        XCTAssertTrue(succeeded(remote().remove(fly, token: token, names: ["OLD"])))
        XCTAssertEqual(StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" }, ["DELETE https://api.machines.dev/v1/apps/shop/secrets/OLD"])
        StubProtocol.reset { _ in self.ok("{}") }
        XCTAssertFalse(succeeded(remote().remove(fly, token: token, names: ["OLD"])), "an answer without a version isn't a success")
        StubProtocol.reset { _ in self.ok("{}") }
        XCTAssertEqual(error(remote().remove(fly, token: token, names: ["../x"])), .invalidName("../x"))
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testRailwayDeletesFromTheLinksServiceAndEnvironment() throws {
        let project = #"{"data":{"project":{"id":"p1","environments":{"edges":[{"node":{"id":"e1","name":"staging"}}]},"services":{"edges":[{"node":{"id":"s1","name":"api"}}]}}}}"#
        var answer = #"{"data":{"variableDelete":true}}"#
        StubProtocol.reset { [answer] s in self.ok(String(decoding: s.body, as: UTF8.self).contains("variableDelete") ? answer : project) }
        let t = RemoteTarget(service: .railway, project: "p1", environment: "staging", serviceName: "api", tokenItem: "T")
        XCTAssertTrue(succeeded(remote().remove(t, token: token, names: ["OLD"])))
        let input = (json(try XCTUnwrap(StubProtocol.requests.last).body)["variables"] as? [String: Any])?["input"] as? [String: String]
        XCTAssertEqual(input, ["projectId": "p1", "environmentId": "e1", "serviceId": "s1", "name": "OLD"])
        answer = #"{"data":{"variableDelete":false}}"#
        StubProtocol.reset { [answer] s in self.ok(String(decoding: s.body, as: UTF8.self).contains("variableDelete") ? answer : project) }
        XCTAssertFalse(succeeded(remote().remove(t, token: token, names: ["OLD"])))
    }
}
