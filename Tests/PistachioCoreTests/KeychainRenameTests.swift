import Security
import XCTest
@testable import PistachioCore

/// StoreMigration.rename against the real login keychain, with fixture services (`pistachio.test-…`) standing in for
/// Latchkey's and Pistachio's names. Never touches real items; deletes what it wrote.
/// Writes to the login keychain, so it runs only when asked: PISTACHIO_KEYCHAIN_TESTS=1 swift test --filter KeychainRenameTests
final class KeychainRenameTests: XCTestCase {
    var old = "", new = ""

    override func setUpWithError() throws {
        try XCTSkipUnless(Setting.value("KEYCHAIN_TESTS") == "1", "writes to the login keychain; set PISTACHIO_KEYCHAIN_TESTS=1")
        let id = UUID().uuidString.prefix(8)
        old = "pistachio.test-\(id)-old"
        new = "pistachio.test-\(id)-new"
    }

    override func tearDown() {
        for service in [old, new] where !service.isEmpty {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            while SecItemDelete(q as CFDictionary) == errSecSuccess {}
        }
    }

    /// An item the way Latchkey wrote it: its label and description say Latchkey.
    func addOld(_ name: String, _ value: String) throws {
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: old,
                                  kSecAttrAccount as String: name, kSecValueData as String: Data(value.utf8),
                                  kSecAttrLabel as String: "Latchkey: \(name)", kSecAttrDescription as String: "Latchkey token"]
        XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess)
    }

    func attributes(_ service: String, _ name: String) -> [String: Any]? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: name, kSecReturnAttributes as String: true]
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? [String: Any] : nil
    }

    var store: KeychainStore { KeychainStore(mode: .thisMac, service: new) }
    func rename() -> StoreMigration.Result { StoreMigration.rename(in: store, services: [(old, new)]) }

    func testMovesInPlaceAndRelabels() throws {
        try addOld("shop/development/API_KEY", "fixture-one")
        try addOld("shop/development/DB", "fixture-two")
        let r = rename()
        XCTAssertEqual(r.moved.count, 2)
        XCTAssertTrue(r.failed.isEmpty)
        XCTAssertNil(attributes(old, "shop/development/API_KEY"))
        let moved = try XCTUnwrap(attributes(new, "shop/development/API_KEY"))
        XCTAssertEqual(moved[kSecAttrLabel as String] as? String, "Pistachio: shop/development/API_KEY")
        XCTAssertEqual(moved[kSecAttrDescription as String] as? String, "Pistachio token")
        XCTAssertEqual(try store.values(["shop/development/API_KEY", "shop/development/DB"]),
                       ["shop/development/API_KEY": "fixture-one", "shop/development/DB": "fixture-two"])
        XCTAssertEqual(rename(), StoreMigration.Result(), "a second run finds nothing to move")
    }

    func testAnOlderCopyUnderTheOldNameIsDropped() throws {
        try addOld("K", "stale")
        Thread.sleep(forTimeInterval: 1.1)   // the keychain keeps modification dates to the second
        try store.save(name: "K", value: "current", kind: .token, agentSafe: false, note: nil, usedIn: nil, service: nil)
        let r = rename()
        XCTAssertEqual(r.merged, ["\(new) K"])
        XCTAssertNil(attributes(old, "K"))
        XCTAssertEqual(try store.values(["K"]), ["K": "current"])
    }

    func testANewerCopyUnderTheOldNameWins() throws {
        try store.save(name: "K", value: "earlier", kind: .token, agentSafe: false, note: nil, usedIn: nil, service: nil)
        Thread.sleep(forTimeInterval: 1.1)
        try addOld("K", "written-later-by-an-older-version")
        let r = rename()
        XCTAssertEqual(r.merged, ["\(new) K"])
        XCTAssertNil(attributes(old, "K"))
        XCTAssertEqual(try store.values(["K"]), ["K": "written-later-by-an-older-version"])
        XCTAssertEqual(attributes(new, "K")?[kSecAttrLabel as String] as? String, "Pistachio: K")
    }
}
