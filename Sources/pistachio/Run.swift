import Foundation
import PistachioCore

// Starting a command with values filled in: shared by `pst run`, `pst check` and the MCP server.
// Nothing here exits; callers turn a RunError into an exit code or a tool error.

/// Why a request or a run couldn't go ahead.
enum RunError: Error {
    case usage(String)          // exit 64
    case unreadable(String)     // exit 66: an env file
    case missing([String])      // exit 66
    case refused([String])      // exit 77
    case unreachable(String)    // exit 69
    case failed(String)         // exit 1
}

/// What to load into a command's environment.
struct RunSpec {
    var envFiles: [String] = []
    /// `project/environment` scopes loaded without a file.
    var scopes: [String] = []
    /// NAME=ID pairs delivered as temporary files.
    var fileArgs: [(name: String, id: String)] = []
    /// The folder relative env file paths are read from.
    var cwd: String
    /// Swap the long-lived AWS key for short-lived credentials from STS: GetSessionToken, or AssumeRole with a role.
    var aws: (role: String?, duration: TimeInterval)?
}

/// The command's environment with values filled in, the values to hide in its output, and the private folder
/// holding key files. Call `cleanUp()` when the command has ended.
struct PreparedRun {
    var environment: [String: String]
    var secretValues: [String]
    var tempDir: URL?
    /// Keys held back for `--proxy`: the command has placeholders instead.
    var proxies: [ProxyRoute] = []

    func cleanUp() { if let tempDir { try? FileManager.default.removeItem(at: tempDir) } }
}

/// `base` with env files, environments and key files applied: references still in place, nothing asked yet.
/// An environment with a record loads the record's variables. Until `env migrate` has checked it, what the older
/// path-based lookup finds is added too, so nothing that worked before stops working; `notes` says what differs.
func plannedEnvironment(_ spec: RunSpec, base: [String: String], call: (Request) throws -> Response,
                        notes: (String) -> Void = { FileHandle.standardError.write(Data(("pistachio: " + $0 + "\n").utf8)) }) throws -> [String: String] {
    var env = base
    for path in spec.envFiles {
        let full = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: spec.cwd, isDirectory: true)).standardizedFileURL.path
        do { for (k, v) in try EnvFile.load(full) { env[k] = v } }
        catch { throw RunError.unreadable("cannot read \(full): \(error.localizedDescription)") }
    }
    if !spec.scopes.isEmpty {
        let listed = try call(Request(op: "list"))
        guard listed.ok else { throw RunError.failed(listed.error ?? "the app refused the request") }
        let all = listed.secrets ?? []
        let recorded = try call(Request(op: "environments", names: spec.scopes))
        guard recorded.ok else { throw RunError.failed(recorded.error ?? "the app refused the request") }
        // As before records: the environment's own items always, shared items only where nothing set the name.
        func loadLegacy(_ found: [String: String]) {
            for (name, id) in found where !(ItemID(id)?.isShared ?? true) || env[name] == nil { env[name] = References.scheme + id }
        }
        for scope in spec.scopes {
            let legacy = EnvironmentRecords.legacy(scope: scope, items: all)
            guard let record = recorded.environments?.first(where: { $0.scope == scope }) else {
                if legacy.isEmpty { throw RunError.missing(["\(scope)/*"]) }
                loadLegacy(legacy)
                notes("\(scope) has no environment record yet; `pst env migrate` makes one so it works the same on every Mac")
                continue
            }
            if record.variables.isEmpty && legacy.isEmpty { throw RunError.missing(["\(scope)/*"]) }
            for (name, entry) in record.variables { env[name] = entry.envValue }
            let extra = legacy.filter { record.variables[$0.key] == nil }
            if extra.isEmpty { continue }
            if record.legacyChecked {
                notes("not loaded, not in \(scope)'s record: \(extra.keys.sorted().joined(separator: ", ")) (add with pst env set \(scope) NAME=ID)")
            } else {
                loadLegacy(extra)
                notes("loaded from old file locations, not yet in \(scope)'s record: \(extra.keys.sorted().joined(separator: ", ")); run `pst env migrate`")
            }
        }
    }
    for f in spec.fileArgs { env[f.name] = References.fileScheme + f.id }
    return env
}

/// The item IDs an environment refers to, as `pistachio://` or `pistachio-file://` references.
func referencedIDs(_ env: [String: String]) -> [String] {
    Array(Set(References.names(in: env) + References.fileReferences(in: env).values)).sorted()
}

/// `pst check`'s other arguments: IDs separated by commas, or `NAME=pistachio://ID` written as for a command. The text
/// after `=` may be a secret someone typed in place of a reference, so errors name the variable and nothing else.
func checkedIDs(_ argument: String) throws -> [String] {
    guard let eq = argument.firstIndex(of: "=") else { return argument.split(separator: ",").map(String.init) }
    let name = String(argument[..<eq]), ids = referencedIDs([name: String(argument[argument.index(after: eq)...])])
    guard !name.isEmpty, !ids.isEmpty else { throw RunError.usage("\(name)= takes a reference, such as \(name.isEmpty ? "NAME" : name)=pistachio://shop/development/KEY") }
    return ids
}

/// Asks for every value `env` refers to and fills them in. Missing or refused items throw; nothing is filled in
/// unless everything was released.
func prepareRun(_ spec: RunSpec, env planned: [String: String], masking: Bool, proxy: Bool = false,
                call: (Request) throws -> Response) throws -> PreparedRun {
    var env = planned
    // Variables that are exactly one reference, for --proxy to hold back.
    var wholeReferences: [String: String] = [:]
    for (k, v) in env { if let id = References.wholeReference(v) { wholeReferences[k] = id } }
    let fileRefs = References.fileReferences(in: env)
    let names = referencedIDs(env)
    if proxy && names.isEmpty { throw RunError.usage("--proxy needs an OPENAI_API_KEY or ANTHROPIC_API_KEY reference") }
    guard !names.isEmpty else { return PreparedRun(environment: env, secretValues: [], tempDir: nil) }
    let r = try call(Request(op: "get", names: names))
    guard r.ok else { throw RunError.failed(r.error ?? "the app refused the request") }
    if let m = r.missing, !m.isEmpty { throw RunError.missing(m) }
    if let d = r.denied, !d.isEmpty { throw RunError.refused(d) }
    let values = r.values ?? [:]
    guard names.allSatisfy({ values[$0] != nil }) else { throw RunError.failed("the app did not return every requested value") }
    env = References.resolve(env: env, with: values)
    let proxies: [ProxyRoute]
    do { proxies = proxy ? try holdBackProxiedKeys(&env, values: values, references: wholeReferences) : [] }
    catch { throw RunError.usage(String(describing: error)) }
    var tempDir: URL?
    if !fileRefs.isEmpty {
        // A private folder of owner-only files, removed when the command ends.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pistachio-run-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var filesByID: [String: URL] = [:]
            for (key, id) in fileRefs.sorted(by: { $0.key < $1.key }) {
                if let file = filesByID[id] { env[key] = file.path; continue }
                let file = dir.appendingPathComponent(UUID().uuidString)
                guard FileManager.default.createFile(atPath: file.path, contents: Data(values[id]!.utf8),
                                                     attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
                filesByID[id] = file
                env[key] = file.path
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw RunError.failed("couldn't write a temporary file for \(fileRefs.keys.sorted().joined(separator: ", ")): \(error.localizedDescription)")
        }
        tempDir = dir
    }
    let masked = Set(r.masked ?? names)
    let secrets = masking ? values.filter { masked.contains($0.key) }.map(\.value) : []
    var masks = secrets
    if let aws = spec.aws {
        // The long-lived key must come from Pistachio, so it never reaches the command.
        guard let idRef = wholeReferences["AWS_ACCESS_KEY_ID"], let secretRef = wholeReferences["AWS_SECRET_ACCESS_KEY"],
              let id = values[idRef], let secret = values[secretRef] else {
            tempDir.map { try? FileManager.default.removeItem(at: $0) }
            throw RunError.usage("short-lived AWS credentials need AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY as pistachio:// references")
        }
        switch AWSSTS.mint(accessKeyID: id, secret: secret, role: aws.role, duration: aws.duration) {
        case .success(let c):
            env["AWS_ACCESS_KEY_ID"] = c.accessKeyID
            env["AWS_SECRET_ACCESS_KEY"] = c.secretAccessKey
            env["AWS_SESSION_TOKEN"] = c.sessionToken
            env["AWS_CREDENTIAL_EXPIRATION"] = c.expiration
            masks += [secret, c.secretAccessKey, c.sessionToken]
        case .failure(let f):
            tempDir.map { try? FileManager.default.removeItem(at: $0) }
            throw RunError.failed(f.description)
        }
    }
    return PreparedRun(environment: env, secretValues: masking ? masks : [], tempDir: tempDir, proxies: proxies)
}

/// Reads `pipe` to its end on a background queue, hiding `secrets`, and hands each masked chunk to `sink`.
func pumpMasked(_ pipe: Pipe, secrets: [String], group: DispatchGroup, sink: @escaping @Sendable (Data) -> Void) {
    group.enter()
    DispatchQueue.global().async {
        var masker = Masker(secrets: secrets)
        let handle = pipe.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            let out = masker.feed(chunk)
            if !out.isEmpty { sink(out) }
        }
        let tail = masker.flush()
        if !tail.isEmpty { sink(tail) }
        group.leave()
    }
}

// MARK: - starting the command

/// Starts the command `pst run` runs as its own responsible process, so macOS asks for that command's own access to
/// protected files and folders (TCC) and keeps any grant on it, never on Pistachio's tool. Under an app that hands
/// responsibility to the tool, such as an agent app starting `pst mcp`, every command would otherwise borrow the
/// tool's permissions (SnackStudio/pistachio#206). The call that does it is private to macOS; when it isn't there,
/// the command starts as before. It changes nothing the app sees: the caller is still known by its process and parents.
enum CommandSpawn {
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    // RTLD_DEFAULT: search every image already loaded.
    private static let anyImage = UnsafeMutableRawPointer(bitPattern: -2)
    private static let disclaim = dlsym(anyImage, "responsibility_spawnattrs_setdisclaim").map { unsafeBitCast($0, to: Disclaim.self) }

    /// Whether commands start as their own responsible process on this Mac.
    static var disclaims: Bool { disclaim != nil }

    /// The process macOS holds responsible for `pid`, or nil when it can't say. For tests.
    static func responsible(for pid: pid_t) -> pid_t? {
        dlsym(anyImage, "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: Responsible.self)(pid) }
    }

    /// Starts `/usr/bin/env command…` with exactly `environment`, so the command is found on that environment's PATH.
    /// With `replacing`, this process becomes the command, as exec does, and returns only with the error. Otherwise
    /// `output` and `errors`, when given, take the command's standard output and error (their other ends are closed
    /// in the command), and it returns the command's process ID. Standard input is shared.
    static func start(_ command: [String], environment: [String: String], replacing: Bool,
                      output: Pipe? = nil, errors: Pipe? = nil) -> Result<pid_t, POSIXError> {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        if let disclaim { _ = disclaim(&attributes, 1) }
        if replacing { posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC)) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (pipe, fd) in [(output, STDOUT_FILENO), (errors, STDERR_FILENO)] {
            guard let pipe else { continue }
            posix_spawn_file_actions_adddup2(&actions, pipe.fileHandleForWriting.fileDescriptor, fd)
            posix_spawn_file_actions_addclose(&actions, pipe.fileHandleForReading.fileDescriptor)
            posix_spawn_file_actions_addclose(&actions, pipe.fileHandleForWriting.fileDescriptor)
        }

        let argv = (["/usr/bin/env"] + command).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/usr/bin/env", &actions, &attributes, argv, envp)
        guard status == 0 else { return .failure(POSIXError(POSIXErrorCode(rawValue: status) ?? .EINVAL)) }
        // This process keeps only the reading ends, so each stream ends when the command closes it.
        try? output?.fileHandleForWriting.close()
        try? errors?.fileHandleForWriting.close()
        return .success(pid)
    }

    /// Waits for the command and returns the exit code `pst run` passes on: the command's own, or 128 plus the
    /// signal that ended it.
    static func wait(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}
