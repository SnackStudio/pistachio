import Foundation

/// Edits to one environment's record, kept apart until they're saved together with one approval. Saving sends only what
/// changed, so a variable another Mac or `pst env` changed meanwhile keeps that change unless it was edited here too.
public struct EnvironmentDraft: Equatable, Sendable {
    public let original: EnvironmentRecord
    /// False when the environment has no record yet: it starts from the environment's items, as the first `pst env set` does.
    public let hasRecord: Bool
    public private(set) var variables: [String: EnvironmentEntry]
    public private(set) var unconfirmed: Set<String>

    public init(scope: String, record: EnvironmentRecord?, items: [SecretInfo]) {
        original = record ?? EnvironmentRecords.seeded(scope: scope, items: items, now: Date(timeIntervalSince1970: 0))
        hasRecord = record != nil
        variables = original.variables
        unconfirmed = Set(original.inferred)
    }

    /// Why a variable can't be set to this, or nil. The broker checks again; this says so before asking.
    public static func problem(name: String, entry: EnvironmentEntry, items: Set<String>) -> String? {
        guard EnvironmentRecord.isValidVariable(name) else { return "A variable's name is letters, digits and _, and doesn't start with a digit." }
        switch entry {
        case .credential(let id):
            guard Wire.isValidName(id), items.contains(id) else { return id.isEmpty ? "Choose an item." : "There's no item \(id)." }
        case .literal:
            return Broker.invalid([EnvironmentRecord(scope: "project/environment", variables: [name: entry])])
        }
        return nil
    }

    public mutating func set(_ name: String, _ entry: EnvironmentEntry) {
        variables[name] = entry
        unconfirmed.remove(name)
    }

    public mutating func remove(_ name: String) {
        variables[name] = nil
        unconfirmed.remove(name)
    }

    public mutating func confirm(_ names: Set<String>) { unconfirmed.subtract(names) }

    /// The variables to set: new ones and ones whose item or value changed.
    public var set: [String: EnvironmentEntry] { variables.filter { original.variables[$0.key] != $0.value } }
    public var unset: [String] { original.variables.keys.filter { variables[$0] == nil }.sorted() }
    /// Variables confirmed as they are. Setting or removing one settles it already.
    public var confirmed: [String] {
        original.inferred.filter { !unconfirmed.contains($0) && variables[$0] != nil && variables[$0] == original.variables[$0] }.sorted()
    }
    public var hasChanges: Bool { !set.isEmpty || !unset.isEmpty || !confirmed.isEmpty }

    /// The one request that saves the edits, as `pst env set`, `unset` and `confirm` would.
    public var request: Request {
        let set = set, unset = unset, confirmed = confirmed
        return Request(op: "environment-set", names: [original.scope],
                       environments: set.isEmpty ? nil : [EnvironmentRecord(scope: original.scope, variables: set)],
                       unset: unset.isEmpty ? nil : unset, confirm: confirmed.isEmpty ? nil : confirmed)
    }
}
