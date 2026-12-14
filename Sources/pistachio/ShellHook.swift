import Foundation
import PistachioCore

/// `pst shell-hook zsh|bash` prints a hook for the shell's startup file; after each change of folder it runs
/// `pst shell-env`, whose output the shell evaluates. Entering a folder whose `.env` or `.env.local` (or a parent's,
/// up to the home folder) holds `pistachio://` references sets those variables to their values, asked for once as
/// `pst run` would ask; leaving it unsets them. The values live in that shell until then, unmasked.
enum ShellHook {
    /// Env files read, in order; a later file's variable replaces an earlier one's, as frameworks load them.
    static let files = [".env", ".env.local"]
    /// The shell's record of what the hook set: the folder and the variable names.
    static let folderVariable = "PISTACHIO_SHELL_DIR"
    static let namesVariable = "PISTACHIO_SHELL_VARS"

    enum Shell: String { case zsh, bash }

    static func hook(_ shell: Shell, tool: String) -> String {
        let command = Broker.shellWord(tool) + " shell-env"
        switch shell {
        case .zsh:
            return """
            _pistachio_hook() { eval "$(\(command))"; }
            autoload -Uz add-zsh-hook
            add-zsh-hook chpwd _pistachio_hook
            _pistachio_hook
            """
        case .bash:
            return """
            _pistachio_hook() {
              [[ "$PWD" == "${_PISTACHIO_PWD-}" ]] && return
              _PISTACHIO_PWD="$PWD"
              eval "$(\(command))"
            }
            PROMPT_COMMAND="_pistachio_hook${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
            """
        }
    }

    /// The nearest folder from `start` up to `home` (or the root, outside it) with an env file holding a reference.
    static func projectFolder(from start: String, home: String = NSHomeDirectory(),
                              read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }) -> String? {
        var folder = URL(fileURLWithPath: start).standardizedFileURL
        let stop = URL(fileURLWithPath: home).standardizedFileURL.path
        while true {
            if files.contains(where: { read(folder.appendingPathComponent($0).path).map(References.containsReference) ?? false }) {
                return folder.path
            }
            if folder.path == stop || folder.path == "/" { return nil }
            folder.deleteLastPathComponent()
        }
    }

    /// The variables in `folder`'s env files that hold a `pistachio://` reference, references still in place.
    static func referencedVariables(in folder: String, read: (String) throws -> [(key: String, value: String)] = EnvFile.load) throws -> [String: String] {
        var env: [String: String] = [:]
        for file in files {
            let path = URL(fileURLWithPath: folder).appendingPathComponent(file).path
            guard FileManager.default.fileExists(atPath: path) else { continue }
            for (key, value) in try read(path) { env[key] = value }
        }
        return env.filter { References.mentionsReference($0.value) }
    }

    /// Shell code that unsets what the hook set before (`previous`) and is no longer set, then exports `values`.
    static func script(previous: [String], values: [String: String], folder: String?) -> String {
        var lines = previous.filter { values[$0] == nil && isName($0) }.sorted().map { "unset \($0)" }
        for (name, value) in values.sorted(by: { $0.key < $1.key }) where isName(name) {
            lines.append("export \(name)=\(quote(value))")
        }
        if let folder {
            lines.append("export \(folderVariable)=\(quote(folder))")
            lines.append("export \(namesVariable)=\(quote(values.keys.filter(isName).sorted().joined(separator: " ")))")
        } else {
            lines.append("unset \(folderVariable) \(namesVariable)")
        }
        return lines.joined(separator: "\n")
    }

    /// Any text as one single-quoted shell word, taken literally.
    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A name the shell accepts as a variable, so nothing from a file runs as code.
    static func isName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || (first.isASCII && CharacterSet.letters.contains(first)) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }
}

func shellHookCommand(_ input: [String]) -> Never {
    guard input.count == 1, let shell = ShellHook.Shell(rawValue: input[0]) else {
        fail("usage: pst shell-hook zsh|bash", code: 64)
    }
    print(ShellHook.hook(shell, tool: Bundle.main.executablePath ?? CommandLine.arguments[0]))
    exit(0)
}

func shellEnvCommand(_ input: [String]) -> Never {
    guard input.isEmpty else { fail("usage: pst shell-env (run by the hook from pst shell-hook)", code: 64) }
    // The output holds values: it's for the hook's eval, never for a terminal.
    if isatty(STDOUT_FILENO) == 1 {
        fail("pst shell-env prints values for the shell hook to evaluate; add `eval \"$(pst shell-hook zsh)\"` to ~/.zshrc instead", code: 64)
    }
    let environment = ProcessInfo.processInfo.environment
    let previousFolder = environment[ShellHook.folderVariable]
    let previous = (environment[ShellHook.namesVariable] ?? "").split(separator: " ").map(String.init)
    let folder = ShellHook.projectFolder(from: currentDirectory())
    // Still inside the folder already loaded: nothing to do, and nothing asked again.
    if let folder, folder == previousFolder { exit(0) }
    guard let folder else {
        if previousFolder != nil { print(ShellHook.script(previous: previous, values: [:], folder: nil)) }
        exit(0)
    }
    do {
        let planned = try ShellHook.referencedVariables(in: folder)
        let files = References.fileReferences(in: planned)
        if !files.isEmpty {
            FileHandle.standardError.write(Data("pistachio: not loaded in the shell, use pst run for key files: \(files.keys.sorted().joined(separator: ", "))\n".utf8))
        }
        let prepared = try prepareRun(RunSpec(cwd: folder), env: planned.filter { files[$0.key] == nil }, masking: false, call: call)
        print(ShellHook.script(previous: previous, values: prepared.environment, folder: folder))
    } catch {
        // Leave the shell as it was outside any project: what was set before is unset, and the reason goes to the
        // terminal. The hook runs again on the next change of folder, not before.
        print(ShellHook.script(previous: previous, values: [:], folder: nil))
        let message: String
        switch error as? RunError {
        case .missing(let ids): message = "no item named: " + ids.joined(separator: ", ")
        case .refused(let ids): message = "not allowed: " + ids.joined(separator: ", ")
        case .usage(let m), .unreadable(let m), .unreachable(let m), .failed(let m): message = m
        case nil: message = "\(error)"
        }
        FileHandle.standardError.write(Data("pistachio: \(Broker.tilde(folder)) not loaded: \(message)\n".utf8))
    }
    exit(0)
}
