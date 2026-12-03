import Foundation
import Security
import XCTest
@testable import PistachioCore

final class CodeIdentityTests: XCTestCase {
    func testRequirementsCompile() {
        for identifier in [CodeIdentity.appIdentifier, CodeIdentity.toolIdentifier, CodeIdentity.browserHostIdentifier] {
            var requirement: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(CodeIdentity.requirement(identifier, team: "AAAAAAAAAA") as CFString, [], &requirement),
                           errSecSuccess, identifier)
        }
    }

    func testOnlyTheAppAndItsShippedHelpersMayBeReSignedByApple() {
        for identifier in [CodeIdentity.safariExtensionIdentifier, CodeIdentity.browserHostIdentifier] {
            XCTAssertTrue(CodeIdentity.requirement(identifier, team: "AAAAAAAAAA")
                .contains("entitlement[\"com.apple.application-identifier\"] = \"AAAAAAAAAA.\(identifier)\""), identifier)
        }
    }

    func testOnlyTheAppMayBeReSignedByApple() {
        let tool = CodeIdentity.requirement(CodeIdentity.toolIdentifier, team: "AAAAAAAAAA")
        XCTAssertEqual(tool, "anchor apple generic and identifier \"io.snackstud.latchkey.cli\" and certificate leaf[subject.OU] = \"AAAAAAAAAA\"")
        let app = CodeIdentity.requirement(CodeIdentity.appIdentifier, team: "AAAAAAAAAA")
        XCTAssertTrue(app.contains("certificate leaf[subject.OU] = \"AAAAAAAAAA\""))
        XCTAssertTrue(app.contains("entitlement[\"com.apple.application-identifier\"] = \"AAAAAAAAAA.io.snackstud.latchkey\""))
    }

    /// Against a real App Store or TestFlight copy of the app, when one is given:
    /// PISTACHIO_STORE_APP=/path/to/Pistachio.app PISTACHIO_STORE_TEAM=TEAMID swift test --filter CodeIdentityTests
    func testInstalledReSignedAppMatchesItsTeamOnly() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PISTACHIO_STORE_APP"], let team = env["PISTACHIO_STORE_TEAM"] else {
            throw XCTSkip("set PISTACHIO_STORE_APP and PISTACHIO_STORE_TEAM to check a re-signed copy")
        }
        let url = URL(fileURLWithPath: path)
        XCTAssertTrue(CodeIdentity.application(at: url, team: team))
        XCTAssertFalse(CodeIdentity.application(at: url, team: "AAAAAAAAAA"))
    }
}
