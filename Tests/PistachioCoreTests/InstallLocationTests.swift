import XCTest
@testable import PistachioCore

final class InstallLocationTests: XCTestCase {
    let home = "/Users/someone"
    var root: URL!, folder: URL!, trashed: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pst-move-\(UUID().uuidString.prefix(6))")
        folder = root.appendingPathComponent("Applications")
        trashed = root.appendingPathComponent("Trashed.app")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func assess(_ path: String, readOnly: Bool = false) -> InstallLocation.Verdict {
        InstallLocation.assess(bundlePath: path, home: home, readOnlyVolume: readOnly)
    }

    func testInstalledAndDevelopmentCopiesArentAsked() {
        for path in ["/Applications/Pistachio.app", "/Users/someone/Applications/Pistachio.app", "/Applications/Utilities/Pistachio.app",
                     "/Users/someone/Projects/pistachio/build/DerivedData/Build/Products/Debug/Pistachio.app"] {
            XCTAssertEqual(assess(path), .installed, path)
        }
    }

    func testOnlyADiskImageIsEjected() {
        XCTAssertEqual(assess("/Volumes/Pistachio 0.8/Pistachio.app", readOnly: true), .offerMove(ejecting: "/Volumes/Pistachio 0.8"))
        XCTAssertEqual(assess("/Volumes/Backup/Pistachio.app"), .offerMove(ejecting: nil), "an external disk")
        XCTAssertEqual(assess("/private/var/folders/x/T/AppTranslocation/1-A/d/Pistachio.app", readOnly: true), .offerMove(ejecting: nil))
        XCTAssertEqual(assess("/Users/someone/Downloads/Pistachio.app"), .offerMove(ejecting: nil))
        XCTAssertEqual(assess("/Users/someone/Desktop/Applications backup/Pistachio.app"), .offerMove(ejecting: nil))
    }

    func testTheUsersApplicationsFolderIsTheFallback() {
        XCTAssertEqual(InstallLocation.folder(home: home, sharedIsWritable: true).path, "/Applications")
        XCTAssertEqual(InstallLocation.folder(home: home, sharedIsWritable: false).path, "/Users/someone/Applications")
    }

    /// A stand-in app: a folder holding its build number and who signed it.
    func app(_ url: URL, build: Int, signed: Bool = true) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "\(build)".write(to: url.appendingPathComponent("build"), atomically: true, encoding: .utf8)
        if signed { try "".write(to: url.appendingPathComponent("signed"), atomically: true, encoding: .utf8) }
        return url
    }
    func build(_ url: URL) -> Int { Int((try? String(contentsOf: url.appendingPathComponent("build"), encoding: .utf8)) ?? "") ?? 0 }
    func signed(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent("signed").path) }
    func install(_ app: URL) throws -> URL {
        try InstallLocation.install(app, into: folder, build: build, verified: signed) { try FileManager.default.moveItem(at: $0, to: self.trashed) }
    }
    func contents() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }

    func testItCopiesAndReplacesOnlyAnOlderCopy() throws {
        let first = try install(try app(root.appendingPathComponent("a.app"), build: 5))
        XCTAssertEqual(first.lastPathComponent, "Pistachio.app")
        XCTAssertEqual(build(first), 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashed.path))

        _ = try install(try app(root.appendingPathComponent("older.app"), build: 4))
        XCTAssertEqual(build(first), 5, "the newer copy already there is used")
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashed.path))

        _ = try install(try app(root.appendingPathComponent("newer.app"), build: 6))
        XCTAssertEqual(build(first), 6)
        XCTAssertEqual(build(trashed), 5)
        XCTAssertEqual(try contents(), ["Pistachio.app"], "nothing half-copied is left")
    }

    func testAnotherAppAndABadCopyChangeNothing() throws {
        let other = try app(folder.appendingPathComponent("Pistachio.app"), build: 1, signed: false)
        XCTAssertThrowsError(try install(try app(root.appendingPathComponent("a.app"), build: 5)))
        XCTAssertEqual(build(other), 1)

        try FileManager.default.removeItem(at: other)
        _ = try app(other, build: 1)
        XCTAssertThrowsError(try install(try app(root.appendingPathComponent("bad.app"), build: 5, signed: false)))
        XCTAssertEqual(build(other), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashed.path))
        XCTAssertEqual(try contents(), ["Pistachio.app"])
    }
}
