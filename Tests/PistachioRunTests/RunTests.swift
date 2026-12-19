import Foundation
import XCTest
import PistachioCore
@testable import pistachio

final class RunTests: XCTestCase {
    let spec = RunSpec(cwd: "/tmp")
    func prepare(_ env: [String: String], values: [String: String], proxy: Bool = false) throws -> PreparedRun {
        try prepareRun(spec, env: env, masking: true, proxy: proxy) { _ in Response(ok: true, values: values) }
    }

    func testKeyFilesHaveUniquePathsAndOwnerOnlyPermissions() throws {
        let env = ["DEV": "latchkey-file://shop/development/KEY", "PROD": "latchkey-file://shop/production/KEY",
                   "DEV_AGAIN": "latchkey-file://shop/development/KEY"]
        let run = try prepare(env, values: ["shop/development/KEY": "fixture-dev", "shop/production/KEY": "fixture-prod"])
        let dir = try XCTUnwrap(run.tempDir)
        defer { run.cleanUp() }
        let dev = try XCTUnwrap(run.environment["DEV"]), prod = try XCTUnwrap(run.environment["PROD"])
        XCTAssertNotEqual(dev, prod)
        XCTAssertEqual(run.environment["DEV_AGAIN"], dev)
        XCTAssertEqual(try String(contentsOfFile: dev, encoding: .utf8), "fixture-dev")
        XCTAssertEqual(try String(contentsOfFile: prod, encoding: .utf8), "fixture-prod")
        for (path, permissions) in [(dir.path, 0o700), (dev, 0o600), (prod, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, permissions)
        }
        run.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testRunFillsInBothSchemes() throws {
        let env = ["NEW": "pistachio://shop/development/KEY", "OLD": "latchkey://shop/development/KEY",
                   "NEW_FILE": "pistachio-file://shop/production/KEY", "PLAIN": "x"]
        XCTAssertEqual(referencedIDs(env), ["shop/development/KEY", "shop/production/KEY"])
        let run = try prepare(env, values: ["shop/development/KEY": "fixture-dev", "shop/production/KEY": "fixture-prod"])
        defer { run.cleanUp() }
        XCTAssertEqual(run.environment["NEW"], "fixture-dev")
        XCTAssertEqual(run.environment["OLD"], "fixture-dev")
        XCTAssertEqual(run.environment["PLAIN"], "x")
        let path = try XCTUnwrap(run.environment["NEW_FILE"])
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "fixture-prod")
    }

    func testProxyAcceptsTheNewSchemeAndStillRefusesASecondDelivery() throws {
        let values = ["KEY": "fixture-provider-key"]
        let run = try prepare(["OPENAI_API_KEY": "pistachio://KEY"], values: values, proxy: true)
        XCTAssertTrue(run.environment["OPENAI_API_KEY"]?.hasPrefix("pst-proxy-") == true)
        XCTAssertThrowsError(try prepare(["OPENAI_API_KEY": "pistachio://KEY", "ALIAS": "latchkey://KEY"], values: values, proxy: true))
        XCTAssertThrowsError(try prepare(["OPENAI_API_KEY": "latchkey://KEY", "KEY_FILE": "pistachio-file://KEY"], values: values, proxy: true))
    }

    func testIncompleteBrokerReplyNeverBecomesAnEmptyKeyFile() {
        XCTAssertThrowsError(try prepare(["KEY": "latchkey-file://MISSING"], values: [:]))
    }

    func testProxyHoldsBackSupportedKeysAndRefusesOtherDeliveries() throws {
        let key = "fixture-provider-key", values = ["KEY": "fixture-provider-key"]
        let base = ["OPENAI_API_KEY": "latchkey://KEY"]
        let run = try prepare(base, values: values, proxy: true)
        XCTAssertTrue(run.environment["OPENAI_API_KEY"]?.hasPrefix("pst-proxy-") == true)
        XCTAssertFalse(run.environment.values.contains { $0.contains(key) })
        XCTAssertEqual(run.proxies.count, 1)
        for extra in [["ALIAS": "latchkey://KEY"], ["URL": "prefix-latchkey://KEY"],
                      ["KEY_FILE": "latchkey-file://KEY"], ["ALIAS": key],
                      ["OPENAI_BASE_URL": "https://api.openai.com/v1"]] {
            XCTAssertThrowsError(try prepare(base.merging(extra) { _, b in b }, values: values, proxy: true))
        }
        XCTAssertThrowsError(try prepare(["OPENAI_API_KEY": key], values: values, proxy: true))
        XCTAssertThrowsError(try prepare([:], values: values, proxy: true))
    }

    func testAMissingEnvFileIsNamedByItsFullPath() {
        for path in [".env.local", "../other/.env.local", "/nowhere/.env.local"] {
            let full = [".env.local": "/nowhere/here/.env.local", "../other/.env.local": "/nowhere/other/.env.local"][path] ?? path
            XCTAssertThrowsError(try plannedEnvironment(RunSpec(envFiles: [path], cwd: "/nowhere/here"), base: [:]) { _ in Response(ok: true) }) {
                guard case RunError.unreadable(let why) = $0 else { return XCTFail("\($0)") }
                XCTAssertTrue(why.hasPrefix("cannot read \(full): "), why)
            }
        }
    }

    func testCheckTakesIDsAndInlineReferences() throws {
        XCTAssertEqual(try checkedIDs("A,shop/development/B"), ["A", "shop/development/B"])
        XCTAssertEqual(try checkedIDs("DB=pistachio://shop/development/DB"), ["shop/development/DB"])
        XCTAssertEqual(try checkedIDs("DB=latchkey://DB"), ["DB"])
        XCTAssertEqual(try checkedIDs("KEY=pistachio-file://gcp/production/KEYFILE"), ["gcp/production/KEYFILE"])
        XCTAssertThrowsError(try checkedIDs("DB=fixture-typed-secret")) {
            guard case RunError.usage(let why) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(why.hasPrefix("DB= takes a reference"), why)
            XCTAssertFalse(why.contains("fixture-typed-secret"), "the typed value is never repeated")
        }
    }

    func testMalformedEnvFileStopsBeforeBrokerAccess() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "KEY=\"unterminated\nbody".write(to: file, atomically: true, encoding: .utf8)
        var calls = 0
        XCTAssertThrowsError(try plannedEnvironment(RunSpec(envFiles: [file.path], cwd: "/tmp"), base: [:]) { _ in
            calls += 1
            return Response(ok: true)
        })
        XCTAssertEqual(calls, 0)
    }
}

/// The MCP tools are named pistachio_. Their latchkey_ names (#124) are no longer listed, but a call under one still works.
final class MCPToolNameTests: XCTestCase {
    func testOnlyTheCurrentNamesAreListedAndOldNamesStillResolve() throws {
        let listed = MCPServer.tools.map { $0["name"] as! String }
        XCTAssertEqual(listed.sorted(), ["pistachio_accounts", "pistachio_check", "pistachio_export_references", "pistachio_list",
                                         "pistachio_project", "pistachio_request_grant", "pistachio_run", "pistachio_sign_in",
                                         "pistachio_sign_in_status", "pistachio_status"])
        for name in listed {
            XCTAssertEqual(MCPServer.currentName("latchkey_" + name.dropFirst("pistachio_".count)), name)
            XCTAssertEqual(MCPServer.currentName(name), name)
        }
        XCTAssertFalse(MCPServer.tools.contains { ($0["description"] as? String ?? "").contains("latchkey") })
    }
}

/// The MCP export tool writes without asking the owner, so only inside the folder the agent works in.
final class MCPExportPathTests: XCTestCase {
    func testExportPathStaysInsideTheFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("latchkey-mcp-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("project"), outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)
        defer { try? fm.removeItem(at: root) }

        XCTAssertEqual(try MCPServer.inside(dir.path, ".env.local"), dir.appendingPathComponent(".env.local").path)
        XCTAssertNoThrow(try MCPServer.inside(dir.path, "sub/.env"))
        XCTAssertNoThrow(try MCPServer.inside(dir.path, dir.appendingPathComponent(".env").path))
        for escape in ["../outside/.env", outside.appendingPathComponent(".env").path, "link/.env", "~/.zshrc", "/etc/hosts", ""] {
            XCTAssertThrowsError(try MCPServer.inside(dir.path, escape), escape)
        }
    }

    func testExportReferencesStaysInTheProjectItStartedIn() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("latchkey-mcp-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = root.appendingPathComponent("project"), sub = home.appendingPathComponent("apps/web"), other = root.appendingPathComponent("other")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        XCTAssertTrue(MCPServer.sameProject(home.path, as: home.path))
        XCTAssertTrue(MCPServer.sameProject(sub.path, as: home.path))
        XCTAssertFalse(MCPServer.sameProject(other.path, as: home.path), "an agent-chosen cwd elsewhere is refused")
        XCTAssertFalse(MCPServer.sameProject(root.path, as: home.path), "and so is a parent folder, such as home")
    }
}
