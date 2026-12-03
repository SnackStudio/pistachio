import XCTest
@testable import PistachioCore

final class BackgroundLaunchTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testQuitsOnlyWhenStartedForARequestHiddenAndIdle() {
        let idle = now.addingTimeInterval(-BackgroundLaunch.idleLimit)
        XCTAssertTrue(BackgroundLaunch.shouldQuit(forRequest: true, somethingShown: false, lastRequest: idle, now: now))
        XCTAssertFalse(BackgroundLaunch.shouldQuit(forRequest: false, somethingShown: false, lastRequest: idle, now: now),
                       "opened by you, or since opened by you")
        XCTAssertFalse(BackgroundLaunch.shouldQuit(forRequest: true, somethingShown: true, lastRequest: idle, now: now),
                       "a window, the approval panel or the menu bar panel is showing")
        XCTAssertFalse(BackgroundLaunch.shouldQuit(forRequest: true, somethingShown: false, lastRequest: now.addingTimeInterval(-60), now: now),
                       "a request within the idle limit")
    }
}
