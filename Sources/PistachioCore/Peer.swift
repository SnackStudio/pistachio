import Darwin
import Foundation

/// Who is on the other end of a broker connection.
public struct PeerInfo: Codable, Sendable, Hashable {
    public var pid: Int32
    public var path: String
    public var cwd: String
    /// Names of the caller's ancestors, nearest first, without the caller itself.
    public var chain: [String]
    /// The caller's command line, as the kernel has it.
    public var arguments: [String]
    /// True when the caller is the `latchkey` tool signed by the same team as this process, whichever name ran it
    /// (`pst`, `pistachio`, `lk` or `latchkey`). Anything else talking to the socket is shown by its path.
    public var isPistachioTool: Bool
    /// The caller's ancestors, nearest first, matching `chain`, each with its start time so a reused process ID
    /// doesn't pass for the original.
    public var ancestors: [ProcessStamp]
    /// True when the caller is Latchkey's own Safari extension, checked by signature on the extension's socket.
    public var isSafariExtension = false
    /// Set only after the browser helper passes its dedicated signed gate; never taken from request JSON.
    public var nativeBrowser: String? = nil
    public var isWebExtension: Bool { isSafariExtension || nativeBrowser != nil }
    public var webExtensionName: String? { isSafariExtension ? "Safari" : nativeBrowser }

    public init(pid: Int32, path: String, cwd: String, chain: [String], arguments: [String] = [], isPistachioTool: Bool = false,
                ancestors: [ProcessStamp] = []) {
        self.pid = pid
        self.path = path
        self.cwd = cwd
        self.chain = chain
        self.arguments = arguments
        self.isPistachioTool = isPistachioTool
        self.ancestors = ancestors
    }

    /// True when the caller is the `ssh` client forwarding a socket from another computer: the request was made
    /// there, so this Mac's view of the caller (folder, command, parents) says nothing about it.
    public var isSSHForward: Bool { (path as NSString).lastPathComponent == "ssh" }

    /// The command a signed `latchkey run` is about to start (what follows its options), or nil for anything else:
    /// only Latchkey's own tool can be trusted to start what its command line says.
    public var runCommand: [String]? {
        guard isPistachioTool, arguments.count > 1, arguments[1] == "run" else { return nil }
        var i = 2
        while i < arguments.count {
            let a = arguments[i]
            if a == "--" { i += 1; break }
            if ["--env-file", "--env", "--file", "--aws-role", "--aws-for", "--proxy-models", "--proxy-requests"].contains(a) {
                guard i + 1 < arguments.count else { return nil }
                i += 2; continue
            }
            if a.hasPrefix("--env-file=") || ["--no-masking", "--proxy", "--aws-session"].contains(a) { i += 1; continue }
            if a.hasPrefix("-") { return nil }
            break
        }
        return i < arguments.count ? Array(arguments[i...]) : nil
    }

    /// Programs that only pass a command along; a session grant ties itself to the first ancestor that isn't one.
    static let launchers: Set<String> = ["zsh", "bash", "sh", "dash", "fish", "tcsh", "csh", "ksh", "login", "sudo", "env",
                                         "nohup", "tmux", "screen", "latchkey", "lk", "pistachio", "pst", "pist", "xargs", "make", "npx", "npm", "pnpm", "yarn", "bun"]

    /// Helpers an app starts a tool through that aren't the app itself: Claude's desktop app starts MCP servers
    /// through `disclaimer`. Skipped when naming who asks; a session grant still lasts only as long as the helper.
    public static let helpers: Set<String> = ["disclaimer"]

    /// The process a session grant should last as long as: the nearest ancestor that isn't a shell or launcher,
    /// usually the agent (`claude`, `codex`, `cursor`).
    public var sessionProcess: (name: String, stamp: ProcessStamp)? {
        for (name, stamp) in zip(chain, ancestors) where !Self.launchers.contains(name.lowercased()) {
            return (name, stamp)
        }
        return nil
    }

    /// The command line to show: the program's name, then its arguments, quoted where needed.
    public var commandLine: String { Self.join(arguments) }

    /// The command line with likely secrets replaced, for the log, the approval panel and the system sheet.
    public var redactedCommandLine: String { Self.join(arguments.isEmpty ? [] : [arguments[0]] + Redact.arguments(Array(arguments.dropFirst()))) }

    static func join(_ arguments: [String]) -> String {
        guard let first = arguments.first else { return "" }
        let quoted = arguments.dropFirst().map { a in
            a.isEmpty || a.contains(where: { " \"'$`\\".contains($0) }) ? "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'" : a
        }
        return ([(first as NSString).lastPathComponent] + quoted).joined(separator: " ")
    }

    /// The process ID on the other end of a Unix socket, or 0.
    public static func pid(of fd: Int32) -> pid_t {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        let SOL_LOCAL_: Int32 = 0
        let LOCAL_PEERPID_: Int32 = 0x002
        return getsockopt(fd, SOL_LOCAL_, LOCAL_PEERPID_, &pid, &len) == 0 ? pid : 0
    }

    public static func of(socket fd: Int32) -> PeerInfo {
        let pid = pid(of: fd)
        guard pid > 0 else { return PeerInfo(pid: 0, path: "", cwd: "", chain: []) }
        // libproc reads are PID-based; a reused PID must never supply another process's grant context.
        guard let began = started(pid) else { return PeerInfo(pid: pid, path: "", cwd: "", chain: []) }
        var chain: [String] = []
        var ancestors: [ProcessStamp] = []
        var cur = parent(of: pid)
        var hops = 0
        while cur > 1, hops < 10 {
            let p = path(of: cur)
            chain.append(p.isEmpty ? "pid \(cur)" : (p as NSString).lastPathComponent)
            ancestors.append(ProcessStamp(pid: cur, started: started(cur) ?? 0))
            cur = parent(of: cur)
            hops += 1
        }
        let path = path(of: pid), cwd = cwd(of: pid), arguments = arguments(of: pid)
        let isTool = CodeIdentity.ownTeam.map { CodeIdentity.peer(fd, is: CodeIdentity.toolIdentifier, team: $0) } ?? false
        guard let ended = started(pid), began == ended else {
            return PeerInfo(pid: pid, path: "", cwd: "", chain: [])
        }
        return PeerInfo(pid: pid, path: path, cwd: cwd, chain: chain, arguments: arguments,
                        isPistachioTool: isTool, ancestors: ancestors)
    }

    /// A process's arguments from the kernel (KERN_PROCARGS2: argc, the executable path, padding, then argv).
    public static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    public static func path(of pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : ""
    }

    /// When a process started (seconds since 1970), or nil if it isn't running.
    public static func started(_ pid: pid_t) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    public static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        return n == size ? pid_t(info.pbi_ppid) : 0
    }

    public static func cwd(of pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard n == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }
}

/// A process, told apart from a later one that reuses its ID by when it started.
public struct ProcessStamp: Codable, Sendable, Hashable {
    public var pid: Int32
    public var started: Double

    public init(pid: Int32, started: Double) {
        self.pid = pid
        self.started = started
    }

    /// True while this same process is still running.
    public var isRunning: Bool { PeerInfo.started(pid).map { abs($0 - started) < 0.001 } ?? false }
}
