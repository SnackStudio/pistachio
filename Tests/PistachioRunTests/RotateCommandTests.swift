import Foundation
import XCTest
import PistachioCore

/// `pst rotate` in the tool itself, against a broker in memory, with a throwaway home folder for the access log it reads.
final class RotateCommandTests: XCTestCase {
    let store = MemoryStore(), records = MemoryEnvironmentStore(), remotes = MemoryRemoteStore()
    let socket = "/tmp/pst-\(UUID().uuidString.prefix(8)).sock"   // short: socket paths are limited to 104 bytes
    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("pst-rotate-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try store.save(name: "OPENAI", value: "fixture-old", kind: .token, agentSafe: false, note: "", usedIn: ["/tmp/shop/.env"], service: "OpenAI")
        try store.save(name: "UNUSED", value: "fixture-unused", kind: .token, agentSafe: false, note: "")
        try records.save(EnvironmentRecord(scope: "shop/production", variables: ["OPENAI_KEY": .credential("OPENAI")], legacyChecked: true))
        try remotes.save(RemoteLink(id: "l-1", scope: "shop/production", target: RemoteTarget(service: .fly, app: "shop-app")))
        let broker = Broker(store: store, approver: FixedApprover(true), logURL: nil, remotes: remotes, records: records), path = socket
        Thread.detachNewThread { try? broker.serve(socketPath: path) }
        var waited = 0
        while (try? UnixSocket.connect(socket)).map({ close($0) }) == nil && waited < 50 { usleep(100_000); waited += 1 }
    }

    override func tearDownWithError() throws {
        unlink(socket)
        try FileManager.default.removeItem(at: home)
    }

    func pst(_ args: String..., value: String = "") throws -> String {
        let p = Process(), out = Pipe(), input = Pipe()
        p.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("pistachio")
        p.arguments = args
        p.environment = ["PISTACHIO_SOCKET": socket, "PISTACHIO_NO_LAUNCH": "1", "PATH": "/usr/bin:/bin", "HOME": home.path, "CFFIXED_USER_HOME": home.path]
        p.standardInput = input
        p.standardOutput = out
        p.standardError = out
        try p.run()
        try? input.fileHandleForWriting.write(contentsOf: Data(value.utf8))
        try? input.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, text)
        XCTAssertFalse(text.contains("fixture-"), "never a value")
        return text
    }

    func testADryRunListsWhatUsesTheItemAndChangesNothing() throws {
        let text = try pst("rotate", "OPENAI", "UNUSED", "--dry-run", "--push", "--generate")
        XCTAssertTrue(text.contains("used by        shop/production as OPENAI_KEY"), text)
        XCTAssertTrue(text.contains("linked to      Fly shop-app, from shop/production  (not pushed yet)"), text)
        XCTAssertTrue(text.contains("reference in   /tmp/shop/.env  (no change needed)"), text)
        XCTAssertTrue(text.contains("UNUSED\n  nothing recorded uses it"), text)
        XCTAssertTrue(text.contains("Nothing was changed."), text)
        XCTAssertEqual(try store.values(["OPENAI", "UNUSED"]), ["OPENAI": "fixture-old", "UNUSED": "fixture-unused"])
    }

    func testRotatingASharedItemNamesTheLinkedEnvironmentsThatUseIt() throws {
        let text = try pst("rotate", "OPENAI", value: "fixture-new")
        XCTAssertTrue(text.contains("push the new values: pst push shop/production --only OPENAI"), text)
        XCTAssertEqual(try store.values(["OPENAI"]), ["OPENAI": "fixture-new"])
    }
}
