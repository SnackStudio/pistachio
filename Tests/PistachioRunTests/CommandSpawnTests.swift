import Foundation
import XCTest
@testable import pistachio

/// `pst run` starts its command as the command's own responsible process (SnackStudio/pistachio#206), so macOS asks
/// for and keeps privacy grants on the command, never on Pistachio's tool.
final class CommandSpawnTests: XCTestCase {
    let env = ["PATH": "/usr/bin:/bin"]

    func testTheCommandIsResponsibleForItself() throws {
        try XCTSkipUnless(CommandSpawn.disclaims, "this macOS has no responsibility_spawnattrs_setdisclaim")
        let pid = try CommandSpawn.start(["sleep", "5"], environment: env, replacing: false).get()
        defer { kill(pid, SIGKILL); _ = CommandSpawn.wait(pid) }
        XCTAssertEqual(CommandSpawn.responsible(for: pid), pid)
        XCTAssertNotEqual(CommandSpawn.responsible(for: getpid()), pid)
    }

    func testOutputReachesThePipesAndTheExitCodeIsPassedOn() throws {
        let out = Pipe(), err = Pipe()
        let pid = try CommandSpawn.start(["sh", "-c", "echo to-out; echo to-err >&2; exit 7"], environment: env, replacing: false,
                                         output: out, errors: err).get()
        let stdout = out.fileHandleForReading.readDataToEndOfFile(), stderr = err.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(CommandSpawn.wait(pid), 7)
        XCTAssertEqual(String(decoding: stdout, as: UTF8.self), "to-out\n")
        XCTAssertEqual(String(decoding: stderr, as: UTF8.self), "to-err\n")
    }

    func testTheCommandSeesOnlyTheEnvironmentItIsGiven() throws {
        let out = Pipe()
        let pid = try CommandSpawn.start(["sh", "-c", "echo \"$FIXTURE_NAME|$HOME\""], environment: env.merging(["FIXTURE_NAME": "fixture"]) { $1 },
                                         replacing: false, output: out).get()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(CommandSpawn.wait(pid), 0)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "fixture|\n")
    }

    func testASignalEndsWith128PlusTheSignal() throws {
        let pid = try CommandSpawn.start(["sleep", "5"], environment: env, replacing: false).get()
        kill(pid, SIGTERM)
        XCTAssertEqual(CommandSpawn.wait(pid), 128 + SIGTERM)
    }

    func testAMissingCommandEndsWith127() throws {
        let err = Pipe()
        let pid = try CommandSpawn.start(["pistachio-test-no-such-command"], environment: env, replacing: false, errors: err).get()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(CommandSpawn.wait(pid), 127)
    }
}
