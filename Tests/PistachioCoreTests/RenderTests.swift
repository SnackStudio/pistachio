import XCTest
@testable import PistachioCore

/// Render, reached through the API only: one request per variable on one service, never the call that replaces them all.
final class RenderTests: NativeRemoteTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/production"
    let target = RemoteTarget(service: .render, serviceName: "srv-abc123", tokenItem: "R_KEY")
    let list = "https://api.render.com/v1/services/srv-abc123/env-vars"

    func page(_ names: [String]) -> String {
        "[" + names.map { #"{"envVar":{"key":"\#($0)","value":"held-elsewhere"},"cursor":"c-\#($0)"}"# }.joined(separator: ",") + "]"
    }
    /// Answers a change with the variable it names.
    func saved(_ r: StubProtocol.Seen) -> (status: Int, body: String, headers: [String: String]) {
        r.method == "DELETE" ? ok("", status: 204) : ok(#"{"key":"\#(r.url.lastPathComponent)","value":"v"}"#)
    }
    var calls: [String] { StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" } }

    func testWhatALinkNeeds() {
        XCTAssertNil(target.problem)
        XCTAssertNil(target.nativeProblem)
        func changed(_ change: (inout RemoteTarget) -> Void) -> String? { var t = target; change(&t); return t.problem }
        XCTAssertNil(changed { $0.serviceName = "crn-abc123" })
        for bad in [nil, "", "shop-api", "srv-", "evg-abc123", "srv-a/b", "srv-a?b", "xsrv-abc"] { XCTAssertNotNil(changed { $0.serviceName = bad }, bad ?? "nil") }
        XCTAssertNotNil(changed { $0.tokenItem = nil }, "there's no tool to fall back on")
        for change: (inout RemoteTarget) -> Void in [{ $0.environment = "production" }, { $0.project = "x" }, { $0.team = "x" }, { $0.account = "x" }, { $0.branch = "x" }] {
            XCTAssertNotNil(changed(change))
        }
        XCTAssertEqual(target.label, "Render srv-abc123")
        XCTAssertTrue(target.isProduction)
        var other = target; other.serviceName = "srv-other"
        XCTAssertFalse(target.mayBeSamePlace(as: other))
        XCTAssertTrue(target.mayBeSamePlace(as: target))
        XCTAssertTrue(target.pushCommands([("A", "v", true)]).isEmpty)
        XCTAssertNil(target.removeCommand("A"))
        XCTAssertNotNil(target.refusal("RENDER_SERVICE_ID", value: "v"))
        XCTAssertNil(target.refusal("RENDER_API_KEY", value: "v"), "one of your own")
        XCTAssertNil(target.refusal("WEB_CONCURRENCY", value: "2"))
    }

    func testOneRequestPerVariable() {
        StubProtocol.reset(saved)
        XCTAssertTrue(succeeded(remote().push(target, token: token, values: [("DB", "line1\nline2 é", true), ("PORT", "3000", false)])))
        XCTAssertEqual(calls, ["PUT \(list)/DB", "PUT \(list)/PORT"])
        XCTAssertEqual(json(StubProtocol.requests[0].body) as NSDictionary, ["value": "line1\nline2 é"])
        XCTAssertEqual(StubProtocol.requests[0].headers["Authorization"], "Bearer \(token)")
        StubProtocol.reset(saved)
        XCTAssertTrue(succeeded(remote().remove(target, token: token, names: ["OLD", "OLDER"])))
        XCTAssertEqual(calls, ["DELETE \(list)/OLD", "DELETE \(list)/OLDER"])
    }

    func testARateLimitStopsTheRest() {
        StubProtocol.reset { $0.url.lastPathComponent == "A" ? self.saved($0) : self.ok("{}", status: 429) }
        let values: [NativeValue] = ["A", "B", "C", "D"].map { ($0, "v", true) }
        let r = remote().push(target, token: token, values: values)
        XCTAssertNil(error(r, at: 0))
        XCTAssertEqual((1...3).map { error(r, at: $0) }, [.rateLimited, .rateLimited, .rateLimited])
        XCTAssertEqual(calls, ["PUT \(list)/A"] + Array(repeating: "PUT \(list)/B", count: NativeRemote.maxAttempts))
    }

    func testAnotherFailureDoesntStopTheRest() {
        StubProtocol.reset { $0.url.lastPathComponent == "A" ? self.ok(#"{"code":"bad_value","message":"bad s3cret"}"#, status: 400) : self.ok(#"{"key":"OTHER"}"#) }
        let r = remote().push(target, token: token, values: [("A", "s3cret", true), ("B", "v", true)])
        XCTAssertEqual(error(r, at: 0), .rejected(status: 400, code: "bad_value"))
        guard case .badResponse = error(r, at: 1) else { return XCTFail("not the variable that was sent") }
    }

    func testEveryPageOfNamesIsRead() throws {
        let first = (0..<100).map { "A\($0)" }
        StubProtocol.reset { r in self.ok(self.page(r.url.query?.contains("cursor=c-A99") == true ? ["LAST"] : first)) }
        XCTAssertEqual(try remote().names(target, token: token), (first + ["LAST"]).sorted())
        XCTAssertEqual(calls, ["GET \(list)?limit=100", "GET \(list)?limit=100&cursor=c-A99"])
        StubProtocol.reset { _ in self.ok(self.page(first)) }
        XCTAssertThrowsError(try remote().names(target, token: token), "the same page again")
        XCTAssertEqual(StubProtocol.requests.count, 2)
        StubProtocol.reset { _ in self.ok(#"[{"key":"DB"}]"#) }
        XCTAssertThrowsError(try remote().names(target, token: token))
    }

    func testPushStatusAndRemovalThroughTheBroker() throws {
        let store = MemoryStore(), runner = FakeRunner(), approver = CountingDecisions(.once)
        for n in ["DB", "RENDER"] { try store.save(name: "\(scope)/\(n)", value: "db-secret", kind: .password, agentSafe: false, note: "") }
        try store.save(name: "R_KEY", value: token, kind: .token, agentSafe: false, note: "")
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: MemoryRemoteStore(), runner: runner, native: remote())
        let link = try XCTUnwrap(b.handle(Request(op: "link", names: [scope], target: target), peer: peer).links?.first)
        XCTAssertEqual(try Wire.decoder().decode(RemoteLink.self, from: Wire.encoder().encode(link)).target, target)

        StubProtocol.reset(saved)
        let r = b.handle(Request(op: "push", names: [scope]), peer: peer)
        XCTAssertEqual(r.pushResults?.filter(\.ok).map(\.item), ["\(scope)/DB"])
        XCTAssertEqual(calls, ["PUT \(list)/DB"])
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(asked.targets, ["Render srv-abc123 (token: R_KEY)"])
        XCTAssertTrue(asked.production)

        StubProtocol.reset { $0.method == "GET" ? self.ok(self.page(["DB", "OLD"])) : self.saved($0) }
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.missing, [])
        XCTAssertEqual(s.extra, ["OLD"])
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["OLD"]), peer: peer).ok)
        XCTAssertEqual(calls.last, "DELETE \(list)/OLD")
        XCTAssertTrue(runner.ran.isEmpty, "no tool runs")
    }
}
