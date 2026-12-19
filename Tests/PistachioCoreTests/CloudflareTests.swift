import XCTest
@testable import PistachioCore

/// Cloudflare Workers, reached through the API only: secrets go in a new version of the Worker that isn't deployed.
final class CloudflareTests: NativeRemoteTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/production"
    static let account = "023e105f4ecef8ad9ca31a8372d0c353"
    let target = RemoteTarget(service: .cloudflare, app: "shop-api", tokenItem: "CF_TOKEN", account: account)
    let latest = "https://api.cloudflare.com/client/v4/accounts/\(account)/workers/workers/shop-api/versions/latest"

    /// A version with these secrets, plus a plain variable, whose value comes back, and another binding.
    func version(_ secrets: String...) -> String {
        let rows = secrets.map { #"{"type":"secret_text","name":"\#($0)"}"# } + [#"{"type":"plain_text","name":"MODE","text":"plain-value"}"#, #"{"type":"kv_namespace","name":"KV"}"#]
        return #"{"success":true,"errors":[],"messages":[],"result":{"id":"v-2","number":2,"bindings":[\#(rows.joined(separator: ","))]}}"#
    }

    func testWhatALinkNeeds() {
        XCTAssertNil(target.problem)
        XCTAssertNil(target.nativeProblem)
        func changed(_ change: (inout RemoteTarget) -> Void) -> String? { var t = target; change(&t); return t.problem }
        for bad in [nil, "", "--name", "a/b", "shop api", "../x"] { XCTAssertNotNil(changed { $0.app = bad }, bad ?? "nil") }
        for bad in [nil, "", "123", String(repeating: "/", count: 32)] { XCTAssertNotNil(changed { $0.account = bad }, bad ?? "nil") }
        XCTAssertTrue(changed { $0.tokenItem = nil }?.contains("API token") == true, "there's no tool to fall back on")
        XCTAssertTrue(changed { $0.environment = "staging" }?.contains("shop-staging") == true, "an environment isn't quietly ignored")
        XCTAssertNotNil(RemoteTarget(service: .fly, app: "x", account: Self.account).problem)

        XCTAssertEqual(target.label, "Cloudflare shop-api")
        XCTAssertEqual(target.approvalLabel, "Cloudflare shop-api (account \(Self.account))")
        XCTAssertTrue(target.isProduction)
        XCTAssertFalse(RemoteTarget(service: .cloudflare, app: "shop-api-staging").isProduction)
        var other = target; other.account = String(repeating: "a", count: 32)
        XCTAssertFalse(target.mayBeSamePlace(as: other))
        XCTAssertTrue(target.pushCommands([("A", "v", true)]).isEmpty)
        XCTAssertNil(target.removeCommand("A"))
    }

    func testOneRequestMakesOneVersionWithEverySecretAndDeploysNothing() throws {
        StubProtocol.reset { _ in self.ok(self.version("DB", "PORT")) }
        XCTAssertTrue(succeeded(remote().push(target, token: token, values: [("DB", "line1\nline2 é", true), ("PORT", "3000", false)])))
        let seen = StubProtocol.requests
        XCTAssertEqual(seen.map { "\($0.method) \($0.url.absoluteString)" }, ["PATCH \(latest)"], "no deploy parameter")
        XCTAssertEqual(seen[0].headers["Authorization"], "Bearer \(token)")
        XCTAssertEqual(seen[0].headers["Content-Type"], "application/merge-patch+json")
        XCTAssertEqual(json(seen[0].body) as NSDictionary, ["env": ["DB": ["type": "secret_text", "text": "line1\nline2 é"], "PORT": ["type": "secret_text", "text": "3000"]]])
    }

    func testOnlySecretNamesAreReadAndAnythingElseFails() throws {
        StubProtocol.reset { _ in self.ok(self.version("B", "A")) }
        XCTAssertEqual(try remote().names(target, token: token), ["A", "B"])
        XCTAssertEqual(StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" }, ["GET \(latest)"])

        let values: [NativeValue] = [("A", "s3cret", true), ("B", "v", true)]
        StubProtocol.reset { _ in self.ok(self.version("A")) }
        guard case .badResponse = error(remote().push(target, token: token, values: values), at: 1) else { return XCTFail("B isn't in the version") }
        StubProtocol.reset { _ in self.ok(#"{"success":false,"result":null}"#) }
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("not a success") }
        StubProtocol.reset { _ in self.ok(#"{"success":false,"errors":[{"code":10222,"message":"none for s3cret"}]}"#, status: 400) }
        guard case .invalidTarget(let why) = error(remote().push(target, token: token, values: values)) else { return XCTFail("no version yet") }
        XCTAssertTrue(why.contains("deploy it once"))
        StubProtocol.reset { _ in self.ok(#"{"success":false,"errors":[{"code":10021,"message":"bad s3cret"}]}"#, status: 400) }
        XCTAssertEqual(error(remote().push(target, token: token, values: values)), .rejected(status: 400, code: "10021"))
    }

    func testRemovingTakesOneRequest() {
        StubProtocol.reset { _ in self.ok(self.version("KEPT")) }
        XCTAssertTrue(succeeded(remote().remove(target, token: token, names: ["OLD", "OLDER"])))
        XCTAssertEqual(StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" }, ["PATCH \(latest)"])
        XCTAssertEqual(json(StubProtocol.requests[0].body) as NSDictionary, ["env": ["OLD": NSNull(), "OLDER": NSNull()]])
        StubProtocol.reset { _ in self.ok(self.version("OLD")) }
        XCTAssertFalse(succeeded(remote().remove(target, token: token, names: ["OLD"])), "still there")
    }

    func testPushStatusAndRemovalThroughTheBroker() throws {
        let store = MemoryStore(), runner = FakeRunner(), approver = CountingDecisions(.once)
        try store.save(name: "\(scope)/DB", value: "db-secret", kind: .password, agentSafe: false, note: "")
        try store.save(name: "\(scope)/BIG", value: String(repeating: "x", count: RemoteTarget.workerValueLimit + 1), kind: .token, agentSafe: false, note: "")
        try store.save(name: "CF_TOKEN", value: token, kind: .token, agentSafe: false, note: "")
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: MemoryRemoteStore(), runner: runner, native: remote())
        let link = try XCTUnwrap(b.handle(Request(op: "link", names: [scope], target: target), peer: peer).links?.first)
        XCTAssertEqual(try Wire.decoder().decode(RemoteLink.self, from: Wire.encoder().encode(link)).target, target)

        StubProtocol.reset { _ in self.ok(self.version("DB")) }
        let r = b.handle(Request(op: "push", names: [scope]), peer: peer)
        XCTAssertEqual(r.pushResults?.filter(\.ok).map(\.item), ["\(scope)/DB"])
        XCTAssertTrue(r.pushResults?.first { !$0.ok }?.error?.contains("5 KB") == true, "one long value doesn't stop the rest")
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(asked.targets, ["Cloudflare shop-api (account \(Self.account)) (token: CF_TOKEN)"])
        XCTAssertTrue(asked.production)
        XCTAssertTrue(asked.effect?.contains("new version of the Worker") == true)
        XCTAssertTrue(asked.effect?.contains("Nothing is deployed") == true)

        StubProtocol.reset { _ in self.ok(self.version("DB", "OLD")) }
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.missing, ["BIG"])
        XCTAssertEqual(s.extra, ["OLD"], "plain variables and other bindings aren't listed")
        StubProtocol.reset { $0.method == "GET" ? self.ok(self.version("DB", "OLD")) : self.ok(self.version("DB")) }
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["OLD"]), peer: peer).ok)
        XCTAssertTrue(runner.ran.isEmpty, "no tool runs")
    }

    func testALinkWithNoTokenRunsNothing() throws {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeRunner()
        try store.save(name: "\(scope)/DB", value: "db-secret", kind: .password, agentSafe: false, note: "")
        var bare = target; bare.tokenItem = nil
        try remotes.save(RemoteLink(scope: scope, target: bare))
        StubProtocol.reset { _ in self.ok() }
        let b = Broker(store: store, approver: CountingDecisions(.once), logURL: nil, remotes: remotes, runner: runner, native: remote())
        XCTAssertNotNil(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first?.error)
        XCTAssertFalse(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        XCTAssertTrue(runner.ran.isEmpty && StubProtocol.requests.isEmpty)
    }
}
