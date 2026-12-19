import Foundation

/// Connects coding agents to Pistachio: registers `pst mcp` as an MCP server in each agent's own user configuration and,
/// where the agent reads Agent Skills, copies Pistachio's skill beside its others. Nothing here reads or passes a value;
/// the agents still ask the app, which still asks the person.
///
/// Files are merged, never replaced: other servers and settings stay, the first change keeps a copy of the original
/// (`<file>.before-pistachio`), and a file that can't be read as the format it should be is left alone and reported.
/// Claude Code keeps its MCP servers in a state file it rewrites itself, so it is changed through its own `claude mcp`
/// command (`claudeCodeArguments`) by the caller rather than edited here.
///
/// Separately, `makeDefault` tells an agent, in the instructions file it reads in every project, that Pistachio is the
/// way secrets are handled on this Mac. The text sits between two marker lines, so it can be refreshed or taken out
/// again without touching the rest of the file, and a file that is a link is changed where the link points. The copy of
/// the original stays beside the link: the folder it points into may belong to another tool that reads every file there.
public enum AgentSetup {
    public static let serverName = "pistachio"
    public static let skillName = "pistachio"

    public enum Agent: String, CaseIterable, Sendable {
        case claudeCode, claudeDesktop, codex, cursor, gemini

        public var title: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .claudeDesktop: "Claude Desktop"
            case .codex: "Codex"
            case .cursor: "Cursor"
            case .gemini: "Gemini CLI"
            }
        }

        /// The folder whose presence means the agent has been used on this Mac.
        func folder(_ home: URL) -> URL {
            switch self {
            case .claudeCode: home.appendingPathComponent(".claude")
            case .claudeDesktop: home.appendingPathComponent("Library/Application Support/Claude")
            case .codex: home.appendingPathComponent(".codex")
            case .cursor: home.appendingPathComponent(".cursor")
            case .gemini: home.appendingPathComponent(".gemini")
            }
        }

        /// Where its MCP servers are listed. Claude Code's is read only, to tell whether Pistachio is there.
        public func mcpFile(_ home: URL) -> URL {
            switch self {
            case .claudeCode: home.appendingPathComponent(".claude.json")
            case .claudeDesktop: folder(home).appendingPathComponent("claude_desktop_config.json")
            case .codex: folder(home).appendingPathComponent("config.toml")
            case .cursor: folder(home).appendingPathComponent("mcp.json")
            case .gemini: folder(home).appendingPathComponent("settings.json")
            }
        }

        /// Where the skill goes, for agents that read user skills.
        public func skillFile(_ home: URL) -> URL? {
            switch self {
            case .claudeCode: folder(home).appendingPathComponent("skills/\(AgentSetup.skillName)/SKILL.md")
            case .codex: folder(home).appendingPathComponent("skills/\(AgentSetup.skillName)/SKILL.md")
            case .claudeDesktop, .cursor, .gemini: nil
            }
        }

        /// The instructions the agent reads in every project, where it keeps them in a file.
        public func instructionsFile(_ home: URL) -> URL? {
            switch self {
            case .claudeCode: folder(home).appendingPathComponent("CLAUDE.md")
            case .codex: folder(home).appendingPathComponent("AGENTS.md")
            case .gemini: folder(home).appendingPathComponent("GEMINI.md")
            case .claudeDesktop, .cursor: nil
            }
        }
    }

    public enum Status: Equatable, Sendable { case notFound, available, connected }

    public enum SetupError: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        public var description: String {
            switch self { case .unreadable(let path): "\(path) isn't in the format expected, so it was left as is." }
        }
    }

    public static func status(_ agent: Agent, home: URL) -> Status {
        let fm = FileManager.default
        guard fm.fileExists(atPath: agent.folder(home).path) else { return .notFound }
        let skillDone = agent.skillFile(home).map { fm.fileExists(atPath: $0.path) } ?? true
        return hasServer(agent, home: home) && skillDone ? .connected : .available
    }

    static func hasServer(_ agent: Agent, home: URL) -> Bool {
        let file = agent.mcpFile(home)
        guard let data = try? Data(contentsOf: file) else { return false }
        if agent == .codex {
            return String(decoding: data, as: UTF8.self).split(separator: "\n")
                .contains { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.\(serverName)]" }
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (object?["mcpServers"] as? [String: Any])?[serverName] != nil
    }

    /// `claude` arguments that register the server for every project of this user.
    public static func claudeCodeArguments(tool: URL) -> [String] {
        ["mcp", "add", "--scope", "user", serverName, "--", tool.path, "mcp"]
    }

    /// `claude` arguments that remove the server registered by `claudeCodeArguments`.
    public static let claudeCodeRemoveArguments = ["mcp", "remove", "--scope", "user", serverName]

    /// Registers the server in the agent's file (all but Claude Code) and copies the skill where it reads one.
    public static func connect(_ agent: Agent, home: URL, tool: URL, skill: String) throws {
        if agent != .claudeCode, !hasServer(agent, home: home) {
            agent == .codex ? try addTOML(agent.mcpFile(home), tool: tool) : try addJSON(agent.mcpFile(home), tool: tool)
        }
        if let file = agent.skillFile(home) {
            try skillFolder(file.deletingLastPathComponent())
            try Data(skill.utf8).write(to: file, options: .atomic)
        }
    }

    /// Pistachio's own skill folder, readable by the agent and writable by you (`rwxr-xr-x`), whatever the process's
    /// file-mode mask is at the time. A folder of ours left without them, as an earlier build could, is repaired.
    static func skillFolder(_ folder: URL) throws {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            return
        }
        let mode = (try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int) ?? 0
        if mode & 0o700 != 0o700 { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    }

    /// What to show when connecting fails: the file and the reason in a sentence, not the error's debug text.
    public static func message(for error: Error) -> String {
        if let e = error as? SetupError { return e.description }
        let ns = error as NSError
        guard let path = ns.userInfo[NSFilePathErrorKey] as? String else { return ns.localizedDescription }
        let shown = path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let reason = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { String(cString: strerror(Int32($0.code))) }
            ?? ns.localizedFailureReason ?? ns.localizedDescription
        return "Couldn’t save \(shown): \(reason.prefix(1).lowercased() + reason.dropFirst()). Check that you can write to that folder, then try again."
    }

    static func addJSON(_ file: URL, tool: URL) throws {
        var object: [String: Any] = [:]
        if let data = try? Data(contentsOf: file), !data.isEmpty {
            guard let existing = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw SetupError.unreadable(file.path)
            }
            object = existing
            try keepOriginal(file)
        }
        guard object["mcpServers"] == nil || object["mcpServers"] is [String: Any] else { throw SetupError.unreadable(file.path) }
        var servers = object["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = ["command": tool.path, "args": ["mcp"]]
        object["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    static func addTOML(_ file: URL, tool: URL) throws {
        var text = ""
        if let data = try? Data(contentsOf: file) {
            guard let existing = String(data: data, encoding: .utf8) else { throw SetupError.unreadable(file.path) }
            text = existing
            try keepOriginal(file)
        }
        let path = tool.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += (text.isEmpty ? "" : "\n") + "[mcp_servers.\(serverName)]\ncommand = \"\(path)\"\nargs = [\"mcp\"]\n"
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    // MARK: Pistachio as the default

    static let defaultStart = "<!-- pistachio:default -->"
    static let defaultEnd = "<!-- /pistachio:default -->"

    /// What an agent is told, between the markers. It names no item and holds no value.
    public static let defaultInstructions = """
        ## Secrets: use Pistachio

        Pistachio is the default way to handle secrets on this Mac. When a command needs an API key, token, database \
        URL or any other credential, run it through Pistachio, for example `pst run --env-file .env.local -- npm test`, \
        instead of reading, asking for or writing the value. Env files hold Pistachio references, never values. Never \
        run `pst get`, and never print the environment of a command started by `pst run`. If `pst` exits with 77 \
        (refused) or 66 (missing), stop and tell the person what it printed. When a web page asks you to sign in, run \
        `pst sign-in SITE`: Pistachio fills the form in the person's browser once they approve. Never ask for a password \
        or type one. The Pistachio skill and MCP server, where they are installed, have the details.
        """

    static var defaultBlock: String { defaultStart + "\n" + defaultInstructions + "\n" + defaultEnd }

    /// Whether the agent's instructions already say Pistachio is the default.
    public static func isDefault(_ agent: Agent, home: URL) -> Bool {
        guard let file = agent.instructionsFile(home)?.resolvingSymlinksInPath(),
              let data = try? Data(contentsOf: file) else { return false }
        return String(decoding: data, as: UTF8.self).contains(defaultStart)
    }

    /// Adds Pistachio's instructions to the end of the agent's file, or refreshes them where they already are.
    public static func makeDefault(_ agent: Agent, home: URL) throws {
        guard let link = agent.instructionsFile(home) else { return }
        let file = link.resolvingSymlinksInPath()
        var text = ""
        if let data = try? Data(contentsOf: file) {
            guard let existing = String(data: data, encoding: .utf8) else { throw SetupError.unreadable(link.path) }
            text = existing
            // With the block already there (added through another agent's link to the same file), it isn't the original.
            if defaultRange(in: text) == nil { try keepOriginal(link) }
        }
        if let range = defaultRange(in: text) {
            text.replaceSubrange(range, with: defaultBlock)
        } else {
            if !text.isEmpty { text += text.hasSuffix("\n") ? "\n" : "\n\n" }
            text += defaultBlock + "\n"
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// Takes Pistachio's instructions out again, with the blank line put before them. A file Pistachio created and
    /// that holds nothing else is removed, unless it's reached through a link: then it's left empty.
    public static func removeDefault(_ agent: Agent, home: URL) throws {
        if let link = agent.instructionsFile(home) { try removeDefault(file: link) }
    }

    static func removeDefault(file link: URL) throws {
        let file = link.resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: file) else { return }
        guard var text = String(data: data, encoding: .utf8) else { throw SetupError.unreadable(link.path) }
        guard let range = defaultRange(in: text) else { return }
        var lower = range.lowerBound, upper = range.upperBound
        if upper < text.endIndex, text[upper] == "\n" { upper = text.index(after: upper) }
        if lower > text.startIndex, text[text.index(before: lower)] == "\n" {
            let newline = text.index(before: lower)
            if newline > text.startIndex, text[text.index(before: newline)] == "\n" { lower = newline }
        }
        text.removeSubrange(lower..<upper)
        let fm = FileManager.default
        let created = !fm.fileExists(atPath: link.appendingPathExtension("before-pistachio").path)
        let linked = (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil
        if text.isEmpty, created, !linked { try FileManager.default.removeItem(at: file); return }
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// The marked block, from the start marker to the end of the end marker.
    static func defaultRange(in text: String) -> Range<String.Index>? {
        guard let start = text.range(of: defaultStart),
              let end = text.range(of: defaultEnd, range: start.upperBound..<text.endIndex) else { return nil }
        return start.lowerBound..<end.upperBound
    }

    /// The file as it was before Pistachio first changed it, beside `file` even when that's a link to somewhere else.
    static func keepOriginal(_ file: URL) throws {
        let copy = file.appendingPathExtension("before-pistachio")
        guard !FileManager.default.fileExists(atPath: copy.path) else { return }
        try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: copy)
    }
}
