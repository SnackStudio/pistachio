import Foundation
import XCTest
@testable import PistachioCore

final class RemovalTests: XCTestCase {
    private var home: URL!
    private let tool = URL(fileURLWithPath: "/Applications/Pistachio.app/Contents/Helpers/pst")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("removal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    func testRemovesOnlyWhatPistachioAdded() throws {
        let fm = FileManager.default
        let bin = home.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: bin.appendingPathComponent("pst"), withDestinationURL: tool)
        try fm.createSymbolicLink(at: bin.appendingPathComponent("lk"), withDestinationURL: URL(fileURLWithPath: "/opt/other/lk"))
        try Data("#!/bin/sh\n".utf8).write(to: bin.appendingPathComponent("pistachio"))

        for agent in [AgentSetup.Agent.codex, .claudeDesktop] {
            try fm.createDirectory(at: agent.folder(home), withIntermediateDirectories: true)
        }
        try Data(#"{"mcpServers":{"other":{"command":"x"}},"theme":"dark"}"#.utf8).write(to: AgentSetup.Agent.claudeDesktop.mcpFile(home))
        try Data("model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"x\"\n".utf8).write(to: AgentSetup.Agent.codex.mcpFile(home))
        try AgentSetup.connect(.claudeDesktop, home: home, tool: tool, skill: "fixture")
        try AgentSetup.connect(.codex, home: home, tool: tool, skill: "fixture")

        let steps = Removal.plan(home: home, tool: tool)
        XCTAssertEqual(Set(steps), [
            .toolLink(bin.appendingPathComponent("pst")),
            .serverEntry(.claudeDesktop, AgentSetup.Agent.claudeDesktop.mcpFile(home)),
            .serverEntry(.codex, AgentSetup.Agent.codex.mcpFile(home)),
            .skillFolder(try XCTUnwrap(AgentSetup.Agent.codex.skillFile(home)).deletingLastPathComponent()),
        ])
        try Removal.perform(steps)

        XCTAssertFalse(fm.fileExists(atPath: bin.appendingPathComponent("pst").path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent("lk").path), "a link to another tool stays")
        XCTAssertTrue(fm.fileExists(atPath: bin.appendingPathComponent("pistachio").path), "a file that isn't our link stays")

        let desktop = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: AgentSetup.Agent.claudeDesktop.mcpFile(home))) as? [String: Any])
        XCTAssertEqual((desktop["mcpServers"] as? [String: Any])?.keys.sorted(), ["other"])
        XCTAssertEqual(desktop["theme"] as? String, "dark")
        XCTAssertEqual(try String(contentsOf: AgentSetup.Agent.codex.mcpFile(home), encoding: .utf8),
                       "model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"x\"\n")
        XCTAssertTrue(fm.fileExists(atPath: AgentSetup.Agent.codex.mcpFile(home).path + ".before-pistachio"), "the original copy is kept")
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(AgentSetup.Agent.codex.skillFile(home)).path))
        XCTAssertEqual(Removal.plan(home: home, tool: tool), [], "nothing left to remove")
    }

    func testClaudeCodeIsLeftToItsOwnCommandAndASkillFolderWithMoreIsKept() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: AgentSetup.Agent.claudeCode.folder(home), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"pistachio":{"command":"pst"}}}"#.utf8).write(to: AgentSetup.Agent.claudeCode.mcpFile(home))
        let skill = try XCTUnwrap(AgentSetup.Agent.claudeCode.skillFile(home))
        try fm.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: skill)
        try Data("mine".utf8).write(to: skill.deletingLastPathComponent().appendingPathComponent("notes.md"))

        let steps = Removal.plan(home: home, tool: tool)
        XCTAssertEqual(steps, [.claudeCodeServer])
        try Removal.perform(steps)
        XCTAssertTrue(fm.fileExists(atPath: AgentSetup.Agent.claudeCode.mcpFile(home).path), "Claude Code's file is never edited here")
        XCTAssertTrue(fm.fileExists(atPath: skill.path))
    }
}
