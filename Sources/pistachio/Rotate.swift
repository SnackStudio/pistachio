import AppKit
import Foundation
import PistachioCore

// `pst touched` and `pst rotate`: find the keys a session was given, and replace them.

/// Items released by Pistachio (to commands, agents, grants) in a window, from the access log.
struct Touched {
    var id: String
    var times: Int
    var last: Date
    var by: Set<String>
}

/// What the access log says was released since `since`, optionally only to callers whose chain includes `by`, or
/// only under grant `grant`.
func touchedItems(since: Date, by: String?, grant: String?) -> [Touched] {
    var out: [String: Touched] = [:]
    for e in Broker.readLog(limit: .max) where e.op == "get" && e.time >= since {
        guard e.decision.hasPrefix("allowed") || e.decision.hasPrefix("approved") else { continue }
        if let by, !e.chain.contains(where: { $0.lowercased() == by.lowercased() }) { continue }
        if let grant, !e.decision.contains("grant \(grant)") { continue }
        for id in e.names {
            var t = out[id] ?? Touched(id: id, times: 0, last: e.time, by: [])
            t.times += 1
            t.last = max(t.last, e.time)
            t.by.insert(e.chain.prefix(3).joined(separator: " › "))
            out[id] = t
        }
    }
    return out.values.sorted { $0.id < $1.id }
}

/// Options shared by `touched` and `rotate --touched`.
func touchedFilter(_ rest: inout [String]) -> (since: Date, by: String?, grant: String?) {
    var since = Date().addingTimeInterval(-86400), by: String?, grant: String?
    var kept: [String] = []
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--since":
            guard !rest.isEmpty, let d = GrantStore.parseDuration(rest.removeFirst()) else { fail("--since takes a time such as 4h or 2d", code: 64) }
            since = Date().addingTimeInterval(-d)
        case "--by":
            guard !rest.isEmpty else { fail("--by takes a program name, such as claude", code: 64) }
            by = rest.removeFirst()
        case "--grant":
            guard !rest.isEmpty else { fail("--grant takes a grant id", code: 64) }
            grant = rest.removeFirst()
        default: kept.append(a)
        }
    }
    rest = kept
    return (since, by, grant)
}

func touchedCommand(_ input: [String]) -> Never {
    var rest = input
    let f = touchedFilter(&rest)
    let json = rest.contains("--json")
    if let other = rest.first(where: { $0 != "--json" }) { fail("unknown option \(other)", code: 64) }
    let items = touchedItems(since: f.since, by: f.by, grant: f.grant)
    if json {
        let rows = items.map { ["id": $0.id, "times": String($0.times), "last": ISO8601DateFormatter().string(from: $0.last),
                                "by": $0.by.sorted().joined(separator: "; ")] }
        let data = try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    }
    guard !items.isEmpty else { print("Nothing was released in that time."); exit(0) }
    for t in items {
        print("\(t.id)  \(t.times)×, last \(t.last.formatted(date: .abbreviated, time: .shortened))  (\(t.by.sorted().joined(separator: "; ")))")
    }
    print("\nReplace them with: pst rotate --touched\(f.by.map { " --by \($0)" } ?? "")\(f.grant.map { " --grant \($0)" } ?? "")")
    exit(0)
}

/// What replacing these items reaches. Asks for nothing but names: none of these requests needs approval.
func impacts(_ items: [SecretInfo], grants: [Grant] = [], log: [Broker.LogEntry]) -> [RotationImpact] {
    let records = send(Request(op: "environments")).environments ?? [], links = send(Request(op: "links")).links ?? []
    return items.map { RotationImpact(of: $0, records: records, links: links, grants: grants, log: log) }
}

/// `pst rotate --dry-run`: the report, and nothing changed.
func showImpact(_ items: [SecretInfo]) -> Never {
    func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
    for impact in impacts(items, grants: send(Request(op: "grants")).grants ?? [], log: Broker.readLog(limit: .max)) {
        var rows: [(String, String)] = impact.uses.map { ("used by", "\($0.scope) as \($0.variable)\($0.unconfirmed ? "  (unconfirmed, not pushed)" : "")") }
        rows += impact.remotes.map { r in
            let state = !r.sends ? "pushed \(day(r.pushed!)); no longer sent, so it keeps the old value"
                : r.pushed.map { "pushed \(day($0)); needs a push" } ?? "not pushed yet"
            return ("linked to", "\(r.link.target.label), from \(r.link.scope)  (\(state))")
        }
        rows += impact.exports.map { f in
            ("plain text in", "\(Broker.tilde(f.path))  (\(day(f.last)); keeps the old value\(FileManager.default.fileExists(atPath: f.path) ? "" : "; not on this Mac now"))")
        }
        rows += impact.references.map { ("reference in", "\(Broker.tilde($0))  (no change needed)") }
        rows += impact.grants.map { ("grant", "\($0.id) in \($0.place)  (\($0.whenItEnds()); rotating ends it)") }
        print(impact.item)
        if rows.isEmpty { print("  nothing recorded uses it") }
        for (label, text) in rows { print("  \(label.padding(toLength: 13, withPad: " ", startingAt: 0))  \(text)") }
        print("")
    }
    print("Nothing was changed. This is what Pistachio has recorded: it can't see copies made elsewhere, and other items with the same value are in pst duplicates.")
    exit(0)
}

/// Guided rotation: for each item, where to make a new key, then the new value saved (the old one stays in history),
/// then the environments it's linked to pushed if asked. Grants that cover the items are ended first, so nothing
/// keeps reading the old value without asking.
/// A date given with --expires, checked here so a bad one fails before a value is asked for.
func expiryArgument(_ text: String?) -> String {
    guard let text, let day = ItemExpiry.normalize(text) else {
        fail("--expires takes a day, such as 2027-01-31 (\"\" clears it)", code: 64)
    }
    return day
}

func expiryDate(of id: String) -> String? {
    (send(Request(op: "list")).secrets ?? []).first { $0.name == id }?.expires
}

func expiryCleared(_ id: String) -> String {
    "its expiry date was the old value's and was cleared; if the new one expires: pst update \(id) --expires YYYY-MM-DD"
}

func rotateCommand(_ input: [String]) -> Never {
    var rest = input
    var open = false, push = false, fromTouched = false, generate = false, dryRun = false
    let f = touchedFilter(&rest)
    var words: [String] = []
    for a in rest {
        switch a {
        case "--open": open = true
        case "--push": push = true
        case "--touched": fromTouched = true
        case "--generate": generate = true
        case "--dry-run": dryRun = true
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            words.append(a)
        }
    }
    var ids = words.isEmpty ? [] : expandIDs(words)
    if fromTouched { ids += touchedItems(since: f.since, by: f.by, grant: f.grant).map(\.id) }
    let all = Dictionary(uniqueKeysWithValues: (send(Request(op: "list")).secrets ?? []).map { ($0.name, $0) })
    ids = Array(Set(ids)).filter { all[$0] != nil }.sorted()
    guard !ids.isEmpty else { fail(fromTouched ? "nothing was released in that time" : "usage: pst rotate IDS|PATTERN... | --touched [--since 24h] [--by NAME] [--grant ID] [--generate] [--open] [--push] [--dry-run]", code: fromTouched ? 0 : 64) }
    if dryRun { showImpact(ids.map { all[$0]! }) }
    if !generate && isatty(STDIN_FILENO) != 1 && ids.count > 1 { fail("rotating several items needs a terminal, to ask for each new value", code: 64) }

    // End grants that would keep handing out these items.
    let covering = (send(Request(op: "grants")).grants ?? []).filter { g in ids.contains { id in g.names.contains { Grant.entry($0, matches: id) } } }
    for g in covering { _ = send(Request(op: "revoke", names: [g.id])); print("ended grant \(g.id) (\(g.names.joined(separator: ", ")))") }

    var rotated: [String] = []
    for (n, id) in ids.enumerated() {
        let info = all[id]!
        let service = info.service ?? "its service"
        print("\n[\(n + 1)/\(ids.count)] \(id)  (\(service))")
        if generate {
            guard let value = try? Generate.value(info.kind) else { print("  skipped: \(info.kind.label.lowercased()) items can't be generated"); continue }
            _ = send(Request(op: "set", names: [id], value: value))
            rotated.append(id)
            print("  saved a generated value; the old value is in its history. Give the new one to whatever checks it.")
            if info.expires != nil { print("  \(expiryCleared(id))") }
            continue
        }
        if let page = info.service.flatMap({ Services.keyPages[$0] }) {
            print("  Make a new key at \(page), then revoke the old one there.")
            if open, let url = URL(string: page) { NSWorkspace.shared.open(url) }
        } else {
            print("  Make a new value at \(service), then revoke the old one there.")
        }
        let value = readValue(prompt: "  New value (leave empty to skip): ")
        if value.isEmpty { print("  skipped"); continue }
        _ = send(Request(op: "set", names: [id], value: value))
        rotated.append(id)
        print("  saved; the old value is in its history")
        if info.expires != nil, expiryDate(of: id) == nil { print("  \(expiryCleared(id))") }
    }
    guard !rotated.isEmpty else { exit(0) }

    // Plain-text exports still hold the old values. One that isn't here was deleted, or written on another computer.
    let exported = ExportedFile.holding(Set(rotated), in: Broker.readLog(limit: .max))
    if !exported.isEmpty {
        print("\nExported in plain text before this change; replace or delete any that still hold the old value:")
        for f in exported {
            let here = FileManager.default.fileExists(atPath: f.path)
            print("  \(Broker.tilde(f.path))  \(f.last.formatted(date: .abbreviated, time: .omitted))  (\(f.items.joined(separator: ", ")))\(here ? "" : "  not on this Mac now")")
        }
    }

    // Linked environments that use the rotated items, shared items included.
    for (scope, items) in RotationImpact.pushes(impacts(rotated.map { all[$0]! }, log: [])) {
        if push {
            let r: Response
            do { r = try call(Request(op: "push", names: [scope], only: items)) } catch { failRun(error) }
            for p in r.pushResults ?? [] { print("\(p.ok ? "pushed" : "FAILED") \(ItemID(p.item)?.name ?? p.item) → \(p.link)\(p.error.map { "  \($0)" } ?? "")") }
            if !r.ok { print("push to \(scope) didn't finish: \(r.error ?? "not approved")") }
        } else {
            print("\(scope) is linked elsewhere; push the new values: pst push \(scope) --only \(items.joined(separator: ","))")
        }
    }
    exit(0)
}
