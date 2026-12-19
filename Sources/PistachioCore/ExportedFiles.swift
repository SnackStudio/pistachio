import Foundation

/// Files that were given items' values in plain text (`pst export --values`, or the app's Export), from the access
/// log. Changing an item doesn't change them, so they hold the old value until they're replaced or deleted.
public struct ExportedFile: Equatable, Sendable {
    public var path: String
    public var items: [String]
    /// When it was last written with one of the items.
    public var last: Date

    static let decision = "approved (plain text to "

    /// The files `ids` were exported to, by path. Copies to the clipboard and refused exports aren't files.
    public static func holding(_ ids: Set<String>, in entries: [Broker.LogEntry]) -> [ExportedFile] {
        var out: [String: ExportedFile] = [:]
        for e in entries where e.op == "export" && e.decision.hasPrefix(decision) && e.decision.hasSuffix(")") {
            let items = ids.intersection(e.names)
            guard !items.isEmpty else { continue }
            let path = String(e.decision.dropFirst(decision.count).dropLast())
            let before = out[path]
            out[path] = ExportedFile(path: path, items: items.union(before?.items ?? []).sorted(), last: max(e.time, before?.last ?? e.time))
        }
        return out.values.sorted { $0.path < $1.path }
    }
}
