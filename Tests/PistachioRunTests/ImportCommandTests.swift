import Foundation
import XCTest
import PistachioCore

/// `pst import` itself, against a broker in memory, with its saved choices in a throwaway home folder.
final class ImportCommandTests: XCTestCase {
    var root: URL!
    var socket = ""
    var saved: URL { root.appendingPathComponent("home/Library/Application Support/Pistachio/import-choices.json") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pst-import-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        socket = "/tmp/pst-\(UUID().uuidString.prefix(8)).sock"   // short: socket paths are limited to 104 bytes
        for name in [".env", ".env.production"] {
            try "PORT=3000\nBUILD_TAG=a1b2c3d4e5f6a1b2c3d4e5f6\nAPI_TOKEN=fixture-value\n"
                .write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        unlink(socket)
    }

    func serve(approving: Bool) -> MemoryStore {
        let store = MemoryStore(), path = socket
        let broker = Broker(store: store, approver: FixedApprover(approving), logURL: nil)
        Thread.detachNewThread { try? broker.serve(socketPath: path) }
        var waited = 0
        while (try? UnixSocket.connect(socket)).map({ close($0) }) == nil && waited < 50 { usleep(100_000); waited += 1 }
        return store
    }

    @discardableResult
    func pst(_ args: String..., succeeds: Bool = true) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("pistachio")
        p.arguments = args
        p.currentDirectoryURL = root
        let home = root.appendingPathComponent("home").path
        p.environment = ["PISTACHIO_SOCKET": socket, "PISTACHIO_NO_LAUNCH": "1", "PATH": "/usr/bin:/bin", "HOME": home, "CFFIXED_USER_HOME": home]
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus == 0, succeeds, text)
        XCTAssertFalse(text.contains("fixture-value") || text.contains("a1b2c3"), "never a value")
        return text
    }

    func testChoicesAreKeptForTheProjectUsedLaterAndForgotten() throws {
        let store = serve(approving: true)
        try pst("import", ".env", "--project", "shop", "--class", "BUILD_TAG=setting", "--dry-run")
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path), "a dry run saves nothing")

        let first = try pst("import", ".env", "--project", "shop", "--class", "BUILD_TAG=setting", "--class", "PORT=public")
        XCTAssertTrue(first.contains("remembered for later imports: BUILD_TAG, PORT"), first)
        XCTAssertEqual(try store.list().map(\.name).sorted(), ["shop/development/API_TOKEN", "shop/development/PORT"])
        let file = try String(contentsOf: saved, encoding: .utf8)
        XCTAssertFalse(file.contains("3000") || file.contains("a1b2c3"), file)

        let later = try pst("import", ".env.production", "--project", "shop")
        XCTAssertTrue(later.contains("BUILD_TAG  (setting: left in the file, as you chose before)"), later)
        XCTAssertTrue(later.contains("shop/production/PORT  public, value, as you chose before"), later)
        XCTAssertFalse(later.contains("remembered for"), later)

        let batch = try pst("import", ".env", ".env.production", "--project", "shop", "--dry-run")
        XCTAssertTrue(batch.contains("classed as you chose before: BUILD_TAG, PORT"), batch)
        let other = try pst("import", ".env", "--project", "blog", "--dry-run")
        XCTAssertFalse(other.contains("as you chose before"), other)

        try pst("import", ".env", "--project", "shop", "--class", "BUILD_TAG=auto")
        XCTAssertEqual(try ImportChoices(url: saved).classes(project: "shop"), ["PORT": .publicValue])
        XCTAssertTrue(try store.list().contains { $0.name == "shop/development/BUILD_TAG" })
    }

    func testARefusedImportSavesNothing() throws {
        let store = serve(approving: false)
        try pst("import", ".env", "--project", "shop", "--class", "BUILD_TAG=public", succeeds: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testADamagedFileIsLeftAloneAndTheImportGoesOn() throws {
        let store = serve(approving: true)
        try FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "nope".write(to: saved, atomically: true, encoding: .utf8)
        let out = try pst("import", ".env", "--project", "shop", "--class", "PORT=public")
        XCTAssertTrue(out.contains("using the automatic classes"), out)
        XCTAssertTrue(out.contains("couldn't remember your --class choices"), out)
        XCTAssertEqual(try store.list().count, 3)
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "nope")
    }
}
