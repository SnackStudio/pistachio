import Foundation

/// The classes you chose for variables when importing, by project, so later imports of the project start from them.
/// Holds names and classes, never values. One file on this Mac, shared by the command-line tool and the app.
///
/// Anything running as you can write the file, so a choice only changes what a review starts from: the import still
/// asks, and `EnvImport.plan` ignores a choice that would unmask a value that is recognizably a credential.
public struct ImportChoices: Sendable {
    public typealias Classes = [String: ImportClass]

    struct Contents: Codable {
        var version = 1
        /// Project → variable → class.
        var projects: [String: [String: String]] = [:]
    }

    public struct Unreadable: LocalizedError {
        let path: String
        public var errorDescription: String? { "couldn't read the saved import choices in \(path)" }
    }

    let url: URL

    public init(url: URL = Paths.supportDir.appendingPathComponent("import-choices.json")) { self.url = url }

    /// The project's choices. Throws when the file isn't one this version can read.
    public func classes(project: String) throws -> Classes {
        guard !project.isEmpty else { return [:] }
        return try load().projects[project, default: [:]].mapValues { try parse($0) }
    }

    /// Saves choices for a project; nil forgets one. Shared items have no project, so nothing is saved for them.
    public func save(_ changes: [String: ImportClass?], project: String) throws {
        guard !project.isEmpty, !changes.isEmpty else { return }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The tool and the app may save at once: each reads, changes and writes while holding the folder's lock.
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0, flock(lock, LOCK_EX) == 0 else {
            let code = errno
            if lock >= 0 { close(lock) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { close(lock) }
        var contents = try load()
        let before = contents.projects[project] ?? [:]
        var classes = before
        for (name, choice) in changes { classes[name] = choice?.rawValue }
        guard classes != before else { return }
        contents.projects[project] = classes.isEmpty ? nil : classes
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(contents).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func load() throws -> Contents {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return Contents() }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.version == 1 else {
            throw Unreadable(path: Broker.tilde(url.path))
        }
        return contents
    }

    private func parse(_ raw: String) throws -> ImportClass {
        guard let c = ImportClass(rawValue: raw), ImportClass.choices.contains(c) else { throw Unreadable(path: Broker.tilde(url.path)) }
        return c
    }
}
