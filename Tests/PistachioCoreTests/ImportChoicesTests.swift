import XCTest
@testable import PistachioCore

final class ImportChoicesTests: XCTestCase {
    var folder: URL!
    var choices: ImportChoices { ImportChoices(url: folder.appendingPathComponent("Pistachio/import-choices.json")) }

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testSavesPerProjectForgetsAndStaysPrivate() throws {
        XCTAssertEqual(try choices.classes(project: "shop"), [:], "no file yet")
        try choices.save(["A": .setting, "B": .publicValue], project: "shop")
        try choices.save(["A": .secret], project: "blog")
        try choices.save(["B": nil, "C": .secret], project: "shop")
        XCTAssertEqual(try choices.classes(project: "shop"), ["A": .setting, "C": .secret])
        XCTAssertEqual(try choices.classes(project: "blog"), ["A": .secret])
        XCTAssertEqual(try choices.classes(project: "other"), [:])
        try choices.save(["A": .setting], project: "")
        XCTAssertEqual(try choices.classes(project: ""), [:], "shared items have no project")
        let mode = try FileManager.default.attributesOfItem(atPath: choices.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testAFileItCantReadIsReportedAndKept() throws {
        try choices.save(["A": .setting], project: "shop")
        for text in ["not json", #"{"version":2,"projects":{}}"#] {
            try Data(text.utf8).write(to: choices.url)
            XCTAssertThrowsError(try choices.classes(project: "shop"))
            XCTAssertThrowsError(try choices.save(["B": .secret], project: "shop"))
            XCTAssertEqual(try String(contentsOf: choices.url, encoding: .utf8), text)
        }
        try Data(#"{"version":1,"projects":{"shop":{"A":"reference"}}}"#.utf8).write(to: choices.url)
        XCTAssertThrowsError(try choices.classes(project: "shop"), "not a class you can choose")
    }

    func testSavingAtOnceLosesNothing() throws {
        let c = choices
        DispatchQueue.concurrentPerform(iterations: 40) { i in try? c.save(["K\(i)": .setting], project: "shop") }
        XCTAssertEqual(try c.classes(project: "shop").count, 40)
    }

    let text = """
    PORT=3000
    BUILD_TAG=a1b2c3d4e5f6a1b2c3d4e5f6
    API_TOKEN=abc
    REF=pistachio://X
    EMPTY=
    """

    func testEarlierChoicesChangeTheAutomaticClass() throws {
        let p = try EnvImport.plan(text, source: ".env", project: "shop", environment: "development",
                                   remembered: ["PORT": .publicValue, "BUILD_TAG": .setting, "API_TOKEN": .secret, "REF": .secret, "EMPTY": .secret])
        XCTAssertEqual(p.classes, ["PORT": .publicValue, "BUILD_TAG": .setting, "API_TOKEN": .secret, "REF": .reference])
        XCTAssertEqual(p.remembered, ["PORT", "BUILD_TAG"], "only where the automatic class differs")
        XCTAssertEqual(p.ignored["BUILD_TAG"], "setting: left in the file, as you chose before")
        XCTAssertEqual(p.items.first { $0.name == "shop/development/PORT" }?.kind, .value)
        XCTAssertNotEqual(p.items.first { $0.name == "shop/development/PORT" }?.agentSafe, true)
    }

    func testThisImportsOptionsWin() throws {
        let earlier: [String: ImportClass] = ["PORT": .secret, "BUILD_TAG": .setting, "API_TOKEN": .setting]
        let p = try EnvImport.plan(text, source: ".env", kinds: ["BUILD_TAG": .password], agentSafe: ["API_TOKEN"],
                                   classes: ["PORT": .setting], remembered: earlier)
        XCTAssertEqual(p.classes["PORT"], .setting)
        XCTAssertEqual(p.classes["BUILD_TAG"], .secret)
        XCTAssertEqual(p.classes["API_TOKEN"], .publicValue)
        XCTAssertEqual(p.remembered, [])
        let pattern = try EnvImport.plan(text, source: ".env", agentSafePatterns: ["BUILD_*"], remembered: earlier)
        XCTAssertEqual(pattern.classes["BUILD_TAG"], .publicValue)
    }

    func testACredentialIsNeverMadePlainByAnEarlierChoice() throws {
        for value in ["sk_live_" + "abc", "postgres://u:p@h/db", "\"-----BEGIN KEY-----\\nx\"", "ghp_" + "abc"] {
            for choice in [ImportClass.setting, .publicValue] {
                let p = try EnvImport.plan("X=\(value)", source: ".env", remembered: ["X": choice])
                XCTAssertEqual(p.classes["X"], .secret)
                XCTAssertEqual(p.remembered, [])
            }
        }
        let publishable = try EnvImport.plan("X=phc_abc", source: ".env", remembered: ["X": .publicValue])
        XCTAssertEqual(publishable.classes["X"], .publicValue)
    }

    func testAPlatformReferenceIsStillSkipped() throws {
        let p = try EnvImport.plan("DB=${{Postgres.DATABASE_URL}}", source: ".env", remembered: ["DB": .secret])
        XCTAssertTrue(p.items.isEmpty)
        XCTAssertEqual(p.ignored["DB"], "skipped: a reference the platform fills in")
    }

    func testABatchUsesEachFilesOwnProject() throws {
        let files = [(url: URL(fileURLWithPath: "/tmp/a/.env"), text: "TAG=one"), (url: URL(fileURLWithPath: "/tmp/b/.env"), text: "TAG=two")]
        let p = try EnvImport.batch(files, projectFor: { $0.path.hasPrefix("/tmp/a") ? "a" : "b" },
                                    rememberedFor: { $0 == "a" ? ["TAG": .setting] : [:] })
        XCTAssertEqual(p.files.map(\.remembered), [["TAG"], []])
        XCTAssertEqual(p.items.map(\.name), ["b/development/TAG"])
    }
}
