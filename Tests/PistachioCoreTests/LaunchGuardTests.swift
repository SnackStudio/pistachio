import XCTest
@testable import PistachioCore

final class LaunchGuardTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func copy(_ pid: Int32, _ seconds: Double?, verified: Bool = true) -> LaunchGuard.Copy {
        LaunchGuard.Copy(pid: pid, launched: seconds.map { t0.addingTimeInterval($0) }, verified: verified)
    }

    func testALaterLaunchHandsOverToTheRunningCopy() {
        let running = copy(100, 0), me = copy(200, 5)
        XCTAssertEqual(LaunchGuard.handOver(to: [running], me: me, signed: true), running)
        XCTAssertNil(LaunchGuard.handOver(to: [me], me: running, signed: true), "the earlier copy keeps running")
    }

    func testTwoCopiesStartingTogetherNeverBothQuit() {
        let a = copy(100, 0), b = copy(200, 0)
        let aQuits = LaunchGuard.handOver(to: [b], me: a, signed: true) != nil
        let bQuits = LaunchGuard.handOver(to: [a], me: b, signed: true) != nil
        XCTAssertNotEqual(aQuits, bQuits, "exactly one of them quits")
        XCTAssertTrue(bQuits, "same launch time: the lower process ID stays")
        let unknown = copy(300, nil), known = copy(50, 0)
        XCTAssertNotNil(LaunchGuard.handOver(to: [unknown], me: known, signed: true), "an unknown launch time counts as earliest")
    }

    func testASignedCopyDefersOnlyToAVerifiedOne() {
        let impostor = copy(100, 0, verified: false), me = copy(200, 5)
        XCTAssertNil(LaunchGuard.handOver(to: [impostor], me: me, signed: true), "an unsigned process with the bundle ID can't stop Pistachio")
        XCTAssertEqual(LaunchGuard.handOver(to: [impostor], me: me, signed: false), impostor, "an unsigned development build defers to any copy")
        XCTAssertNil(LaunchGuard.handOver(to: [me], me: me, signed: true), "never itself")
    }
}
