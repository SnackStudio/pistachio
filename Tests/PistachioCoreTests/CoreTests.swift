import XCTest
@testable import PistachioCore

final class CoreTests: XCTestCase {
    func testMaskerReplacesWholeValue() {
        var m = Masker(secrets: ["fixture-value-000000"])
        var out = m.feed(Data("out=fixture-value-000000 done\n".utf8))
        out.append(m.flush())
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "out=<concealed by pistachio> done\n")
    }

    func testMaskerHandlesSplitAcrossChunks() {
        let sample = "fixture-value-000000"
        for cut in 1..<sample.count {
            var m = Masker(secrets: [sample])
            let text = "a " + sample + " b"
            let bytes = Array(text.utf8)
            let at = 2 + cut
            var out = m.feed(Data(bytes[..<at]))
            out.append(m.feed(Data(bytes[at...])))
            out.append(m.flush())
            XCTAssertEqual(String(decoding: out, as: UTF8.self), "a <concealed by pistachio> b", "cut at \(cut)")
        }
    }

    func testMaskerPassesOrdinaryOutputPromptly() {
        var m = Masker(secrets: ["fixture-value-000000"])
        let out = m.feed(Data("hello world\n".utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "hello world\n")
    }

    func testMaskerIgnoresShortValuesAndMasksEachLine() {
        var m = Masker(secrets: ["abc", "line-one-secret\nline-two-secret"])
        var out = m.feed(Data("abc line-two-secret".utf8))
        out.append(m.flush())
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "abc <concealed by pistachio>")
    }

    func testEnvFileParsing() throws {
        let text = """
        # comment
        export A=1
        B="two words"
        C='single # kept'
        D=plain # trailing comment
        E=latchkey://gemini
        """
        let parsed = Dictionary(uniqueKeysWithValues: try EnvFile.parse(text).map { ($0.key, $0.value) })
        XCTAssertEqual(parsed, ["A": "1", "B": "two words", "C": "single # kept", "D": "plain", "E": "latchkey://gemini"])
    }

    func testReferences() {
        let env = ["A": "latchkey://gemini", "URL": "postgres://u:latchkey://db.pass@host/db", "C": "plain"]
        XCTAssertEqual(References.names(in: env), ["gemini", "db.pass"])
        let out = References.resolve(env: env, with: ["gemini": "G", "db.pass": "P"])
        XCTAssertEqual(out, ["A": "G", "URL": "postgres://u:P@host/db", "C": "plain"])
        XCTAssertEqual(References.resolve("latchkey://missing", with: [:]), "latchkey://missing")
    }

    /// `pistachio://` reads exactly like `latchkey://`, and `latchkey://` keeps working (#122).
    func testBothSchemesAreReferences() {
        let env = ["A": "pistachio://gemini", "B": "latchkey://shop/development/KEY",
                   "URL": "postgres://u:pistachio://db.pass@host/db", "F": "pistachio-file://shop/production/P8",
                   "G": "latchkey-file://cert", "C": "plain"]
        XCTAssertEqual(References.names(in: env), ["gemini", "shop/development/KEY", "db.pass"])
        XCTAssertEqual(References.fileReferences(in: env), ["F": "shop/production/P8", "G": "cert"])
        let out = References.resolve(env: env, with: ["gemini": "G1", "shop/development/KEY": "K", "db.pass": "P"])
        XCTAssertEqual(out["A"], "G1")
        XCTAssertEqual(out["B"], "K")
        XCTAssertEqual(out["URL"], "postgres://u:P@host/db")
        XCTAssertEqual(References.wholeReference("pistachio://shop/development/KEY"), "shop/development/KEY")
        XCTAssertEqual(References.wholeReference("latchkey://KEY"), "KEY")
        XCTAssertNil(References.wholeReference("pistachio://has space"))
        XCTAssertNil(References.wholeReference("x-pistachio://KEY"))
        XCTAssertTrue(References.containsReference("prefix-pistachio://KEY"))
        XCTAssertFalse(References.containsReference("pistachio-file://KEY"))
        XCTAssertTrue(References.mentionsReference("pistachio-file://KEY"))
        XCTAssertEqual(EnvImport.classify(key: "API_KEY", value: "pistachio://API_KEY"), .reference)
    }

    /// `pist://` and `pist-file://` read the same as the other schemes.
    func testTheShortSchemeIsAReferenceToo() {
        let env = ["A": "pist://gemini", "URL": "postgres://u:pist://db.pass@host/db", "F": "pist-file://shop/production/P8"]
        XCTAssertEqual(References.names(in: env), ["gemini", "db.pass"])
        XCTAssertEqual(References.fileReferences(in: env), ["F": "shop/production/P8"])
        XCTAssertEqual(References.resolve(env: env, with: ["gemini": "G1", "db.pass": "P"])["URL"], "postgres://u:P@host/db")
        XCTAssertEqual(References.wholeReference("pist://shop/development/KEY"), "shop/development/KEY")
        XCTAssertTrue(References.mentionsReference("pist-file://KEY"))
        XCTAssertFalse(References.containsReference("pist-file://KEY"))
        XCTAssertEqual(References.renaming("A=pist://old\n", ["old": "new"]), "A=pist://new\n")
        XCTAssertEqual(EnvImport.classify(key: "API_KEY", value: "pist://API_KEY"), .reference)
    }

    func testRenamingKeepsEachReferenceInItsOwnScheme() {
        let text = "A=latchkey://old\nB=pistachio://old\nC=pistachio://other\n"
        XCTAssertEqual(References.renaming(text, ["old": "new"]), "A=latchkey://new\nB=pistachio://new\nC=pistachio://other\n")
    }

    func testReferencesAreWrittenInThePistachioScheme() {
        XCTAssertEqual(References.scheme, "pistachio://")
        XCTAssertEqual(References.fileScheme, "pistachio-file://")
        XCTAssertEqual(try EnvFile.rewrite("KEY=fixture\n", toReferences: ["KEY": "KEY"]), "KEY=pistachio://KEY\n")
        XCTAssertEqual(References.referenceID("latchkey://KEY"), "KEY", "files written before 0.7.1 still read")
    }

    func testNames() {
        XCTAssertTrue(Wire.isValidName("GEMINI_API_KEY"))
        XCTAssertTrue(Wire.isValidName("db.pass-1"))
        XCTAssertFalse(Wire.isValidName("has space"))
        XCTAssertFalse(Wire.isValidName(""))
    }
}
