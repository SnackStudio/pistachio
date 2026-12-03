import Foundation
import Security
import XCTest
@testable import PistachioCore

/// #181, level two: the same questions as TwoBrokerTests, against the real login keychain. Each test uses its own
/// fixture service (`latchkey.test-…`), never Pistachio's items or grants, and deletes what it wrote.
/// Writes to the login keychain, so it runs only when asked: LATCHKEY_KEYCHAIN_TESTS=1 swift test --filter KeychainConcurrencyTests
final class KeychainConcurrencyTests: XCTestCase {
    var service = ""

    override func setUpWithError() throws {
        try XCTSkipUnless(Setting.value("KEYCHAIN_TESTS") == "1", "writes to the login keychain; set LATCHKEY_KEYCHAIN_TESTS=1")
        service = "latchkey.test-" + UUID().uuidString.prefix(8)
    }

    override func tearDown() {
        guard !service.isEmpty else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        while SecItemDelete(q as CFDictionary) == errSecSuccess {}
    }

    /// What #184's reload-per-check costs: one keychain read and a decode for every grant check.
    func testReloadCostPerGrantCheck() {
        let keychain = GrantStore(backing: KeychainGrantBacking(mode: .thisMac, service: service))
        let memory = GrantStore()
        for i in 0..<10 {
            for store in [keychain, memory] {
                store.add(names: ["shop/dev/K\(i)"], folder: "/tmp/shop", duration: 3600, createdBy: "test")
            }
        }
        func perCheck(_ store: GrantStore, _ n: Int) -> Double {
            _ = store.covering("shop/dev/K9", cwd: "/tmp/shop")
            let start = Date()
            for _ in 0..<n { _ = store.covering("shop/dev/K9", cwd: "/tmp/shop") }
            return Date().timeIntervalSince(start) / Double(n) * 1_000_000
        }
        let k = perCheck(keychain, 500), m = perCheck(memory, 500)
        print("LEVEL2 reload-cost: keychain \(Int(k)) µs per grant check, memory backing \(Int(m)) µs, 10 grants")
        XCTAssertNotNil(keychain.covering("shop/dev/K9", cwd: "/tmp/shop"))
    }

    /// Two copies adding grants at the same instant: how many of the adds survive with reload-then-write.
    func testSameInstantGrantWrites() {
        let a = GrantStore(backing: KeychainGrantBacking(mode: .thisMac, service: service))
        let b = GrantStore(backing: KeychainGrantBacking(mode: .thisMac, service: service))
        let each = 25
        DispatchQueue.concurrentPerform(iterations: 2) { side in
            let store = side == 0 ? a : b
            for i in 0..<each { store.add(names: ["shop/dev/\(side)-\(i)"], folder: "/tmp/shop", duration: 3600, createdBy: "t") }
        }
        let stored = GrantStore(backing: KeychainGrantBacking(mode: .thisMac, service: service)).all().count
        print("LEVEL2 same-instant grants: \(stored) of \(2 * each) adds survived, \(2 * each - stored) lost")
        XCTAssertLessThanOrEqual(stored, 2 * each)
    }

    /// The building block for #185: does an update whose query matches the revision in kSecAttrGeneric act as an
    /// atomic compare-and-swap? It doesn't: concurrent updates matching the same revision can all succeed.
    func testConditionalUpdateOnGenericIsAtomic() throws {
        func base() -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "rev"]
        }
        func rev(_ n: Int) -> Data { Data(String(n).utf8) }
        var add = base()
        add[kSecAttrGeneric as String] = rev(0)
        add[kSecValueData as String] = Data("list".utf8)
        XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess)

        // A stale revision matches nothing.
        var stale = base()
        stale[kSecAttrGeneric as String] = rev(7)
        XCTAssertEqual(SecItemUpdate(stale as CFDictionary, [kSecAttrGeneric as String: rev(8)] as CFDictionary), errSecItemNotFound)

        func current() -> Int {
            var q = base()
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
                  let data = (out as? [String: Any])?[kSecAttrGeneric as String] as? Data else { return -1 }
            return Int(String(decoding: data, as: UTF8.self)) ?? -1
        }

        let threads = 4, attempts = 50
        let lock = NSLock()
        var won = 0, missed = 0
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            for _ in 0..<attempts {
                let r = current()
                var q = base()
                q[kSecAttrGeneric as String] = rev(r)
                let status = SecItemUpdate(q as CFDictionary, [kSecAttrGeneric as String: rev(r + 1)] as CFDictionary)
                lock.withLock { if status == errSecSuccess { won += 1 } else { missed += 1 } }
            }
        }
        let final = current()
        print("LEVEL2 compare-and-swap: \(won) updates won, \(missed) missed, final revision \(final) (atomic if equal to won)")
        // Measured, not asserted: on macOS 27 the keychain doesn't serialize two updates that match the same revision
        // (#185), and how many collide varies from run to run.
        XCTAssertGreaterThan(won, 0)
    }

    /// The item side of #181: two stores changing different settings of one item at the same instant.
    func testSameInstantItemSettings() throws {
        let a = KeychainStore(mode: .thisMac, service: service, synchronizable: false)
        let b = KeychainStore(mode: .thisMac, service: service, synchronizable: false)
        let name = "shop/dev/API"
        try a.save(name: name, value: "fixture-value", kind: .token, agentSafe: false, note: "")
        let rounds = 40
        var lost = 0
        for i in 0..<rounds {
            DispatchQueue.concurrentPerform(iterations: 2) { side in
                if side == 0 { try? a.save(name: name, value: nil, kind: nil, agentSafe: nil, note: "note-\(i)") }
                else { try? b.save(name: name, value: nil, kind: nil, agentSafe: nil, note: nil, usedIn: nil, service: "svc-\(i)") }
            }
            let info = try XCTUnwrap(try a.info(name))
            if info.note != "note-\(i)" || info.service != "svc-\(i)" { lost += 1 }
        }
        print("LEVEL2 same-instant item settings: \(lost) of \(rounds) rounds lost one of the two changes")
        XCTAssertLessThanOrEqual(lost, rounds)
    }
}
