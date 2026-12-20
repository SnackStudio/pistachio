import XCTest
@testable import PistachioCore

/// Netlify, reached through the API only: a push sets one deploy context's value and leaves the others alone.
final class NetlifyTests: NativeRemoteTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/production"
    static let id = "1d01c0c0-4554-4747-93b8-34ce3448ab95"
    let target = RemoteTarget(service: .netlify, project: "shop.netlify.app", environment: "production", tokenItem: "NL_TOKEN")
    let env = "https://api.netlify.com/api/v1/accounts/acc1/env"

    func row(_ key: String, _ contexts: String...) -> String {
        let values = contexts.map { c -> String in
            let branch = c.hasPrefix("branch:") ? #","context_parameter":"\#(c.dropFirst(7))""# : ""
            return #"{"id":"\#(key)-\#(c.replacingOccurrences(of: ":", with: "-"))","value":"held-elsewhere","context":"\#(branch.isEmpty ? c : "branch")"\#(branch)}"#
        }
        return #"{"key":"\#(key)","scopes":["builds"],"is_secret":false,"values":[\#(values.joined(separator: ","))]}"#
    }

    /// A project holding `rows`; `write` answers anything that changes it.
    func project(_ rows: String..., write: @escaping (StubProtocol.Seen) -> (status: Int, body: String, headers: [String: String])) {
        StubProtocol.reset { r in
            if r.url.path == "/api/v1/sites/shop.netlify.app" { return self.ok(#"{"id":"\#(Self.id)","account_id":"acc1","password":"site-password"}"#) }
            return r.method == "GET" ? self.ok("[\(rows.joined(separator: ","))]") : write(r)
        }
    }
    var writes: [StubProtocol.Seen] { StubProtocol.requests.filter { $0.method != "GET" } }

    func testWhatALinkNeeds() {
        XCTAssertNil(target.problem)
        XCTAssertNil(target.nativeProblem)
        func changed(_ change: (inout RemoteTarget) -> Void) -> String? { var t = target; change(&t); return t.problem }
        XCTAssertNil(changed { $0.project = Self.id })
        for bad in [nil, "", "shop", "https://shop.netlify.app", "a..b", "-x.app", "shop.app/x"] { XCTAssertNotNil(changed { $0.project = bad }, bad ?? "nil") }
        for bad in [nil, "", "dev", "all", "preview"] { XCTAssertNotNil(changed { $0.environment = bad }, bad ?? "nil") }
        XCTAssertNotNil(changed { $0.branch = "main" })
        XCTAssertNil(changed { $0.environment = "branch-deploy"; $0.branch = "main" })
        XCTAssertNotNil(changed { $0.tokenItem = nil }, "there's no tool to fall back on")
        XCTAssertNotNil(changed { $0.team = "x" })
        XCTAssertNotNil(changed { $0.account = "x" })

        XCTAssertEqual(target.label, "Netlify shop.netlify.app · production")
        XCTAssertTrue(target.isProduction)
        var other = target; other.environment = "deploy-preview"
        XCTAssertFalse(other.isProduction)
        XCTAssertFalse(target.mayBeSamePlace(as: other))
        other = target; other.project = "other.netlify.app"
        XCTAssertFalse(target.mayBeSamePlace(as: other))
        for same in [Self.id, "www.example.com", "SHOP.netlify.app"] { other.project = same; XCTAssertTrue(target.mayBeSamePlace(as: other), same) }
        XCTAssertTrue(target.pushCommands([("A", "v", true)]).isEmpty)
        XCTAssertNil(target.removeCommand("A"))

        XCTAssertNotNil(target.refusal("SITE_ID", value: "v"))
        XCTAssertNotNil(target.refusal("_KEY", value: "v"))
        XCTAssertNil(target.refusal("SITE_URL", value: "v"))
    }

    func testOnlyTheLinksContextIsSet() throws {
        project(row("DB", "production", "deploy-preview"), row("SHARED", "all")) { r in
            switch r.url.lastPathComponent {
            case "DB": return self.ok(self.row("DB", "production", "deploy-preview"), status: 201)
            case "SHARED": return self.ok(self.row("SHARED", "all", "production"), status: 201)
            default: return self.ok("[\(self.row(self.newKey(r), "production"))]", status: 201)
            }
        }
        XCTAssertTrue(succeeded(remote().push(target, token: token, values: [("DB", "line1\nline2 é", true), ("SHARED", "s", true), ("NEW", "n", true), ("PORT", "3000", false)])))
        XCTAssertEqual(StubProtocol.requests.prefix(2).map(\.url.absoluteString), ["https://api.netlify.com/api/v1/sites/shop.netlify.app", "\(env)?site_id=\(Self.id)"])
        XCTAssertEqual(writes.map { "\($0.method) \($0.url.absoluteString)" },
                       ["PATCH \(env)/DB?site_id=\(Self.id)", "PATCH \(env)/SHARED?site_id=\(Self.id)", "POST \(env)?site_id=\(Self.id)", "POST \(env)?site_id=\(Self.id)"])
        XCTAssertTrue(StubProtocol.requests.allSatisfy { $0.headers["Authorization"] == "Bearer \(token)" })
        XCTAssertEqual(json(writes[0].body) as NSDictionary, ["context": "production", "value": "line1\nline2 é"])
        let new = try XCTUnwrap(JSONSerialization.jsonObject(with: writes[2].body) as? NSArray)
        XCTAssertEqual(new, [["key": "NEW", "is_secret": true, "scopes": ["builds", "functions", "runtime"], "values": [["context": "production", "value": "n"]]]])
        let plain = try XCTUnwrap((JSONSerialization.jsonObject(with: writes[3].body) as? [[String: Any]])?.first)
        XCTAssertEqual(plain["is_secret"] as? Bool, false)
    }

    func newKey(_ r: StubProtocol.Seen) -> String { ((try? JSONSerialization.jsonObject(with: r.body)) as? [[String: Any]])?.first?["key"] as? String ?? "" }

    func testOneBranch() throws {
        var t = target; t.environment = "branch-deploy"; t.branch = "feature/x"
        project(row("A", "branch:feature/x"), row("B", "branch:other"), row("C", "branch-deploy")) { _ in self.ok(self.row("B", "branch:other", "branch:feature/x"), status: 201) }
        XCTAssertEqual(try remote().names(t, token: token), ["A"])
        XCTAssertTrue(succeeded(remote().push(t, token: token, values: [("B", "v", true)])))
        XCTAssertEqual(json(writes[0].body) as NSDictionary, ["context": "branch", "context_parameter": "feature/x", "value": "v"])
    }

    func testAnAnswerWithoutTheChangeFails() {
        let values: [NativeValue] = [("DB", "s3cret", true)]
        project(row("DB", "deploy-preview")) { _ in self.ok(self.row("DB", "deploy-preview"), status: 201) }
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("production isn't there") }
        project { _ in self.ok("[]", status: 201) }
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("nothing was created") }
        project { _ in self.ok(#"{"code":422,"message":"bad s3cret"}"#, status: 422) }
        XCTAssertEqual(error(remote().push(target, token: token, values: values)), .rejected(status: 422, code: "422"))
        StubProtocol.reset { _ in self.ok(#"{"id":"x"}"#) }
        guard case .badResponse = error(remote().push(target, token: token, values: values)) else { return XCTFail("no account") }
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testRemovalTakesOnlyThisContextsValue() {
        project(row("OLD", "production", "deploy-preview"), row("SHARED", "all"), row("ELSEWHERE", "deploy-preview")) { _ in self.ok("", status: 204) }
        XCTAssertEqual(try remote().names(target, token: token), ["OLD", "SHARED"])
        let r = remote().remove(target, token: token, names: ["OLD", "SHARED", "ELSEWHERE", "GONE"])
        XCTAssertEqual(writes.map { "\($0.method) \($0.url.absoluteString)" }, ["DELETE \(env)/OLD/value/OLD-production?site_id=\(Self.id)"])
        XCTAssertNil(error(r, at: 0))
        guard case .invalidTarget(let why) = error(r, at: 1) else { return XCTFail("one value for every context") }
        XCTAssertTrue(why.contains("every deploy context"))
        XCTAssertEqual(error(r, at: 2), .notFound)
        XCTAssertEqual(error(r, at: 3), .notFound)
    }

    func testPushStatusAndRemovalThroughTheBroker() throws {
        let store = MemoryStore(), runner = FakeRunner(), approver = CountingDecisions(.once)
        for (n, v) in [("DB", "db-secret"), ("BRANCH", "main"), ("BIG", String(repeating: "é", count: RemoteTarget.netlifyValueLimit + 1)), ("FITS", String(repeating: "é", count: RemoteTarget.netlifyValueLimit))] {
            try store.save(name: "\(scope)/\(n)", value: v, kind: .password, agentSafe: false, note: "")
        }
        try store.save(name: "NL_TOKEN", value: token, kind: .token, agentSafe: false, note: "")
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: MemoryRemoteStore(), runner: runner, native: remote())
        let link = try XCTUnwrap(b.handle(Request(op: "link", names: [scope], target: target), peer: peer).links?.first)
        XCTAssertEqual(try Wire.decoder().decode(RemoteLink.self, from: Wire.encoder().encode(link)).target, target)

        project { r in self.ok("[\(self.row(self.newKey(r), "production"))]", status: 201) }
        let r = b.handle(Request(op: "push", names: [scope]), peer: peer)
        XCTAssertEqual(Set(r.pushResults?.filter(\.ok).map(\.item) ?? []), ["\(scope)/DB", "\(scope)/FITS"])
        let errors = r.pushResults?.compactMap(\.error).joined() ?? ""
        XCTAssertTrue(errors.contains("5,000") && errors.contains("Netlify sets this itself"), errors)
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(asked.targets, ["Netlify shop.netlify.app · production (token: NL_TOKEN)"])
        XCTAssertTrue(asked.production)
        XCTAssertTrue(asked.effect?.contains("marked secret") == true && asked.effect?.contains("Nothing is deployed") == true)

        project(row("DB", "production"), row("OLD", "production"), row("PREVIEW", "deploy-preview")) { _ in self.ok("", status: 204) }
        let s = try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
        XCTAssertEqual(s.missing, ["BIG", "FITS"], "BRANCH is Netlify's own")
        XCTAssertEqual(s.extra, ["OLD"])
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["OLD"]), peer: peer).ok)
        XCTAssertEqual(writes.count, 1)
        XCTAssertTrue(runner.ran.isEmpty, "no tool runs")
    }
}
