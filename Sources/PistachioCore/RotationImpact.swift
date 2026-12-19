import Foundation

/// What replacing one item's value reaches, from what Pistachio has recorded: the environments that use it, the linked
/// services they're pushed to, the files that reference it, the plain-text files it was exported to, and the grants that
/// release it. Names and places only, never a value. Copies made outside Pistachio aren't in any of these records.
public struct RotationImpact: Equatable, Sendable {
    /// A variable that gets this item's value.
    public struct Use: Equatable, Sendable {
        public var scope: String
        public var variable: String
        /// `env migrate` found it and nobody has confirmed it, so it isn't pushed.
        public var unconfirmed: Bool
    }

    /// A link whose service has this item's value, or gets it on the next push.
    public struct Remote: Equatable, Sendable {
        public var link: RemoteLink
        /// The last time it was pushed there; nil if it never was.
        public var pushed: Date?
        /// Whether pushing the environment sends it. False for a copy pushed earlier that the environment no longer uses.
        public var sends: Bool
    }

    public var item: String
    public var uses: [Use]
    public var remotes: [Remote]
    /// Files holding a reference to the item, which need no change.
    public var references: [String]
    public var exports: [ExportedFile]
    public var grants: [Grant]

    public init(of item: SecretInfo, records: [EnvironmentRecord], links: [RemoteLink], grants: [Grant] = [],
                log: [Broker.LogEntry] = []) {
        self.item = item.name
        let uses = Self.uses(of: item, records: records)
        self.uses = uses
        let sending = Set(uses.filter { !$0.unconfirmed }.map(\.scope))
        remotes = links.compactMap { link in
            let sends = sending.contains(link.scope), pushed = link.pushed[item.name]
            return sends || pushed != nil ? Remote(link: link, pushed: pushed, sends: sends) : nil
        }
        .sorted { ($0.link.scope, $0.link.target.label, $0.link.id) < ($1.link.scope, $1.link.target.label, $1.link.id) }
        references = item.usedIn ?? []
        exports = ExportedFile.holding([item.name], in: log)
        self.grants = grants.filter { $0.names.contains { Grant.entry($0, matches: item.name) } }
    }

    /// The variables set from `item`, as `Broker.pushEntries` sends them: each one a record names, and the item's own
    /// environment when that has no record, or one `env migrate` hasn't checked that doesn't name the variable yet.
    static func uses(of item: SecretInfo, records: [EnvironmentRecord]) -> [Use] {
        var out = records.flatMap { record in
            record.variables.filter { $0.value == .credential(item.name) }
                .map { Use(scope: record.scope, variable: $0.key, unconfirmed: record.inferred.contains($0.key)) }
        }
        if !item.ref.isShared {
            let own = "\(item.ref.project)/\(item.ref.environment)"
            let record = records.first { $0.scope == own }
            if record == nil || (!record!.legacyChecked && record!.variables[item.ref.name] == nil) {
                out.append(Use(scope: own, variable: item.ref.name, unconfirmed: false))
            }
        }
        return out.sorted { ($0.scope, $0.variable) < ($1.scope, $1.variable) }
    }

    /// The items to push for each linked environment once those have new values.
    public static func pushes(_ impacts: [RotationImpact]) -> [(scope: String, items: [String])] {
        var byScope: [String: Set<String>] = [:]
        for impact in impacts {
            for remote in impact.remotes where remote.sends { byScope[remote.link.scope, default: []].insert(impact.item) }
        }
        return byScope.sorted { $0.key < $1.key }.map { ($0.key, $0.value.sorted()) }
    }
}
