import XCTest
@testable import PistachioCore

/// GitLab CI/CD variables on gitlab.com, reached through the API only: one environment scope per link, secrets always masked.
final class GitLabTests: NativeRemoteTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/production"
    let target = RemoteTarget(service: .gitlab, project: "me/apps/shop", environment: "production", tokenItem: "GL_TOKEN")
    let base = "https://gitlab.com/api/v4/projects/me%2Fapps%2Fshop/variables"
    let filter = "filter%5Benvironment_scope%5D=production"

    func row(_ key: String, _ scope: String = "production", masked: Bool = true) -> String {
        #"{"key":"\#(key)","value":"held-elsewhere","environment_scope":"\#(scope)","masked":\#(masked),"raw":true}"#
    }
    func project(_ rows: [String], write: @escaping (StubProtocol.Seen) -> (status: Int, body: String, headers: [String: String])) {
        StubProtocol.reset { $0.method == "GET" ? self.ok("[\(rows.joined(separator: ","))]") : write($0) }
    }
    var calls: [String] { StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" } }
    var writes: [StubProtocol.Seen] { StubProtocol.requests.filter { $0.method != "GET" } }

    func testWhatALinkNeeds() {
        XCTAssertNil(target.problem)
        XCTAssertNil(target.nativeProblem)
        func changed(_ change: (inout RemoteTarget) -> Void) -> String? { var t = target; change(&t); return t.problem }
        for good in ["12345", "me/shop"] { XCTAssertNil(changed { $0.project = good }, good) }
        for bad in [nil, "", "shop", "me/", "/shop", "me/../x", "me/a b", "https://gitlab.com/me/shop", "me/shop?x"] { XCTAssertNotNil(changed { $0.project = bad }, bad ?? "nil") }
        for good in [nil, "", "*", "review/*", "my env"] { XCTAssertNil(changed { $0.environment = good }, good ?? "nil") }
        for bad in ["a&b", "a,b"] { XCTAssertNotNil(changed { $0.environment = bad }, bad) }
        XCTAssertNotNil(changed { $0.tokenItem = nil }, "there's no tool to fall back on")
        XCTAssertNotNil(changed { $0.branch = "x" })
        XCTAssertNotNil(changed { $0.team = "x" })

        XCTAssertEqual(target.label, "GitLab me/apps/shop · environment production")
        XCTAssertTrue(target.isProduction)
        var all = target; all.environment = nil
        XCTAssertEqual(all.label, "GitLab me/apps/shop · every environment")
        XCTAssertTrue(all.isProduction, "it reaches production")
        XCTAssertFalse(target.mayBeSamePlace(as: all))
        var star = all; star.environment = "*"
        XCTAssertTrue(all.mayBeSamePlace(as: star))
        var staging = target; staging.environment = "staging"
        XCTAssertFalse(staging.isProduction)
        var other = target; other.project = "me/other"
        XCTAssertFalse(target.mayBeSamePlace(as: other))
        other.project = "123"
        XCTAssertTrue(target.mayBeSamePlace(as: other), "a number can't be matched to a path")
        XCTAssertTrue(target.pushCommands([("A", "v", true)]).isEmpty)
        XCTAssertNil(target.removeCommand("A"))
        XCTAssertNotNil(target.refusal("CI_JOB_TOKEN", value: "v"))
        XCTAssertNil(target.refusal("CI_REGISTRY_USER", value: "v"))
    }

    func testWhatCanBeMasked() {
        for good in ["12345678", "a$b!{c}\"é", "nbsp\u{a0}here"] { XCTAssertTrue(RemoteTarget.gitlabCanMask(good), good) }
        for bad in ["", "1234567", "has a space", "line1234\nline2", "tab\there1", "ends-here\n", "crlf-here\r\n"] { XCTAssertFalse(RemoteTarget.gitlabCanMask(bad), bad) }
    }

    func testSecretsAreMaskedAndOnlyTheLinksScopeChanges() {
        project([row("DB"), row("NEW", "*"), row("PORT", masked: false)]) { r in
            let key = self.json(r.body)["key"] as? String ?? r.url.lastPathComponent
            return self.ok(self.row(key, masked: key != "PORT" && key != "MODE"), status: r.method == "POST" ? 201 : 200)
        }
        XCTAssertTrue(succeeded(remote().push(target, token: token, values: [("DB", "pa$$word1", true), ("NEW", "new-secret", true), ("PORT", "3000", false), ("MODE", "a b", false)])))
        XCTAssertEqual(calls, ["GET \(base)?per_page=50&page=1", "PUT \(base)/DB?\(filter)", "POST \(base)", "PUT \(base)/PORT?\(filter)", "POST \(base)"])
        XCTAssertTrue(StubProtocol.requests.allSatisfy { $0.headers["Authorization"] == "Bearer \(token)" })
        XCTAssertEqual(writes.map { json($0.body) as NSDictionary }, [
            ["value": "pa$$word1", "raw": true, "masked": true],
            ["key": "NEW", "value": "new-secret", "raw": true, "environment_scope": "production", "masked_and_hidden": true],
            ["value": "3000", "raw": true],
            ["key": "MODE", "value": "a b", "raw": true, "environment_scope": "production"],
        ])
    }

    func testAnUnmaskedSecretIsAFailure() {
        project([]) { _ in self.ok(self.row("DB", masked: false), status: 201) }
        let values: [NativeValue] = [("DB", "long-enough", true)]
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("not masked") }
        project([]) { _ in self.ok(self.row("DB", "*"), status: 201) }
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("another scope") }
        project([]) { _ in self.ok(#"{"message":{"value":["is invalid long-enough"]}}"#, status: 400) }
        XCTAssertEqual(error(remote().push(target, token: token, values: values)), .rejected(status: 400, code: nil))
        project([]) { _ in self.ok() }
        XCTAssertNotNil(error(remote().push(target, token: token, values: [("KEY", "line1234\nline2", true)])))
        XCTAssertTrue(writes.isEmpty, "never sent unmasked")
    }

    func testEveryPageIsReadAndRemovalNamesTheScope() throws {
        let first = (0..<50).map { row("A\($0)", $0 == 0 ? "staging" : "production") }
        StubProtocol.reset { r in self.ok("[" + (r.url.query?.contains("&page=1") == true ? first : [self.row("LAST")]).joined(separator: ",") + "]") }
        let names = try remote().names(target, token: token)
        XCTAssertEqual(names.count, 50)
        XCTAssertTrue(names.contains("LAST") && !names.contains("A0"))
        XCTAssertEqual(StubProtocol.requests.count, 2)
        StubProtocol.reset { _ in self.ok("", status: 204) }
        XCTAssertTrue(succeeded(remote().remove(target, token: token, names: ["OLD"])))
        XCTAssertEqual(calls, ["DELETE \(base)/OLD?\(filter)"])
        var all = target; all.environment = nil
        StubProtocol.reset { _ in self.ok("", status: 204) }
        XCTAssertTrue(succeeded(remote().remove(all, token: token, names: ["OLD"])))
        XCTAssertEqual(calls, ["DELETE \(base)/OLD?filter%5Benvironment_scope%5D=%2A"])
    }

    func testPushStatusAndRemovalThroughTheBroker() throws {
        let store = MemoryStore(), runner = FakeRunner(), approver = CountingDecisions(.once)
        for (n, v) in [("DB", "db-secret"), ("PEM", "-----BEGIN\nkey-----")] { try store.save(name: "\(scope)/\(n)", value: v, kind: .password, agentSafe: false, note: "") }
        try store.save(name: "\(scope)/MODE", value: "a b", kind: .value, agentSafe: false, note: "")
        try store.save(name: "GL_TOKEN", value: token, kind: .token, agentSafe: false, note: "")
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: MemoryRemoteStore(), runner: runner, native: remote())
        let link = try XCTUnwrap(b.handle(Request(op: "link", names: [scope], target: target), peer: peer).links?.first)
        XCTAssertEqual(try Wire.decoder().decode(RemoteLink.self, from: Wire.encoder().encode(link)).target, target)

        project([]) { r in self.ok(self.row(self.json(r.body)["key"] as? String ?? ""), status: 201) }
        let r = b.handle(Request(op: "push", names: [scope]), peer: peer)
        XCTAssertEqual(Set(r.pushResults?.filter(\.ok).map(\.item) ?? []), ["\(scope)/DB", "\(scope)/MODE"])
        XCTAssertTrue(r.pushResults?.first { !$0.ok }?.error?.contains("can't mask") == true)
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(asked.targets, ["GitLab me/apps/shop · environment production (token: GL_TOKEN)"])
        XCTAssertTrue(asked.production)
        XCTAssertTrue(asked.effect?.contains("masks secrets") == true)

        project([row("DB"), row("MODE"), row("OLD"), row("ELSEWHERE", "staging")]) { _ in self.ok("", status: 204) }
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.missing, ["PEM"])
        XCTAssertEqual(s.extra, ["OLD"])
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["OLD"]), peer: peer).ok)
        XCTAssertEqual(calls.last, "DELETE \(base)/OLD?\(filter)")
        XCTAssertTrue(runner.ran.isEmpty, "no tool runs")
    }
}
