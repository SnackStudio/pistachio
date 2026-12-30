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

final class NativePullTests: NativeRemoteTestCase {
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
