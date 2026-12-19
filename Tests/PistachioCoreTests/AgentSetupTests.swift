import Foundation
import XCTest
@testable import PistachioCore

final class AgentSetupTests: XCTestCase {
    private var home: URL!
    private let tool = URL(fileURLWithPath: "/Users/me/.local/bin/pst")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-setup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private func make(_ agent: AgentSetup.Agent) throws {
        try FileManager.default.createDirectory(at: agent.folder(home), withIntermediateDirectories: true)
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testAnAgentNeverUsedHereIsNotOffered() {
        for agent in AgentSetup.Agent.allCases { XCTAssertEqual(AgentSetup.status(agent, home: home), .notFound) }
    }

    func testJSONAgentsKeepTheirOtherServersAndSettings() throws {
        for agent in [AgentSetup.Agent.claudeDesktop, .cursor, .gemini] {
            try make(agent)
            let file = agent.mcpFile(home)
            let before = #"{"theme":"dark","mcpServers":{"other":{"command":"other-server"}}}"#
            try Data(before.utf8).write(to: file)
            XCTAssertEqual(AgentSetup.status(agent, home: home), .available)

            try AgentSetup.connect(agent, home: home, tool: tool, skill: "skill")
            let object = try json(file)
            XCTAssertEqual(object["theme"] as? String, "dark")
            let servers = try XCTUnwrap(object["mcpServers"] as? [String: Any])
            XCTAssertNotNil(servers["other"], agent.title)
            let ours = try XCTUnwrap(servers["pistachio"] as? [String: Any])
            XCTAssertEqual(ours["command"] as? String, tool.path)
            XCTAssertEqual(ours["args"] as? [String], ["mcp"])
            XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("before-pistachio"), encoding: .utf8), before)
            XCTAssertEqual(AgentSetup.status(agent, home: home), .connected)
        }
    }

    func testAMissingConfigFileIsCreated() throws {
        try make(.cursor)
        try AgentSetup.connect(.cursor, home: home, tool: tool, skill: "skill")
        XCTAssertNotNil((try json(AgentSetup.Agent.cursor.mcpFile(home))["mcpServers"] as? [String: Any])?["pistachio"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentSetup.Agent.cursor.mcpFile(home).appendingPathExtension("before-pistachio").path))
    }

    func testAFileThatIsntJSONIsLeftAlone() throws {
        try make(.gemini)
        let file = AgentSetup.Agent.gemini.mcpFile(home)
        let text = "{ // a comment the parser can't read\n \"mcpServers\": {} }"
        try Data(text.utf8).write(to: file)
        XCTAssertThrowsError(try AgentSetup.connect(.gemini, home: home, tool: tool, skill: "skill")) { error in
            XCTAssertEqual(error as? AgentSetup.SetupError, .unreadable(file.path))
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
    }

    func testCodexGetsATableAndTheSkillOnce() throws {
        try make(.codex)
        let file = AgentSetup.Agent.codex.mcpFile(home)
        try Data("model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"other\"".utf8).write(to: file)
        try AgentSetup.connect(.codex, home: home, tool: tool, skill: "---\nname: pistachio\n---\n")
        try AgentSetup.connect(.codex, home: home, tool: tool, skill: "---\nname: pistachio\n---\n")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"other\"\n"))
        XCTAssertEqual(text.components(separatedBy: "[mcp_servers.pistachio]").count, 2, "added once")
        XCTAssertTrue(text.hasSuffix("[mcp_servers.pistachio]\ncommand = \"\(tool.path)\"\nargs = [\"mcp\"]\n"))
        let skill = try XCTUnwrap(AgentSetup.Agent.codex.skillFile(home))
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "---\nname: pistachio\n---\n")
        XCTAssertEqual(AgentSetup.status(.codex, home: home), .connected)
    }

    func testClaudeCodeIsConnectedOnlyWithItsServerAndSkill() throws {
        try make(.claudeCode)
        let state = AgentSetup.Agent.claudeCode.mcpFile(home)
        try Data(#"{"projects":{}}"#.utf8).write(to: state)
        try AgentSetup.connect(.claudeCode, home: home, tool: tool, skill: "skill")
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), #"{"projects":{}}"#, "its state file is never edited")
        XCTAssertEqual(AgentSetup.status(.claudeCode, home: home), .available, "skill alone isn't enough")
        try Data(#"{"mcpServers":{"pistachio":{"command":"pst"}}}"#.utf8).write(to: state)
        XCTAssertEqual(AgentSetup.status(.claudeCode, home: home), .connected)
        XCTAssertEqual(AgentSetup.claudeCodeArguments(tool: tool), ["mcp", "add", "--scope", "user", "pistachio", "--", tool.path, "mcp"])
    }

    func testSkillFolderLeftWithoutListPermissionIsRepaired() throws {
        try make(.codex)
        let skill = try XCTUnwrap(AgentSetup.Agent.codex.skillFile(home))
        let folder = skill.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o600])
        try AgentSetup.connect(.codex, home: home, tool: tool, skill: "fixture skill")
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "fixture skill")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o755)
    }

    func testNewSkillFolderIsReadableWhateverTheMask() throws {
        try make(.claudeCode)
        let old = umask(0o177)
        defer { umask(old) }
        try AgentSetup.connect(.claudeCode, home: home, tool: tool, skill: "fixture skill")
        let folder = try XCTUnwrap(AgentSetup.Agent.claudeCode.skillFile(home)).deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o755)
    }

    func testFailureMessageNamesTheFileInASentence() {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                            userInfo: [NSFilePathErrorKey: NSHomeDirectory() + "/.codex/skills/pistachio/SKILL.md", NSUnderlyingErrorKey: underlying])
        XCTAssertEqual(AgentSetup.message(for: error),
                       "Couldn’t save ~/.codex/skills/pistachio/SKILL.md: permission denied. Check that you can write to that folder, then try again.")
    }

    // MARK: Pistachio as the default

    func testDefaultIsAddedOnceAfterTheExistingInstructionsAndRemovedCleanly() throws {
        let agent = AgentSetup.Agent.claudeCode
        try make(agent)
        let file = try XCTUnwrap(agent.instructionsFile(home))
        let before = "# Mine\n\nKeep answers short.\n"
        try Data(before.utf8).write(to: file)
        XCTAssertFalse(AgentSetup.isDefault(agent, home: home))

        try AgentSetup.makeDefault(agent, home: home)
        try AgentSetup.makeDefault(agent, home: home)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(before + "\n<!-- pistachio:default -->\n"))
        XCTAssertEqual(text.components(separatedBy: "<!-- pistachio:default -->").count, 2)
        XCTAssertTrue(text.contains("pst run"))
        XCTAssertTrue(AgentSetup.isDefault(agent, home: home))
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("before-pistachio"), encoding: .utf8), before)

        try AgentSetup.removeDefault(agent, home: home)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), before)
        XCTAssertFalse(AgentSetup.isDefault(agent, home: home))
    }

    func testDefaultRefreshesItsBlockInPlace() throws {
        let agent = AgentSetup.Agent.codex
        try make(agent)
        let file = try XCTUnwrap(agent.instructionsFile(home))
        try Data("A\n\n<!-- pistachio:default -->\nold words\n<!-- /pistachio:default -->\n\nB\n".utf8).write(to: file)
        try AgentSetup.makeDefault(agent, home: home)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("old words"))
        XCTAssertTrue(text.hasPrefix("A\n\n<!-- pistachio:default -->\n## Secrets"))
        XCTAssertTrue(text.hasSuffix("<!-- /pistachio:default -->\n\nB\n"))
    }

    func testADefaultFileItCreatedIsRemovedWithIt() throws {
        let agent = AgentSetup.Agent.gemini
        try make(agent)
        let file = try XCTUnwrap(agent.instructionsFile(home))
        try AgentSetup.makeDefault(agent, home: home)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try AgentSetup.removeDefault(agent, home: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testDefaultWritesWhereALinkPointsAndKeepsTheLink() throws {
        let agent = AgentSetup.Agent.claudeCode
        try make(agent)
        let target = home.appendingPathComponent("dotfiles/CLAUDE.md")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Mine\n".utf8).write(to: target)
        let file = try XCTUnwrap(agent.instructionsFile(home))
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)

        try AgentSetup.makeDefault(agent, home: home)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), target.path)
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("<!-- pistachio:default -->"))
        XCTAssertTrue(AgentSetup.isDefault(agent, home: home))
    }

    /// Claude Code and Codex both linked to one file in a folder another tool owns, which may refuse files it doesn't know.
    func testLinkedInstructionsLeaveNothingBesideTheirTarget() throws {
        let fm = FileManager.default
        let store = home.appendingPathComponent("store/rules"), target = store.appendingPathComponent("AGENTS.md")
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        for before in ["Mine\n", ""] {
            try Data(before.utf8).write(to: target)
            let agents = [AgentSetup.Agent.claudeCode, .codex]
            for agent in agents {
                try make(agent)
                let link = try XCTUnwrap(agent.instructionsFile(home))
                try? fm.removeItem(at: link)
                try? fm.removeItem(at: link.appendingPathExtension("before-pistachio"))
                try fm.createSymbolicLink(at: link, withDestinationURL: target)
                try AgentSetup.makeDefault(agent, home: home)
            }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.path), ["AGENTS.md"])
            let copies = try agents.map { try XCTUnwrap($0.instructionsFile(home)).appendingPathExtension("before-pistachio") }
            XCTAssertEqual(try String(contentsOf: copies[0], encoding: .utf8), before)
            XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: copies[0].path), "a copy, not another link")
            XCTAssertFalse(fm.fileExists(atPath: copies[1].path), "the file already held Pistachio's text")

            try AgentSetup.removeDefault(.codex, home: home)
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before, "even an empty file stays")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.path), ["AGENTS.md"])
        }
    }

    func testADefaultFileItCreatedAndRefreshedIsStillRemoved() throws {
        let agent = AgentSetup.Agent.gemini
        try make(agent)
        try AgentSetup.makeDefault(agent, home: home)
        try AgentSetup.makeDefault(agent, home: home)
        try AgentSetup.removeDefault(agent, home: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(agent.instructionsFile(home)).path))
    }

    func testAgentsWithoutAnInstructionsFileAreLeftAlone() throws {
        for agent in [AgentSetup.Agent.claudeDesktop, .cursor] {
            try make(agent)
            XCTAssertNil(agent.instructionsFile(home))
            try AgentSetup.makeDefault(agent, home: home)
            XCTAssertFalse(AgentSetup.isDefault(agent, home: home))
        }
    }

    func testRemovalListsAndTakesOutTheDefault() throws {
        let agent = AgentSetup.Agent.codex
        try make(agent)
        try AgentSetup.makeDefault(agent, home: home)
        let file = try XCTUnwrap(agent.instructionsFile(home))
        let steps = Removal.plan(home: home, tool: nil)
        XCTAssertTrue(steps.contains(.defaultInstructions(agent, file)))
        try Removal.perform(steps)
        XCTAssertFalse(AgentSetup.isDefault(agent, home: home))
    }
}
