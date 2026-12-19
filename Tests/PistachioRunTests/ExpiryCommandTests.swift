import Foundation
import XCTest
import PistachioCore

/// `--expires` in the tool itself, against a broker in memory.
final class ExpiryCommandTests: XCTestCase {
    let store = MemoryStore()
    let socket = "/tmp/pst-\(UUID().uuidString.prefix(8)).sock"   // short: socket paths are limited to 104 bytes

    override func setUp() {
        let broker = Broker(store: store, approver: FixedApprover(true), logURL: nil), path = socket
        Thread.detachNewThread { try? broker.serve(socketPath: path) }
        var waited = 0
        while (try? UnixSocket.connect(socket)).map({ close($0) }) == nil && waited < 50 { usleep(100_000); waited += 1 }
    }

    override func tearDown() { unlink(socket) }

    @discardableResult
    func pst(_ args: String..., value: String = "", succeeds: Bool = true) throws -> String {
        let p = Process(), out = Pipe(), input = Pipe()
        p.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("pistachio")
        p.arguments = args
        p.environment = ["PISTACHIO_SOCKET": socket, "PISTACHIO_NO_LAUNCH": "1", "PATH": "/usr/bin:/bin"]
        p.standardInput = input
        p.standardOutput = out
        p.standardError = out
        try p.run()
        try? input.fileHandleForWriting.write(contentsOf: Data(value.utf8))
        try? input.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus == 0, succeeds, text)
        XCTAssertFalse(text.contains("fixture-"), "never a value")
        return text
    }

    func testSetListUpdateAndANewValue() throws {
        try pst("set", "KEY", "--expires", "2099-01-31", value: "fixture-one")
        XCTAssertTrue(try pst("list").contains("expires 2099-01-31"))
        try pst("update", "KEY", "--expires", "2020-01-31")
        XCTAssertTrue(try pst("list").contains("expired 2020-01-31"))
        XCTAssertTrue(try pst("list", "--json").contains("\"expires\" : \"2020-01-31\""))

        let changed = try pst("set", "KEY", value: "fixture-two")
        XCTAssertTrue(changed.contains("its expiry date was the old value's and was cleared"), changed)
        XCTAssertNil(try store.info("KEY")?.expires)
        XCTAssertFalse(try pst("set", "KEY", value: "fixture-three").contains("expiry"))
    }

    func testABadDayFailsAndChangesNothing() throws {
        try pst("set", "KEY", "--expires", "2099-01-31", value: "fixture-one")
        for bad in ["2099-02-30", "next week"] {
            XCTAssertTrue(try pst("update", "KEY", "--expires", bad, succeeds: false).contains("--expires takes a day"))
        }
        XCTAssertTrue(try pst("update", "KEY", "--expires", succeeds: false).contains("--expires takes a day"))
        XCTAssertEqual(try store.info("KEY")?.expires, "2099-01-31")
        try pst("update", "KEY", "--expires", "")
        XCTAssertNil(try store.info("KEY")?.expires)
    }
}
