import Foundation

/// Undoes what setting Pistachio up changed outside the app, before you move it to the Trash: the command-line tool's
/// links, Pistachio's MCP server entry in each agent's configuration, its skill folders, and the instructions that make
/// it the agents' default. It never touches stored
/// items, their history or the access log, which live in the keychain and need their own confirmation to delete.
///
/// Every step is listed first (`plan`) and only taken after you confirm (`perform`). Each removes only what Pistachio
/// added: a link that points at this app's tool, the `pistachio` server entry (other servers and settings stay; the
/// `.before-pistachio` copy of the original is kept), and a skill folder holding nothing but Pistachio's skill.
/// Claude Code's servers live in a file it rewrites itself, so that step is its own `claude mcp remove` command, run by
/// the caller, and so is unregistering Open at login.
public enum Removal {
    public enum Step: Hashable, Sendable {
        /// A command-line link in ~/.local/bin that points at this app's tool.
        case toolLink(URL)
        /// Pistachio's server entry in an agent's JSON or TOML configuration.
        case serverEntry(AgentSetup.Agent, URL)
        /// A skill folder that holds only Pistachio's SKILL.md.
        case skillFolder(URL)
        /// Pistachio's marked instructions in an agent's instructions file (`AgentSetup.makeDefault`).
        case defaultInstructions(AgentSetup.Agent, URL)
        /// Pistachio's server in Claude Code, removed with `claude mcp remove --scope user pistachio`.
        case claudeCodeServer

        /// One line for the confirmation, with the home folder shown as `~`.
        public func describe(home: URL) -> String {
            func shown(_ url: URL) -> String { url.path.replacingOccurrences(of: home.path, with: "~") }
            switch self {
            case .toolLink(let url): return "Remove the link \(shown(url))"
            case .serverEntry(let agent, let url): return "Remove Pistachio from \(agent.title)'s \(shown(url))"
            case .skillFolder(let url): return "Remove the skill folder \(shown(url))"
            case .defaultInstructions(let agent, let url): return "Remove Pistachio's instructions from \(agent.title)'s \(shown(url))"
            case .claudeCodeServer: return "Remove Pistachio from Claude Code (claude mcp remove)"
            }
        }
    }

    public static let toolNames = ["pst", "pist", "pistachio", "lk", "latchkey"]

    /// What would be removed. `tool` is this app's bundled command-line tool; links elsewhere are left alone.
    public static func plan(home: URL, tool: URL?) -> [Step] {
        let fm = FileManager.default
        var steps: [Step] = []
        if let tool {
            for name in toolNames {
                let link = home.appendingPathComponent(".local/bin/\(name)")
                if let dest = try? fm.destinationOfSymbolicLink(atPath: link.path),
                   URL(fileURLWithPath: dest, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path == tool.standardizedFileURL.path {
                    steps.append(.toolLink(link))
                }
            }
        }
        for agent in AgentSetup.Agent.allCases where AgentSetup.hasServer(agent, home: home) {
            steps.append(agent == .claudeCode ? .claudeCodeServer : .serverEntry(agent, agent.mcpFile(home)))
        }
        for agent in AgentSetup.Agent.allCases {
            guard let skill = agent.skillFile(home) else { continue }
            let folder = skill.deletingLastPathComponent()
            if let contents = try? fm.contentsOfDirectory(atPath: folder.path), contents == ["SKILL.md"] {
                steps.append(.skillFolder(folder))
            }
        }
        for agent in AgentSetup.Agent.allCases where AgentSetup.isDefault(agent, home: home) {
            if let file = agent.instructionsFile(home) { steps.append(.defaultInstructions(agent, file)) }
        }
        return steps
    }

    /// Takes the steps the caller can take itself; `.claudeCodeServer` is skipped and left for the caller. Stops at
    /// the first failure, so what was done before it stays done and what follows isn't attempted.
    public static func perform(_ steps: [Step]) throws {
        let fm = FileManager.default
        for step in steps {
            switch step {
            case .toolLink(let link): try fm.removeItem(at: link)
            case .serverEntry(let agent, let file): try agent == .codex ? removeTOML(file) : removeJSON(file)
            case .skillFolder(let folder): try fm.removeItem(at: folder)
            case .defaultInstructions(_, let file): try AgentSetup.removeDefault(file: file)
            case .claudeCodeServer: continue
            }
        }
    }

    static func removeJSON(_ file: URL) throws {
        let data = try Data(contentsOf: file)
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var servers = object["mcpServers"] as? [String: Any] else { throw AgentSetup.SetupError.unreadable(file.path) }
        servers[AgentSetup.serverName] = nil
        object["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: file, options: .atomic)
    }

    /// Drops the `[mcp_servers.pistachio]` table: its header and every line up to the next table or the end, and the
    /// blank line Pistachio put before it.
    static func removeTOML(_ file: URL) throws {
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw AgentSetup.SetupError.unreadable(file.path) }
        var lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.\(AgentSetup.serverName)]" })
        else { return }
        var end = start + 1
        while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
        // The file's final newline (an empty last element) stays.
        if end == lines.count, lines.last == "", end > start + 1 { end -= 1 }
        // Keep a blank line that separates this table from the next one.
        if end < lines.count, end > start + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        var first = start
        if first > 0, lines[first - 1].trimmingCharacters(in: .whitespaces).isEmpty { first -= 1 }
        lines.removeSubrange(first..<end)
        try Data(lines.joined(separator: "\n").utf8).write(to: file, options: .atomic)
    }
}
