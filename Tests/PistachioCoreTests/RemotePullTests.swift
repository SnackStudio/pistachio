import XCTest
@testable import PistachioCore

/// Plays Railway's tool: `status --json` and `api`, with the query on standard input.
final class FakeRailway: RemoteRunner, @unchecked Sendable {
    static let project = "11111111-1111-1111-1111-111111111111"
    var variables: [String: Any]
    var ran: [RemoteCommand] = []
    var answer: ((RemoteCommand) -> (status: Int32, stdout: String, stderr: String)?)?
    init(_ v: [String: Any]) { variables = v }

    func run(_ c: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String) {
        ran.append(c)
        if let a = answer?(c) { return a }
        if c.args.first == "status" { return (0, #"{"id":"\#(Self.project)","name":"shop"}"#, "") }
        guard c.args.first == "api" else { return (1, "", "unexpected") }
        let data: [String: Any] = c.stdin?.contains("unrendered: true") == true ? ["variables": variables]
            : ["project": ["id": Self.project, "environments": ["edges": [["node": ["id": "e1", "name": "staging"]], ["node": ["id": "e2", "name": "production"]]]],
                           "services": ["edges": [["node": ["id": "s1", "name": "api"]]]]]]
        return (0, String(decoding: try! JSONSerialization.data(withJSONObject: ["data": data]), as: UTF8.self), "")
    }
}

/// Plays Vercel's tool: `--version` and `api`. The list gives ciphertext for an encrypted value, as Vercel's does.
final class FakeVercel: RemoteRunner, @unchecked Sendable {
    struct Entry { var key: String, type = "encrypted", value: String? = nil, targets = ["preview"], branch: String? = nil }
    private let lock = NSLock()
    private var commands: [RemoteCommand] = []
    var ran: [RemoteCommand] { lock.withLock { commands } }
    var paths: [String] { ran.filter { $0.args.first == "api" }.map { $0.args[1] } }
    var version = "65.14.0", hidden = 0
    var entries: [Entry]
    /// Changes one variable's own answer.
    var change: (@Sendable (inout [String: Any]) -> Void)?
    init(_ e: [Entry]) { entries = e }

    func run(_ c: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String) {
        lock.withLock { commands.append(c) }
        if c.args == ["--version"] { return (0, version + "\n", "") }
        guard c.args.count == 3, c.args[0] == "api", c.args[2] == "--raw", let u = URLComponents(string: c.args[1]) else { return (1, "", "unexpected") }
        func answer(_ o: [String: Any]) -> (status: Int32, stdout: String, stderr: String) { (0, String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self), "") }
        func json(_ i: Int, list: Bool) -> [String: Any] {
            let e = entries[i]
            var o: [String: Any] = ["key": e.key, "id": "id\(i)", "type": e.type, "target": e.targets]
            if let b = e.branch { o["gitBranch"] = b }
            if let v = e.value, e.type != "sensitive" { o["value"] = list && e.type == "encrypted" ? "eyJ2IjoiY2lwaGVydGV4dA" : v }
            if !list, e.type != "plain" { o["decrypted"] = e.type == "encrypted" }
            return o
        }
        if u.path.hasPrefix("/v10/projects/"), u.path.hasSuffix("/env") {
            return answer(["envs": entries.indices.map { json($0, list: true) }, "hiddenProductionEnvCount": hidden])
        }
        guard u.path.hasPrefix("/v1/projects/"), let i = Int((u.path as NSString).lastPathComponent.dropFirst(2)) else { return (1, "", "Error: Not found. (404)") }
        var o = json(i, list: false)
        change?(&o)
        return answer(o)
    }
}

/// Bringing in variables a linked service has and an environment doesn't (`pull`).
final class RemotePullTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/staging"
    let variables: [String: Any] = ["DB_PASSWORD": "there-secret", "API_KEY": "abcdef1234567890", "PORT": "3000", "MINE": "their-value",
                                    "DATABASE_URL": "${{Postgres.DATABASE_URL}}", "QUOTED": "x-${{ \"My DB\".URL }}", "RAILWAY_PROJECT_ID": "p",
                                    "EMPTY": "", "LINKED": "pistachio://shop/staging/MINE", "bad name\n": "v"]

    func make(_ decision: ApprovalDecision = .once, environment: String = "staging", directory: String? = nil, allowsPush: Bool = true,
              records: MemoryEnvironmentStore = MemoryEnvironmentStore()) throws -> (Broker, FakeRailway, CountingDecisions, RemoteLink) {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeRailway(variables), approver = CountingDecisions(decision)
        try store.save(name: "\(scope)/MINE", value: "my-value", kind: .token, agentSafe: false, note: "")
        let link = RemoteLink(scope: scope, target: RemoteTarget(service: .railway, project: directory == nil ? FakeRailway.project : nil,
                                                                 environment: environment, serviceName: "api", directory: directory))
        try remotes.save(link)
        return (Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: runner, allowsPush: allowsPush, records: records), runner, approver, link)
    }

    func pull(_ b: Broker, _ link: RemoteLink, only: [String]? = nil, dryRun: Bool? = nil) -> Response {
        b.handle(Request(op: "pull", names: [scope], link: link.id, only: only, dryRun: dryRun), peer: peer)
    }

    func testSavesOnlyWhatIsMissingAndReturnsNoValue() throws {
        let (b, runner, approver, link) = try make()
        let r = pull(b, link)
        XCTAssertTrue(r.ok, r.error ?? "")
        XCTAssertEqual(r.added, ["API_KEY", "DB_PASSWORD", "PORT"].map { "\(scope)/\($0)" })
        XCTAssertEqual(r.skipped, ["MINE"])
        XCTAssertEqual(try b.store.values(["\(scope)/DB_PASSWORD", "\(scope)/MINE"]), ["\(scope)/DB_PASSWORD": "there-secret", "\(scope)/MINE": "my-value"])
        let kinds = Dictionary(uniqueKeysWithValues: try b.store.list().map { ($0.ref.name, $0.kind) })
        XCTAssertEqual(kinds["DB_PASSWORD"], .password)
        XCTAssertEqual(kinds["API_KEY"], .token)
        XCTAssertEqual(kinds["PORT"], .value)
        XCTAssertFalse(try b.store.list().contains(where: \.agentSafe))

        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertEqual(approver.requests.count, 1)
        XCTAssertEqual(asked.action, .pull)
        XCTAssertEqual(asked.names, r.added)
        XCTAssertTrue(asked.reason.contains("as plain values"), asked.reason)
        XCTAssertFalse(asked.canReuseTouchID || asked.canGrant)
        let shown = String(decoding: try Wire.encoder().encode(r), as: UTF8.self) + "\(asked)"
        for v in ["there-secret", "abcdef1234567890", "their-value", "my-value"] { XCTAssertFalse(shown.contains(v)) }
        XCTAssertTrue(runner.ran.allSatisfy { ["api", "status"].contains($0.args[0]) && !($0.stdin ?? "").contains("mutation") }, "nothing is written there")
        XCTAssertEqual(try b.remotes.all().first?.pushed, [:], "bringing in isn't a push")
    }

    func testSavesKnownSettingsAsPlainValues() throws {
        let (b, runner, _, link) = try make()
        runner.variables = ["RUST_LOG": "info,shop_api=debug", "CORS_ALLOWED_ORIGINS": "https://a.example.test,https://b2.example.test", "ODD": "info"]
        XCTAssertTrue(pull(b, link).ok)
        let kinds = Dictionary(uniqueKeysWithValues: try b.store.list().map { ($0.ref.name, $0.kind) })
        XCTAssertEqual(kinds["RUST_LOG"], .value)
        XCTAssertEqual(kinds["CORS_ALLOWED_ORIGINS"], .value)
        XCTAssertEqual(kinds["ODD"], .token, "a name it doesn't know is a secret")
    }

    func testSaysWhyOthersAreLeft() throws {
        let (b, _, _, link) = try make()
        let ignored = try XCTUnwrap(pull(b, link).ignored)
        XCTAssertEqual(ignored["DATABASE_URL"], "a reference Railway fills in")
        XCTAssertEqual(ignored["QUOTED"], "a reference Railway fills in")
        XCTAssertEqual(ignored["RAILWAY_PROJECT_ID"], "Railway sets this itself")
        XCTAssertEqual(ignored["EMPTY"], "empty")
        XCTAssertEqual(ignored["LINKED"], "holds a pistachio:// reference")
        XCTAssertEqual(ignored.count, 6)
        XCTAssertFalse(ignored.keys.contains { $0.contains("\n") }, "an odd name is shown quoted")
    }

    func testADryRunAsksAndSavesNothing() throws {
        let (b, _, approver, link) = try make(allowsPush: false)
        let r = pull(b, link, dryRun: true)
        XCTAssertEqual(r.secrets?.map(\.ref.name), ["API_KEY", "DB_PASSWORD", "PORT"])
        XCTAssertTrue(approver.requests.isEmpty)
        XCTAssertEqual(try b.store.list().count, 1)
        XCTAssertFalse(pull(b, link).ok, "only the app saves")
        XCTAssertEqual(try b.store.list().count, 1)
    }

    func testDeniedOrProductionOnTheSystemSheetSavesNothing() throws {
        let (b, _, approver, link) = try make(.deny, environment: "production")
        XCTAssertFalse(pull(b, link).ok)
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertTrue(asked.production)
        XCTAssertEqual(SystemApprover().approve(asked), .deny)
        XCTAssertEqual(try b.store.list().count, 1)
    }

    func testOnlyTakesNamedVariablesAndOneBadNameStopsEverything() throws {
        let (b, _, approver, link) = try make()
        XCTAssertTrue(pull(b, link, only: ["PORT", "MINE"]).error?.contains("already in") == true)
        XCTAssertTrue(pull(b, link, only: ["DATABASE_URL"]).error?.contains("a reference") == true)
        XCTAssertTrue(pull(b, link, only: ["NOPE"]).error?.contains("isn't there") == true)
        XCTAssertTrue(approver.requests.isEmpty)
        XCTAssertEqual(pull(b, link, only: ["PORT"]).added, ["\(scope)/PORT"])
        XCTAssertEqual(try b.store.list().count, 2)
    }

    func testVariablesTheRecordHasAreKeptAndNewOnesJoinIt() throws {
        let records = MemoryEnvironmentStore()
        try records.save(EnvironmentRecord(scope: scope, variables: ["PORT": .literal("4000"), "API_KEY": .credential("SHARED_KEY")], legacyChecked: true))
        let (b, _, _, link) = try make(records: records)
        let r = pull(b, link)
        XCTAssertEqual(r.added, ["\(scope)/DB_PASSWORD"])
        XCTAssertEqual(r.skipped, ["API_KEY", "MINE", "PORT"])
        let record = try XCTUnwrap(try records.environments().first)
        XCTAssertEqual(record.variables["DB_PASSWORD"], .credential("\(scope)/DB_PASSWORD"))
        XCTAssertEqual(record.variables["PORT"], .literal("4000"))
    }

    func testALinkedFolderSaysWhichProject() throws {
        let (b, runner, _, link) = try make(directory: "/tmp/shop")
        XCTAssertTrue(pull(b, link).ok)
        XCTAssertEqual(runner.ran.first?.args, ["status", "--json"])
        XCTAssertTrue(runner.ran.allSatisfy { $0.directory == "/tmp/shop" })
        XCTAssertTrue(runner.ran[1].args.last?.contains(FakeRailway.project) == true)
        runner.answer = { $0.args.first == "status" ? (0, #"{"name":"shop"}"#, "") : nil }
        XCTAssertTrue(pull(b, link).error?.contains("project=ID") == true)
    }

    func testToolFailuresNeverQuoteItsOutput() throws {
        let (b, runner, approver, link) = try make()
        runner.answer = { _ in (2, "", "error: unrecognized subcommand 'api'\n\nFor more information, try '--help'.") }
        XCTAssertTrue(pull(b, link).error?.contains("railway upgrade") == true)
        runner.answer = { _ in (1, "leaked-value", "Unauthorized. Please login with `railway login`") }
        let e = pull(b, link).error ?? ""
        XCTAssertTrue(e.contains("railway login"), e)
        XCTAssertFalse(e.contains("leaked-value"))
        runner.answer = { _ in (1, #"{"data":null,"errors":[{"message":"Not Authorized leaked-value"}]}"#, "Railway API returned 1 GraphQL error(s)") }
        XCTAssertFalse(pull(b, link).error?.contains("leaked-value") == true)
        runner.answer = nil
        runner.variables = ["A": ["leaked-value"]]
        XCTAssertTrue(pull(b, link).error?.contains("isn't text") == true)
        XCTAssertTrue(approver.requests.isEmpty)
        XCTAssertEqual(try b.store.list().count, 1)
    }

    func testAVariableAddedWhileItWaitsIsAskedAboutAgain() throws {
        let (b, runner, _, link) = try make()
        let approver = ChangingApprover { runner.variables["LATE"] = "late-secret" }
        let b2 = Broker(store: b.store, approver: approver, logURL: nil, remotes: b.remotes, runner: runner)
        XCTAssertTrue(pull(b2, link).ok)
        XCTAssertEqual(approver.asked.count, 2)
        XCTAssertFalse(approver.asked[0].contains("\(scope)/LATE"))
        XCTAssertTrue(approver.asked[1].contains("\(scope)/LATE"))
    }

    func testOtherServicesAndUnknownLinksAreRefused() throws {
        let (b, runner, _, link) = try make()
        let github = RemoteLink(scope: scope, target: RemoteTarget(service: .github, repo: "me/shop"))
        try b.remotes.save(github)
        XCTAssertTrue(pull(b, github).error?.contains("only be brought in from Railway") == true)
        XCTAssertFalse(b.handle(Request(op: "pull", names: ["shop/other"], link: link.id), peer: peer).ok)
        XCTAssertFalse(b.handle(Request(op: "pull", names: [scope]), peer: peer).ok)
        XCTAssertTrue(runner.ran.isEmpty)
        for gate in [Broker.Gate.safariExtension, .browserExtension] { XCTAssertFalse(gate.ops.contains("pull")) }
    }

    private final class ChangingApprover: Approver, @unchecked Sendable {
        var asked: [[String]] = []
        let change: () -> Void
        init(_ c: @escaping () -> Void) { change = c }
        var method: String { "test" }
        func approve(_ r: ApprovalRequest) -> ApprovalDecision {
            asked.append(r.names)
            if asked.count == 1 { change() }
            return .once
        }
    }
}

final class VercelPullTests: XCTestCase {
    let scope = "shop/preview"
    let peer = PeerInfo(pid: 1, path: "/pst", cwd: "/tmp", chain: ["zsh"])
    let entries: [FakeVercel.Entry] = [
        .init(key: "DB_PASSWORD", value: "there-secret"), .init(key: "MINE", value: "their-value"), .init(key: "PORT", type: "plain", value: "3000"),
        .init(key: "STRIPE_SECRET_KEY", type: "sensitive"), .init(key: "GIT_SHA", type: "system", value: "VERCEL_GIT_COMMIT_SHA"),
        .init(key: "LEGACY", type: "secret", value: "sec_123"), .init(key: "PROD_ONLY", value: "prod", targets: ["production"]),
        .init(key: "ON_BRANCH", value: "branch", branch: "next"), .init(key: "DB", value: "${{Postgres.URL}}"), .init(key: "VERCEL_URL", value: "u")]

    func make(_ entries: [FakeVercel.Entry]? = nil, project: String? = "shop", environment: String = "preview", branch: String? = nil,
              directory: String? = nil) throws -> (Broker, FakeVercel, CountingDecisions, RemoteLink) {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeVercel(entries ?? self.entries), approver = CountingDecisions(.once)
        try store.save(name: "\(scope)/MINE", value: "my-value", kind: .token, agentSafe: false, note: "")
        let link = RemoteLink(scope: scope, target: RemoteTarget(service: .vercel, project: project, environment: environment, branch: branch, directory: directory))
        try remotes.save(link)
        return (Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: runner, allowsPush: true), runner, approver, link)
    }

    func pull(_ b: Broker, _ link: RemoteLink, only: [String]? = nil, dryRun: Bool? = nil) -> Response {
        b.handle(Request(op: "pull", names: [scope], link: link.id, only: only, dryRun: dryRun), peer: peer)
    }

    func testSavesDecryptedValuesNeverCiphertext() throws {
        let (b, runner, approver, link) = try make()
        let r = pull(b, link)
        XCTAssertEqual(r.added, ["\(scope)/DB_PASSWORD", "\(scope)/PORT"], r.error ?? "")
        XCTAssertEqual(r.skipped, ["MINE"])
        XCTAssertEqual(try b.store.values(["\(scope)/DB_PASSWORD", "\(scope)/PORT", "\(scope)/MINE"]),
                       ["\(scope)/DB_PASSWORD": "there-secret", "\(scope)/PORT": "3000", "\(scope)/MINE": "my-value"])
        let ignored = try XCTUnwrap(r.ignored)
        XCTAssertEqual(ignored["STRIPE_SECRET_KEY"], "sensitive: Vercel never gives it back")
        XCTAssertEqual(ignored["GIT_SHA"], "Vercel fills this in")
        XCTAssertEqual(ignored["DB"], "a Railway reference, which only Railway fills in")
        XCTAssertEqual(ignored["VERCEL_URL"], "Vercel sets this itself")
        XCTAssertEqual(Set(ignored.keys), ["STRIPE_SECRET_KEY", "GIT_SHA", "LEGACY", "DB", "VERCEL_URL"], "another environment's or branch's aren't here")
        XCTAssertEqual(approver.requests.last?.names, r.added)
        let shown = String(decoding: try Wire.encoder().encode(r), as: UTF8.self) + "\(approver.requests)"
        for v in ["there-secret", "their-value", "sec_123"] { XCTAssertFalse(shown.contains(v)) }
        XCTAssertFalse(runner.paths.contains { $0.hasSuffix("/id1") || $0.hasSuffix("/id9") }, "a value it wouldn't save isn't read")
        XCTAssertTrue(runner.ran.allSatisfy { !$0.args.contains("-X") && $0.stdin == nil }, "only reads")
    }

    func testAValueThatIsNotDecryptedStopsIt() throws {
        let changes: [(String, String?)] = [("decrypted", nil), ("decrypted", "yes"), ("value", nil), ("key", "OTHER")]
        for (field, value) in changes {
            let (b, runner, approver, link) = try make()
            runner.change = { $0[field] = value }
            XCTAssertFalse(pull(b, link).ok)
            XCTAssertTrue(approver.requests.isEmpty)
            XCTAssertEqual(try b.store.list().count, 1)
        }
        let (b, runner, _, link) = try make()
        runner.change = { $0["type"] = "sensitive"; $0["decrypted"] = false; $0["value"] = nil }
        XCTAssertEqual(pull(b, link).ignored?["DB_PASSWORD"], "sensitive: Vercel never gives it back", "made sensitive since the list")
        let (c, _, _, other) = try make([.init(key: "A", type: "new-kind", value: "x")])
        XCTAssertFalse(pull(c, other).ok)
    }

    func testAToolWithoutTheAPICommandIsNeverGivenIt() throws {
        for version in ["50.4.9", "39.0.0", "", "soon"] {
            let (b, runner, _, link) = try make()
            runner.version = version
            let r = pull(b, link)
            XCTAssertTrue(r.error?.contains("version 51 or later") == true, r.error ?? "")
            XCTAssertEqual(runner.ran.map(\.args), [["--version"]], "it would deploy a folder named api")
        }
    }

    func testReadsManyInOrderAndOnlyTheOnesAsked() throws {
        let many = (0..<25).map { FakeVercel.Entry(key: "V\($0)_TOKEN", value: "value-\($0)") }
        let (b, runner, _, link) = try make(many)
        XCTAssertEqual(pull(b, link, only: ["V3_TOKEN"], dryRun: true).secrets?.map(\.ref.name), ["V3_TOKEN"])
        XCTAssertEqual(runner.paths, ["/v10/projects/shop/env", "/v1/projects/shop/env/id3"])
        XCTAssertTrue(pull(b, link).ok)
        for i in 0..<25 { XCTAssertEqual(try b.store.values(["\(scope)/V\(i)_TOKEN"]).values.first, "value-\(i)") }
    }

    func testBranchHiddenAndLinkedFolder() throws {
        let (b, runner, _, link) = try make(branch: "next")
        XCTAssertEqual(pull(b, link).added, ["\(scope)/ON_BRANCH"])
        XCTAssertEqual(runner.paths.first, "/v10/projects/shop/env?gitBranch=next")

        let (p, hiding, _, production) = try make(environment: "production")
        hiding.hidden = 3
        XCTAssertEqual(pull(p, production, dryRun: true).ignored, ["(3 more)": "Vercel hides them from your role"])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vercel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".vercel"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (f, folder, _, linked) = try make(project: nil, directory: dir.path)
        XCTAssertTrue(pull(f, linked, dryRun: true).error?.contains("project=NAME") == true)
        try Data(#"{"projectId":"prj_1","orgId":"team_1"}"#.utf8).write(to: dir.appendingPathComponent(".vercel/project.json"))
        XCTAssertTrue(pull(f, linked, dryRun: true).ok)
        XCTAssertEqual(folder.paths.first, "/v10/projects/prj_1/env?teamId=team_1")
    }
}

final class ToolEnvironmentTests: XCTestCase {
    func testAToolIsntToldAnAgentStartedTheApp() {
        let env = ProcessRunner.environment(["HOME": "/Users/me", "SSH_AUTH_SOCK": "/s", "PATH": "/odd", "AI_AGENT": "x", "CLAUDECODE": "1",
                                             "CLAUDE_CODE_SESSION_ID": "s", "CODEX_CI": "1", "CURSOR_TRACE_ID": "t", "VERCEL_TOKEN": "kept"])
        XCTAssertEqual(Set(env.keys), ["HOME", "SSH_AUTH_SOCK", "PATH", "NO_COLOR", "VERCEL_TOKEN"])
    }
}

final class NativePullTests: NativeRemoteTestCase {
    func testVercelsAPIIsAskedForEachValue() throws {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeVercel([]), approver = CountingDecisions(.once)
        try store.save(name: "VERCEL_TOKEN", value: token, kind: .token, agentSafe: false, note: "")
        let link = RemoteLink(scope: "shop/preview", target: RemoteTarget(service: .vercel, project: "shop", environment: "preview", tokenItem: "VERCEL_TOKEN", team: "acme"))
        try remotes.save(link)
        StubProtocol.reset { s in
            s.url.path.hasPrefix("/v1/")
                ? self.ok(#"{"key":"A_KEY","type":"encrypted","decrypted":true,"value":"value-a"}"#)
                : self.ok(#"{"envs":[{"key":"A_KEY","id":"e1","type":"encrypted","value":"eyJ2Ijoi","target":["preview"]},{"key":"S","id":"e2","type":"sensitive","target":["preview"]}]}"#)
        }
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: runner, native: remote())
        let r = b.handle(Request(op: "pull", names: ["shop/preview"], link: link.id), peer: PeerInfo(pid: 1, path: "/pst", cwd: "/tmp", chain: ["zsh"]))
        XCTAssertEqual(r.added, ["shop/preview/A_KEY"], r.error ?? "")
        XCTAssertEqual(try store.values(["shop/preview/A_KEY"]).values.first, "value-a")
        XCTAssertEqual(r.ignored?.keys.first, "S")
        XCTAssertTrue(StubProtocol.requests.allSatisfy { $0.method == "GET" && $0.url.query == "slug=acme" })
        XCTAssertTrue(runner.ran.isEmpty, "a link with a token doesn't use the tool")
    }

    func testTheAPIIsAskedForReferencesAsWritten() throws {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeRailway([:]), approver = CountingDecisions(.once)
        try store.save(name: "RAILWAY_TOKEN", value: token, kind: .token, agentSafe: false, note: "")
        let link = RemoteLink(scope: "shop/staging", target: RemoteTarget(service: .railway, project: "p1", environment: "staging", serviceName: "api", tokenItem: "RAILWAY_TOKEN"))
        try remotes.save(link)
        StubProtocol.reset { s in
            String(decoding: s.body, as: UTF8.self).contains("query variables")
                ? self.ok(#"{"data":{"variables":{"A_KEY":"value-a","DB":"${{Postgres.URL}}"}}}"#)
                : self.ok(#"{"data":{"project":{"id":"p1","environments":{"edges":[{"node":{"id":"e1","name":"staging"}}]},"services":{"edges":[{"node":{"id":"s1","name":"api"}}]}}}}"#)
        }
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: runner, native: remote())
        let r = b.handle(Request(op: "pull", names: ["shop/staging"], link: link.id), peer: PeerInfo(pid: 1, path: "/pst", cwd: "/tmp", chain: ["zsh"]))
        XCTAssertEqual(r.added, ["shop/staging/A_KEY"], r.error ?? "")
        XCTAssertNotNil(r.ignored?["DB"])
        let bodies = StubProtocol.requests.map { String(decoding: $0.body, as: UTF8.self) }
        XCTAssertTrue(bodies.last?.contains("unrendered: true") == true)
        XCTAssertFalse(bodies.contains { $0.contains("mutation") })
        XCTAssertTrue(approver.requests.last?.targets.first?.contains("token: RAILWAY_TOKEN") == true)
        XCTAssertTrue(runner.ran.isEmpty, "a link with a token doesn't use the tool")
        StubProtocol.reset { _ in self.ok(#"{"errors":[{"message":"Not Authorized"}]}"#) }
        XCTAssertFalse(b.handle(Request(op: "pull", names: ["shop/staging"], link: link.id), peer: PeerInfo(pid: 1, path: "/pst", cwd: "/tmp", chain: ["zsh"])).ok)
    }
}
