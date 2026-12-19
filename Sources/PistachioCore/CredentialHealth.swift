import Foundation

/// Local checks for Review that use only what Pistachio already has: the items, the environment records and the
/// access log. Nothing here reads a value or leaves the Mac. Each check can be turned off in Settings (`AppPreferences`).
///
/// - **Unused:** not released (read, filled, exported or pushed) for `unusedDays`, so a candidate to revoke. Only when
///   the access log reaches back that far; otherwise the log can't tell.
/// - **Old:** not changed for `oldMonths`, so a candidate to rotate. "Changed" is the keychain's modification date, which
///   a settings change also moves.
/// - **Expiring:** past the expiry date entered for it, or within the chosen number of days of it.
/// - **Orphaned:** in no environment record, though its environment has one (or, for a shared item, records exist),
///   so nothing is set up to use it; and records that name an item that no longer exists.
///
/// Values a pushed copy is behind on are already in Review ("Changed since last push").
public enum CredentialHealth {
    /// Operations that hand a value out, and the decisions that mean it was handed out.
    static let releasingOps: Set<String> = ["get", "fill", "export", "push"]

    static func released(_ entry: Broker.LogEntry) -> Bool {
        releasingOps.contains(entry.op) && (entry.decision.hasPrefix("allowed") || entry.decision.hasPrefix("approved"))
    }

    /// The last time each item was released, from the whole access log.
    public static func lastReleases(_ entries: [Broker.LogEntry]) -> [String: Date] {
        var last: [String: Date] = [:]
        for entry in entries where released(entry) {
            for name in entry.names where last[name].map({ $0 < entry.time }) ?? true { last[name] = entry.time }
        }
        return last
    }

    /// Items not released for `days`. Nil when the log doesn't reach back `days` (it was started or cleared more
    /// recently), since then "not released" can't be told apart from "not recorded".
    public static func unused(_ items: [SecretInfo], lastReleases: [String: Date], logStart: Date?, days: Int,
                              now: Date = Date()) -> [SecretInfo]? {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        guard let logStart, logStart <= cutoff else { return nil }
        return items.filter { item in
            // Plain values aren't secrets; an item made or changed since the cutoff hasn't had the time.
            item.kind.isSecret && item.updatedAt < cutoff && (lastReleases[item.name].map { $0 < cutoff } ?? true)
        }
    }

    /// Secret items unchanged for `months` (of 30 days).
    public static func old(_ items: [SecretInfo], months: Int, now: Date = Date()) -> [SecretInfo] {
        guard months > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(months) * 30 * 86400)
        return items.filter { $0.kind.isSecret && $0.updatedAt < cutoff }
    }

    /// Items past their expiry date, and items within `days` of it (the day itself included), soonest first. Any kind
    /// counts: a date is only there because someone entered it.
    public static func expiring(_ items: [SecretInfo], days: Int, now: Date = Date(), in zone: TimeZone = .current)
        -> (expired: [SecretInfo], soon: [SecretInfo]) {
        guard days > 0 else { return ([], []) }
        let dated = items.compactMap { item in item.expires.flatMap { ItemExpiry.daysLeft($0, now: now, in: zone) }.map { (item, $0) } }
            .sorted { ($0.1, $0.0.name) < ($1.1, $1.0.name) }
        return (dated.filter { $0.1 < 0 }.map(\.0), dated.filter { (0...days).contains($0.1) }.map(\.0))
    }

    /// Agent-safe items that probably shouldn't be: secrets in a production environment, and passwords (which is how
    /// import saves a connection string with a password in it) and logins anywhere. What a value points at isn't
    /// checked, since nothing here reads values, so a development item holding a production URL isn't recognized as one.
    public static func riskyAgentSafe(_ items: [SecretInfo]) -> [SecretInfo] {
        items.filter { item in
            guard item.agentSafe, item.kind.isSecret else { return false }
            return item.kind == .password || item.kind == .login
                || (!item.ref.isShared && Environments.isProduction(item.ref.environment))
        }
    }

    /// Items no environment record uses, and record variables whose item no longer exists.
    public static func orphans(_ items: [SecretInfo], records: [EnvironmentRecord])
        -> (unreferenced: [SecretInfo], missing: [(scope: String, name: String, item: String)]) {
        var referenced = Set<String>()
        var missing: [(scope: String, name: String, item: String)] = []
        let names = Set(items.map(\.name))
        for record in records.sorted(by: { $0.scope < $1.scope }) {
            for (variable, entry) in record.variables.sorted(by: { $0.key < $1.key }) {
                guard case .credential(let item) = entry else { continue }
                referenced.insert(item)
                if !names.contains(item) { missing.append((record.scope, variable, item)) }
            }
        }
        // Only where records are in use: an item whose environment has a record, or a shared item once any record
        // exists. Before `pst env migrate` there are no records, and every item would look orphaned.
        let scopes = Set(records.map(\.scope))
        let unreferenced = items.filter { item in
            guard !referenced.contains(item.name) else { return false }
            return item.ref.isShared ? !records.isEmpty : scopes.contains("\(item.ref.project)/\(item.ref.environment)")
        }
        return (unreferenced, missing)
    }
}
