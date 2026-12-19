import XCTest
@testable import PistachioCore

/// `gh` holding secrets and variables apart, by what its commands set and delete.
final class FakeGitHub: RemoteRunner, @unchecked Sendable {
    var held: [String: Set<String>]
    var ran: [RemoteCommand] = []
    init(secrets: Set<String> = [], variables: Set<String> = []) { held = ["secret": secrets, "variable": variables] }

    func run(_ c: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String) {
        ran.append(c)
        let store = c.args[0], name = c.args[2].uppercased()
        switch c.args[1] {
        case "list": return (0, "[" + held[store]!.sorted().map { #"{"name":"\#($0)"}"# }.joined(separator: ",") + "]", "")
        case "set": held[store]!.insert(name)
        case "delete": if held[store]!.remove(name) == nil { return (1, "", "not found") }
        default: return (1, "", "unexpected")
        }
        return (0, "", "")
    }

    var changes: [String] { ran.filter { $0.args[1] != "list" }.map { $0.args.prefix(3).joined(separator: " ") } }
}

final class GitHubVariableTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])
    let scope = "shop/ci"
    let target = RemoteTarget(service: .github, repo: "me/shop", plainAsVariables: true)

    /// KEY is a secret, HOST a plain value, SAFE an agent-safe secret kind, PORT a plain setting in the record.
    func make(_ github: FakeGitHub, _ target: RemoteTarget? = nil, _ decision: ApprovalDecision = .once) throws -> (Broker, CountingDecisions, RemoteLink) {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), approver = CountingDecisions(decision)
        try store.save(name: "\(scope)/KEY", value: "key-secret", kind: .token, agentSafe: false, note: "")
        try store.save(name: "\(scope)/HOST", value: "api.example.test", kind: .value, agentSafe: false, note: "")
        try store.save(name: "\(scope)/SAFE", value: "safe-secret", kind: .token, agentSafe: true, note: "")
        let link = RemoteLink(scope: scope, target: target ?? self.target)
        try remotes.save(link)
        let b = Broker(store: store, approver: approver, logURL: nil, remotes: remotes, runner: github, allowsPush: true)
        try b.records.save(EnvironmentRecord(scope: scope, variables: ["KEY": .credential("\(scope)/KEY"), "HOST": .credential("\(scope)/HOST"),
                                                                        "SAFE": .credential("\(scope)/SAFE"), "PORT": .literal("3000")], legacyChecked: true))
        return (b, approver, link)
    }

    func status(_ b: Broker) throws -> RemoteStatus {
        try XCTUnwrap(b.handle(Request(op: "remote-status", names: [scope]), peer: peer).remoteStatus?.first)
    }

    func testOffByDefaultAndOlderLinksStillDecode() throws {
        let github = FakeGitHub()
        let (b, approver, _) = try make(github, RemoteTarget(service: .github, repo: "me/shop"))
        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        XCTAssertEqual(github.held, ["secret": ["KEY", "HOST", "SAFE", "PORT"], "variable": []])
        XCTAssertNil(approver.requests.last?.effect)
        XCTAssertTrue(try status(b).missing.isEmpty)
        XCTAssertFalse(github.ran.contains { $0.args[0] == "variable" }, "a link without it never asks for variables")
        let old = try JSONDecoder().decode(RemoteTarget.self, from: Data(#"{"service":"github","repo":"me/shop"}"#.utf8))
        XCTAssertEqual(old, RemoteTarget(service: .github, repo: "me/shop"))
        XCTAssertNotNil(RemoteTarget(service: .fly, app: "a", plainAsVariables: true).problem)
    }

    func testOnlyPlainValuesGoAsVariablesAndTheApprovalNamesThem() throws {
        let github = FakeGitHub()
        let (b, approver, _) = try make(github)
        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        XCTAssertEqual(github.held, ["secret": ["KEY", "SAFE"], "variable": ["HOST", "PORT"]])
        XCTAssertFalse(github.ran.contains { $0.args.contains("api.example.test") || $0.args.contains("3000") }, "values stay on standard input")
        let asked = try XCTUnwrap(approver.requests.last)
        XCTAssertTrue(asked.effect?.hasPrefix("Sent to GitHub as variables: HOST, PORT.") == true, asked.effect ?? "")
        XCTAssertTrue(asked.targets.first?.contains("plain values as variables") == true)
        let s = try status(b)
        XCTAssertTrue(s.missing.isEmpty && s.extra.isEmpty && s.misplaced == nil)
        _ = b.handle(Request(op: "push", names: [scope], only: ["KEY"]), peer: peer)
        XCTAssertNil(approver.requests.last?.effect, "nothing readable in this one")
    }

    func testAnOldSecretIsReportedAndGoesOnlyOnceTheVariableIsThere() throws {
        let github = FakeGitHub(secrets: ["KEY", "SAFE", "HOST", "PORT"])
        let (b, approver, link) = try make(github)
        func remove(_ names: [String]) -> Response { b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: names), peer: peer) }
        var s = try status(b)
        XCTAssertEqual(s.missing, ["HOST", "PORT"])
        XCTAssertNil(s.misplaced)
        XCTAssertTrue(remove(["HOST"]).error?.contains("push it first") == true)
        XCTAssertTrue(github.changes.isEmpty && approver.requests.isEmpty)

        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        s = try status(b)
        XCTAssertEqual(s.misplaced, ["HOST", "PORT"])
        XCTAssertEqual(s.extra, [])
        XCTAssertEqual(s.removable, [], "never offered without being named")
        XCTAssertTrue(remove(["KEY"]).error?.contains("still in") == true)
        XCTAssertTrue(remove(["HOST"]).ok)
        XCTAssertTrue(approver.requests.last?.effect?.hasPrefix("Secrets removed: HOST.") == true)
        XCTAssertEqual(github.held, ["secret": ["KEY", "SAFE", "PORT"], "variable": ["HOST", "PORT"]])
        XCTAssertNotNil(try b.remotes.all().first?.pushed["\(scope)/HOST"], "it's still sent, as a variable")
    }

    func testAPlainValueMadeSecretLeavesAVariableToRemove() throws {
        let github = FakeGitHub()
        let (b, _, link) = try make(github)
        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        try b.store.save(name: "\(scope)/HOST", value: "now-secret", kind: .token, agentSafe: false, note: "")
        XCTAssertEqual(try status(b).missing, ["HOST"], "the variable doesn't count as the secret")
        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        XCTAssertEqual(try status(b).misplaced, ["HOST"])
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["HOST"]), peer: peer).ok)
        XCTAssertEqual(github.held, ["secret": ["KEY", "SAFE", "HOST"], "variable": ["PORT"]])
    }

    func testADeletedNameHeldBothWaysIsntOfferedAndAnotherEnvironmentsCopyStays() throws {
        let github = FakeGitHub(secrets: ["KEY", "SAFE", "BOTH", "SHARED"], variables: ["HOST", "PORT", "BOTH", "OLD", "SHARED"])
        let (b, approver, link) = try make(github)
        var saved = link
        for n in ["BOTH", "OLD"] { saved.pushed["\(scope)/\(n)"] = Date() }
        try b.remotes.save(saved)
        // Another environment sends SHARED to the same repository, as a secret.
        try b.store.save(name: "shop/other/SHARED", value: "v", kind: .value, agentSafe: false, note: "")
        try b.remotes.save(RemoteLink(scope: "shop/other", target: RemoteTarget(service: .github, repo: "me/shop")))
        let s = try status(b)
        XCTAssertEqual(s.extra, ["BOTH", "OLD", "SHARED"])
        XCTAssertEqual(s.removable, ["OLD"])
        XCTAssertTrue(b.handle(Request(op: "push-remove", names: [scope], link: link.id, only: ["BOTH", "SHARED"]), peer: peer).ok)
        XCTAssertTrue(approver.requests.last?.effect?.hasPrefix("Secrets removed: BOTH. Variables removed: BOTH, SHARED.") == true, approver.requests.last?.effect ?? "")
        XCTAssertEqual(github.held, ["secret": ["KEY", "SAFE", "SHARED"], "variable": ["HOST", "PORT", "OLD"]])
    }

    func testLinkingTheSamePlaceAgainChangesTheLinkAfterAsking() throws {
        let plain = RemoteTarget(service: .github, repo: "me/shop")
        let (b, approver, link) = try make(FakeGitHub(), plain)
        XCTAssertTrue(b.handle(Request(op: "push", names: [scope]), peer: peer).ok)
        XCTAssertFalse(b.handle(Request(op: "link", names: [scope], target: plain), peer: peer).ok, "nothing to change")
        XCTAssertTrue(b.handle(Request(op: "link", names: [scope], target: target), peer: peer).ok)
        XCTAssertEqual(approver.requests.last?.action, .link)
        XCTAssertEqual(approver.requests.last?.effect, RemoteTarget.variablesNote)
        var links = try b.remotes.all()
        XCTAssertEqual(links.map(\.id), [link.id])
        XCTAssertEqual(links[0].target, target)
        XCTAssertEqual(links[0].pushed.keys.sorted(), ["\(scope)/KEY", "\(scope)/SAFE"], "plain values haven't been sent the new way")
        XCTAssertTrue(b.handle(Request(op: "link", names: [scope], target: plain), peer: peer).ok)
        links = try b.remotes.all()
        XCTAssertEqual(links.map(\.target), [plain])

        let (denied, _, _) = try make(FakeGitHub(), plain, .deny)
        XCTAssertFalse(denied.handle(Request(op: "link", names: [scope], target: target), peer: peer).ok)
        XCTAssertEqual(try denied.remotes.all().map(\.target), [plain])
    }
}

final class NativeGitHubVariableTests: NativeRemoteTestCase {
    let target = RemoteTarget(service: .github, environment: "ci", repo: "me/shop", tokenItem: "T", plainAsVariables: true)
    let base = "https://api.github.com/repos/me/shop/environments/ci"

    func testUpdatesAVariableOrCreatesItAndNeedsNoKeyForOne() throws {
        StubProtocol.reset { s in
            if s.method == "PATCH" { return s.url.lastPathComponent == "HOST" ? self.ok("", status: 204) : self.ok("{}", status: 404) }
            return self.ok("{}", status: 201)
        }
        XCTAssertTrue(succeeded(remote().push(target, token: token, values: [("HOST", "api.example.test", false), ("PORT", "3000", false)])))
        XCTAssertEqual(StubProtocol.requests.map { "\($0.method) \($0.url.absoluteString)" },
                       ["PATCH \(base)/variables/HOST", "PATCH \(base)/variables/PORT", "POST \(base)/variables"])
        XCTAssertEqual(json(StubProtocol.requests[2].body) as? [String: String], ["name": "PORT", "value": "3000"])
    }

    func testResultsStayInOrderWhenSecretsFail() {
        StubProtocol.reset { s in s.method == "PATCH" ? self.ok("", status: 204) : self.ok("{}", status: 403) }
        let r = remote().push(target, token: token, values: [("KEY", "k", true), ("HOST", "h", false), ("KEY2", "k", true)])
        XCTAssertEqual(error(r, at: 0), .unauthorized)
        XCTAssertNil(error(r, at: 1))
        XCTAssertEqual(error(r, at: 2), .unauthorized)
        XCTAssertFalse(StubProtocol.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("\"k\"") }, "a secret is never sent as a variable")
    }

    func testListsNamesATenAtATimeAndDeletesTheVariable() throws {
        StubProtocol.reset { s in
            if s.method == "DELETE" { return self.ok("", status: 204) }
            let second = s.url.query?.contains("page=2") == true
            let names = second ? ["LAST"] : (0..<10).map { "V\($0)" }
            return self.ok(#"{"total_count":11,"variables":["# + names.map { #"{"name":"\#($0)","value":"shown"}"# }.joined(separator: ",") + "]}")
        }
        let names = try remote().names(target, token: token, variables: true)
        XCTAssertEqual(names.count, 11)
        XCTAssertFalse(names.contains("shown"))
        XCTAssertEqual(StubProtocol.requests.first?.url.absoluteString, "\(base)/variables?per_page=10&page=1")
        XCTAssertTrue(succeeded(remote().remove(target, token: token, names: ["LAST"], variables: true)))
        XCTAssertEqual(StubProtocol.requests.last?.url.absoluteString, "\(base)/variables/LAST")
    }
}
