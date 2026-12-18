import XCTest
@testable import PistachioCore

/// The names that find what's already stored. Bundle IDs, access groups and code-signing identifiers never change. The
/// keychain services and the data folder changed name in 0.7.1; what earlier builds wrote under the Latchkey names is
/// moved in place (StoreMigration.rename, Paths.adoptLegacySupportDir), so both the new names and the exact old names
/// are pinned here. See "Stored identifiers" in docs/development.md.
final class StoredIdentifierTests: XCTestCase {
    func testKeychainServicesAndWhereTheyCameFrom() {
        let renamed = Dictionary(uniqueKeysWithValues: StoreMigration.renamedServices.map { ($0.new, $0.old) })
        XCTAssertEqual(renamed, [
            KeychainStore.service: "latchkey",
            KeychainVersionStore.service: "latchkey.history",
            KeychainGrantBacking.service: "latchkey.grants",
            KeychainRemoteStore.service: "latchkey.remote",
            KeychainEnvironmentStore.environmentService: "latchkey.environment",
            KeychainEnvironmentStore.projectService: "latchkey.project",
            KeychainLogKeyStore.keyService: "latchkey.logkey",
            KeychainLogKeyStore.headService: "latchkey.loghead",
        ])
        XCTAssertEqual(KeychainStore.service, "pistachio")
        XCTAssertEqual(KeychainVersionStore.service, "pistachio.history")
        XCTAssertEqual(KeychainGrantBacking.service, "pistachio.grants")
        XCTAssertEqual(KeychainRemoteStore.service, "pistachio.remote")
        XCTAssertEqual(KeychainEnvironmentStore.environmentService, "pistachio.environment")
        XCTAssertEqual(KeychainEnvironmentStore.projectService, "pistachio.project")
        XCTAssertEqual(KeychainLogKeyStore.keyService, "pistachio.logkey")
        XCTAssertEqual(KeychainLogKeyStore.headService, "pistachio.loghead")
    }

    func testCodeSigningIdentifiersKeepTheirNames() {
        XCTAssertEqual(CodeIdentity.appIdentifier, "io.snackstud.latchkey")
        XCTAssertEqual(CodeIdentity.toolIdentifier, "io.snackstud.latchkey.cli")
        XCTAssertEqual(CodeIdentity.safariExtensionIdentifier, "io.snackstud.latchkey.safari")
    }

    func testSupportFolderAndSockets() {
        XCTAssertEqual(Paths.supportDir.lastPathComponent, "Pistachio")
        XCTAssertEqual(Paths.legacySupportDir.lastPathComponent, "Latchkey")
        XCTAssertEqual(URL(fileURLWithPath: Paths.socket).lastPathComponent, "broker.sock")
        XCTAssertEqual(Paths.accessLog.lastPathComponent, "access.jsonl")
        XCTAssertEqual(BrokerEndpoint.appStorePath(container: URL(fileURLWithPath: "/c")), "/c/cli.sock")
    }

    func testLatchkeysFolderMovesAndLeavesALink() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("support-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let old = base.appendingPathComponent("Latchkey"), new = base.appendingPathComponent("Pistachio")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("line\n".utf8).write(to: old.appendingPathComponent("access.jsonl"))
        try Paths.adoptLegacySupportDir(in: base)
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("access.jsonl"), encoding: .utf8), "line\n")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: old.path), "Pistachio")
        XCTAssertEqual(try String(contentsOf: old.appendingPathComponent("access.jsonl"), encoding: .utf8), "line\n",
                       "older tools reach the same files through the link")
        try Paths.adoptLegacySupportDir(in: base)   // again: nothing to do
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: old.path), "Pistachio")
    }

    func testAnEmptyNewFolderDoesNotBlockTheMoveButAFullOneDoes() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("support-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let old = base.appendingPathComponent("Latchkey"), new = base.appendingPathComponent("Pistachio")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: old.appendingPathComponent("access.jsonl"))
        try Paths.adoptLegacySupportDir(in: base)
        XCTAssertTrue(fm.fileExists(atPath: new.appendingPathComponent("access.jsonl").path))

        let base2 = fm.temporaryDirectory.appendingPathComponent("support-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base2) }
        let old2 = base2.appendingPathComponent("Latchkey"), new2 = base2.appendingPathComponent("Pistachio")
        try fm.createDirectory(at: old2, withIntermediateDirectories: true)
        try fm.createDirectory(at: new2, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: new2.appendingPathComponent("access.jsonl"))
        try Paths.adoptLegacySupportDir(in: base2)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: old2.path), "both full: neither is touched")
        XCTAssertEqual(try String(contentsOf: new2.appendingPathComponent("access.jsonl"), encoding: .utf8), "new")
    }

    func testLabelsLoseTheOldName() {
        XCTAssertEqual(StoreMigration.renamedText("Latchkey: shop/development/KEY"), "Pistachio: shop/development/KEY")
        XCTAssertEqual(StoreMigration.renamedText("Latchkey token"), "Pistachio token")
        XCTAssertEqual(StoreMigration.renamedText("Latchkey history: X"), "Pistachio history: X")
        XCTAssertNil(StoreMigration.renamedText("Pistachio: X"))
    }
}
