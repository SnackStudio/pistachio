import Foundation
import XCTest
@testable import PistachioCore

final class AppPreferencesTests: XCTestCase {
    /// A preferences suite of its own for one test. A suite named by a bare name lives in ~/Library/Preferences, and
    /// cfprefsd writes it back as an empty plist even after the domain is removed, so this one is named by a path in
    /// a temporary folder, which teardown deletes (#128).
    func makeSuite() throws -> (String, UserDefaults) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("latchkey-preferences-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = folder.appendingPathComponent("preferences").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        return (suite, defaults)
    }

    func testDefaultsAndPersistedDurations() throws {
        let (suite, defaults) = try makeSuite()
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.clipboardSeconds, 60)
        XCTAssertEqual(preferences.revealSeconds, 30)
        XCTAssertTrue(preferences.hideOnDeactivate)
        XCTAssertTrue(preferences.keepRunningFromDock)
        XCTAssertTrue(preferences.lockApp)
        XCTAssertEqual(preferences.lockAfterMinutes, 5)
        defaults.set(120, forKey: AppPreferences.Key.clipboardSeconds)
        defaults.set(10, forKey: AppPreferences.Key.revealSeconds)
        defaults.set(false, forKey: AppPreferences.Key.hideOnDeactivate)
        defaults.set(false, forKey: AppPreferences.Key.keepRunningFromDock)
        defaults.set(false, forKey: AppPreferences.Key.lockApp)
        defaults.set(15, forKey: AppPreferences.Key.lockAfterMinutes)
        let reloaded = AppPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reloaded.clipboardSeconds, 120)
        XCTAssertEqual(reloaded.revealSeconds, 10)
        XCTAssertFalse(reloaded.hideOnDeactivate)
        XCTAssertFalse(reloaded.keepRunningFromDock)
        XCTAssertFalse(reloaded.lockApp)
        XCTAssertEqual(reloaded.lockAfterMinutes, 15)
    }

    func testPaletteFollowsTheIconUntilChosenAndIgnoresUnknownChoices() throws {
        let (_, defaults) = try makeSuite()
        XCTAssertEqual(AppPreferences(defaults: defaults).palette, .pistachio)
        defaults.set("key", forKey: AppPreferences.Key.icon)
        XCTAssertEqual(AppPreferences(defaults: defaults).palette, .blue)
        defaults.set("plum", forKey: AppPreferences.Key.palette)
        XCTAssertEqual(AppPreferences(defaults: defaults).palette, .plum, "a chosen palette stays when the icon changes")
        defaults.set("pistachio", forKey: AppPreferences.Key.icon)
        XCTAssertEqual(AppPreferences(defaults: defaults).palette, .plum)
        defaults.set("neon", forKey: AppPreferences.Key.palette)
        XCTAssertEqual(AppPreferences(defaults: defaults).palette, .pistachio)
        XCTAssertEqual(AppPreferences.Palette(preference: "", iconPreference: "key"), .blue)
        XCTAssertEqual(AppPreferences.Palette.graphite.title, "Graphite")
    }

    func testWelcomeOpensOnAFreshMacUntilFinished() throws {
        let (_, defaults) = try makeSuite()
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertTrue(preferences.needsWelcome(existingUser: false))
        XCTAssertTrue(preferences.needsWelcome(existingUser: false), "only finishing it, or closing it, counts")
        preferences.finishWelcome()
        XCTAssertFalse(preferences.needsWelcome(existingUser: false))
    }

    func testWelcomeNeverOpensWherePistachioWasAlreadyInUse() throws {
        for setUp in [{ (_: UserDefaults) in }, { $0.set("0.5.0", forKey: AppPreferences.Key.lastSeenVersion) }] {
            let (_, defaults) = try makeSuite()
            setUp(defaults)
            let hasItems = defaults.string(forKey: AppPreferences.Key.lastSeenVersion) == nil
            XCTAssertFalse(AppPreferences(defaults: defaults).needsWelcome(existingUser: hasItems))
            XCTAssertTrue(defaults.bool(forKey: AppPreferences.Key.welcomeDone), "marked done, so it stays closed")
        }
    }

    func testUnsupportedDurationsCannotDisableAutomaticClearing() throws {
        let (_, defaults) = try makeSuite()
        for value: Any in [0, -1, Int.max, "never"] {
            defaults.set(value, forKey: AppPreferences.Key.clipboardSeconds)
            defaults.set(value, forKey: AppPreferences.Key.revealSeconds)
            defaults.set(value, forKey: AppPreferences.Key.lockAfterMinutes)
            XCTAssertEqual(AppPreferences(defaults: defaults).clipboardSeconds, 60)
            XCTAssertEqual(AppPreferences(defaults: defaults).revealSeconds, 30)
            XCTAssertEqual(AppPreferences(defaults: defaults).lockAfterMinutes, 5)
        }
    }

    func testIconChoicePersistsAndInvalidValuesUsePistachio() throws {
        let (suite, defaults) = try makeSuite()
        XCTAssertEqual(AppPreferences(defaults: defaults).icon, .pistachio)
        defaults.set("key", forKey: AppPreferences.Key.icon)
        let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(AppPreferences(defaults: reloaded).icon, .key)
        defaults.set("pistachio", forKey: AppPreferences.Key.icon)
        XCTAssertEqual(AppPreferences(defaults: reloaded).icon, .pistachio)
        for invalid: Any in ["unknown", "", 42, false] {
            defaults.set(invalid, forKey: AppPreferences.Key.icon)
            XCTAssertEqual(AppPreferences(defaults: defaults).icon, .pistachio)
        }
    }

    func testWhatsNewShowsOnceAfterEachUpdate() throws {
        let (_, defaults) = try makeSuite()
        let p = AppPreferences(defaults: defaults)
        XCTAssertFalse(p.takeWhatsNew(for: "0.4.0", existingUser: false), "a first install opens to the app")
        XCTAssertFalse(p.takeWhatsNew(for: "0.4.0", existingUser: true), "already seen")
        XCTAssertTrue(p.takeWhatsNew(for: "0.5.0", existingUser: true), "an update")
        XCTAssertFalse(p.takeWhatsNew(for: "0.5.0", existingUser: true))
        defaults.removeObject(forKey: AppPreferences.Key.lastSeenVersion)
        XCTAssertTrue(p.takeWhatsNew(for: "0.5.0", existingUser: true), "an update from a version that didn't record one")
    }

    func testTouchIDReuseDefaultsToFiveMinutesAndRejectsOtherValues() throws {
        let (_, defaults) = try makeSuite()
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.touchIDReuseMinutes, 5)
        defaults.set(0, forKey: AppPreferences.Key.touchIDReuseMinutes)
        XCTAssertEqual(preferences.touchIDReuseMinutes, 0, "every approval asks")
        defaults.set(7, forKey: AppPreferences.Key.touchIDReuseMinutes)
        XCTAssertEqual(preferences.touchIDReuseMinutes, 5)
    }

    func testGrantDefaultsPersistAndTheMostSpecificScopeWins() throws {
        let (_, defaults) = try makeSuite()
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.grantDefaults.resolve(["shop/development/DB"]), .standard)
        let hour = GrantDefault(allow: true, duration: 3600), day = GrantDefault(allow: true, duration: 86400)
        let never = GrantDefault(allow: false, duration: 3600), week = GrantDefault(allow: true, duration: 7 * 86400)
        preferences.grantDefaults = GrantDefaults(standard: hour, scoped: ["shop": day, "shop/production": never, "*/staging": week])
        let rules = preferences.grantDefaults
        XCTAssertEqual(rules.resolve(["shop/production/DB"]), never, "the project's environment before the project")
        XCTAssertEqual(rules.resolve(["shop/development/DB", "shop/development/KEY"]), day)
        XCTAssertEqual(rules.resolve(["shop/staging/DB"]), day, "the project before an environment in every project")
        XCTAssertEqual(rules.resolve(["site/staging/DB", "blog/staging/KEY"]), week)
        XCTAssertEqual(rules.resolve(["shop/development/DB", "site/development/KEY"]), hour, "no shared project or rule")
        XCTAssertEqual(rules.resolve(["AI_GATEWAY_API_KEY"]), hour, "shared items use the default")
        XCTAssertEqual(GrantDefault(allow: true, duration: 42).duration, GrantDefault.untilAgentQuits, "unknown durations fall back")
    }
}
