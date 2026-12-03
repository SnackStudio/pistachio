import XCTest
@testable import PistachioCore

final class GenerateTests: XCTestCase {
    func testPasswordHasDefaultLengthAndEveryClass() throws {
        for _ in 0..<200 {
            let p = try Generate.value(.password)
            XCTAssertEqual(p.count, 24)
            XCTAssertTrue(p.contains(where: \.isUppercase))
            XCTAssertTrue(p.contains(where: \.isLowercase))
            XCTAssertTrue(p.contains(where: \.isNumber))
            XCTAssertTrue(p.contains(where: Generate.symbols.contains))
            XCTAssertTrue(p.allSatisfy((Generate.letters + Generate.digits + Generate.symbols).contains))
        }
    }

    func testShortestPasswordStillHasEveryClass() throws {
        for _ in 0..<200 {
            let p = try Generate.value(.password, length: 8)
            XCTAssertEqual(p.count, 8)
            XCTAssertTrue(p.contains(where: Generate.symbols.contains))
            XCTAssertTrue(p.contains(where: \.isNumber))
        }
    }

    func testLoginGetsAPassword() throws {
        let p = try Generate.value(.login)
        XCTAssertEqual(p.count, 24)
        XCTAssertTrue(p.contains(where: Generate.symbols.contains))
    }

    func testTokenUsesBase64URLAlphabet() throws {
        let t = try Generate.value(.token)
        XCTAssertEqual(t.count, 43)
        XCTAssertTrue(t.allSatisfy(Generate.tokenAlphabet.contains))
        XCTAssertEqual(try Generate.value(.token, length: 128).count, 128)
    }

    func testSymbolsNeedNoQuotingInShellEnvOrURL() {
        for c in "\"'\\$` #%@:/?&" { XCTAssertFalse(Generate.symbols.contains(c), "\(c)") }
    }

    func testRefusesKeysPlainValuesAndBadLengths() {
        XCTAssertThrowsError(try Generate.value(.key)) { XCTAssertEqual($0 as? Generate.Failure, .kind(.key)) }
        XCTAssertThrowsError(try Generate.value(.value)) { XCTAssertEqual($0 as? Generate.Failure, .kind(.value)) }
        XCTAssertThrowsError(try Generate.value(.note)) { XCTAssertEqual($0 as? Generate.Failure, .kind(.note)) }
        XCTAssertThrowsError(try Generate.value(.password, length: 7)) { XCTAssertEqual($0 as? Generate.Failure, .length(7)) }
        XCTAssertThrowsError(try Generate.value(.token, length: 129)) { XCTAssertEqual($0 as? Generate.Failure, .length(129)) }
    }

    func testValuesDiffer() throws {
        let values = try (0..<100).map { _ in try Generate.value(.token) }
        XCTAssertEqual(Set(values).count, 100)
    }

    /// With an alphabet of 3 and 3,000,000 draws, each character lands near 1,000,000 (standard deviation about 816).
    /// Plain modulo of a byte would give the first character 86/256 instead of 1/3, about 7,800 too many.
    func testDrawIsUniform() throws {
        let s = try Generate.draw(3_000_000, from: ["a", "b", "c"])
        let counts = Dictionary(grouping: s, by: { $0 }).mapValues(\.count)
        for c in "abc" { XCTAssertEqual(Double(counts[c] ?? 0), 1_000_000, accuracy: 4_000, "\(c)") }
    }
}
