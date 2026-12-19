import Foundation
import Security

/// Moves items from one store to another: the login keychain an unsigned build used, into iCloud Keychain once
/// the app is signed. An item is removed from the old store only after the new store has it. Items whose names
/// already exist in the new store are left where they are, so nothing is overwritten.
public enum StoreMigration {
    public struct Result: Sendable, Equatable {
        public var moved: [String] = []
        public var skipped: [String] = []
        public var failed: [String: String] = [:]
        /// Items found under both an old and a new name, resolved to one (see `rename`).
        public var merged: [String] = []
    }

    public static func move(from old: SecretStore, to new: SecretStore) throws -> Result {
        var result = Result()
        let existing = Set(try new.list().map(\.name))
        for info in try old.list() {
            if existing.contains(info.name) { result.skipped.append(info.name); continue }
            do {
                guard let value = try old.values([info.name])[info.name] else {
                    result.failed[info.name] = "no value"
                    continue
                }
                try new.save(name: info.name, value: value, kind: info.kind, agentSafe: info.agentSafe, note: info.note,
                             usedIn: info.usedIn, service: info.service, fillSites: info.fillSites, username: info.username, url: info.url,
                             expires: info.expires)
                guard try new.values([info.name])[info.name] == value else {
                    result.failed[info.name] = "the copy didn't read back"
                    continue
                }
                _ = try old.remove(info.name)
                result.moved.append(info.name)
            } catch {
                result.failed[info.name] = "\(error)"
            }
        }
        return result
    }
}

extension StoreMigration {
    /// Moves every Latchkey keychain item (items, versions and remote links) from an earlier access group into
    /// `store`'s group. Each item is moved in place by changing only its group, so values, dates and sync stay as
    /// they were and no value is read. An item whose ID already exists in the new group stays in the old one and is
    /// listed as skipped. Does nothing outside iCloud Keychain or when the groups are the same.
    public static func adopt(from oldGroup: String, into store: KeychainStore) -> Result {
        guard case .iCloud(let group?) = store.mode, group != oldGroup else { return Result() }
        let old = KeychainStore(mode: .iCloud(accessGroup: oldGroup))
        var result = Result()
        for service in [KeychainStore.service, KeychainVersionStore.service, KeychainRemoteStore.service] {
            var q = old.query(service: service)
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            q[kSecReturnAttributes as String] = true
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess else {
                result.failed[service] = StoreError.keychain("list", status).description
                continue
            }
            for row in out as? [[String: Any]] ?? [] {
                guard let account = row[kSecAttrAccount as String] as? String else { continue }
                let label = service == KeychainStore.service ? account : "\(service) \(account)"
                var one = old.query(account, service: service)
                if let sync = row[kSecAttrSynchronizable as String] { one[kSecAttrSynchronizable as String] = sync }
                let moved = SecItemUpdate(one as CFDictionary, [kSecAttrAccessGroup as String: group] as CFDictionary)
                switch moved {
                case errSecSuccess: result.moved.append(label)
                case errSecDuplicateItem: result.skipped.append(label)
                default: result.failed[label] = StoreError.keychain("move", moved).description
                }
            }
        }
        return result
    }
}

extension StoreMigration {
    /// The keychain service names Latchkey stored under, each with the Pistachio name that replaces it. Earlier builds
    /// wrote these; `rename` moves what they wrote, so this list is pinned by StoredIdentifierTests.
    public static let renamedServices: [(old: String, new: String)] = [
        ("latchkey", KeychainStore.service),
        ("latchkey.history", KeychainVersionStore.service),
        ("latchkey.remote", KeychainRemoteStore.service),
        ("latchkey.grants", KeychainGrantBacking.service),
        ("latchkey.logkey", KeychainLogKeyStore.keyService),
        ("latchkey.loghead", KeychainLogKeyStore.headService),
        ("latchkey.environment", KeychainEnvironmentStore.environmentService),
        ("latchkey.project", KeychainEnvironmentStore.projectService),
    ]

    /// Moves every item stored under a service name from before the rename to its Pistachio name, in place: one update
    /// of the service, and of a label or description that still says Latchkey. Values, dates, sync and access stay as
    /// they were. Safe to run again: it runs at every launch and whenever the app looks again, so an item a Mac on an
    /// older version writes under the old name moves too.
    ///
    /// When the new name already holds the item (two Macs both moved it, or an older version wrote it again), the newer
    /// copy wins: an old copy that isn't newer is deleted, and one that is newer replaces the item before it's deleted.
    /// Nothing is deleted unless the item under the new name exists or was just written.
    public static func rename(in store: KeychainStore, services: [(old: String, new: String)] = renamedServices) -> Result {
        var result = Result()
        for (old, new) in services {
            var q = store.query(service: old)
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            q[kSecReturnAttributes as String] = true
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess else {
                result.failed[old] = StoreError.keychain("list", status).description
                continue
            }
            for row in out as? [[String: Any]] ?? [] {
                guard let account = row[kSecAttrAccount as String] as? String else { continue }
                let label = new == KeychainStore.service ? account : "\(new) \(account)"
                var from = store.query(account, service: old)
                var to = store.query(account, service: new)
                if let sync = row[kSecAttrSynchronizable as String] {
                    from[kSecAttrSynchronizable as String] = sync
                    to[kSecAttrSynchronizable as String] = sync
                }
                var change: [String: Any] = [kSecAttrService as String: new]
                for key in [kSecAttrLabel as String, kSecAttrDescription as String] {
                    if let text = row[key] as? String, let renamed = renamedText(text) { change[key] = renamed }
                }
                let moved = SecItemUpdate(from as CFDictionary, change as CFDictionary)
                if moved == errSecSuccess { result.moved.append(label); continue }
                guard moved == errSecDuplicateItem else {
                    result.failed[label] = StoreError.keychain("rename", moved).description
                    continue
                }
                do {
                    try resolve(row: row, from: from, to: to, change: change)
                    result.merged.append(label)
                } catch {
                    result.failed[label] = "\(error)"
                }
            }
        }
        return result
    }

    /// "Latchkey: NAME" → "Pistachio: NAME", "Latchkey token" → "Pistachio token"; nil when there's nothing to change.
    static func renamedText(_ text: String) -> String? {
        text.hasPrefix("Latchkey") ? "Pistachio" + text.dropFirst("Latchkey".count) : nil
    }

    /// An item under both names: keep the newer and delete the old-name copy.
    private static func resolve(row: [String: Any], from: [String: Any], to: [String: Any], change: [String: Any]) throws {
        var current = to
        current[kSecMatchLimit as String] = kSecMatchLimitOne
        current[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        let found = SecItemCopyMatching(current as CFDictionary, &out)
        guard found == errSecSuccess, let existing = out as? [String: Any] else {
            throw StoreError.keychain("read the renamed copy", found)
        }
        let oldDate = row[kSecAttrModificationDate as String] as? Date ?? .distantPast
        let newDate = existing[kSecAttrModificationDate as String] as? Date ?? .distantPast
        if oldDate > newDate {
            var read = from
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            read[kSecReturnData as String] = true
            var data: CFTypeRef?
            let status = SecItemCopyMatching(read as CFDictionary, &data)
            guard status == errSecSuccess, let value = data as? Data else { throw StoreError.keychain("read", status) }
            var newer: [String: Any] = [kSecValueData as String: value]
            for key in [kSecAttrGeneric as String, kSecAttrComment as String, kSecAttrLabel as String, kSecAttrDescription as String] {
                if let v = change[key] ?? row[key] { newer[key] = v }
            }
            let updated = SecItemUpdate(to as CFDictionary, newer as CFDictionary)
            guard updated == errSecSuccess else { throw StoreError.keychain("update", updated) }
        }
        let deleted = SecItemDelete(from as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw StoreError.keychain("delete", deleted) }
    }
}
