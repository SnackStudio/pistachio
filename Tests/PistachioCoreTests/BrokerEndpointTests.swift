import XCTest
@testable import PistachioCore

final class BrokerEndpointTests: XCTestCase {
    let home = URL(fileURLWithPath: "/Users/fixture")
    func select(_ env: [String: String] = [:], team: String? = "TEAM123456", store: Bool = false) throws -> BrokerEndpoint {
        try BrokerEndpoint.select(environment: env, team: team, installedAppIsStore: store, home: home, directPath: "/direct/broker.sock")
    }

    func testChannelSelectionNeverFallsBackOrSilentlyChangesTrust() throws {
        XCTAssertEqual(try select().path, "/direct/broker.sock")
        let endpoint = try select(store: true)
        XCTAssertEqual(endpoint.path, "/Users/fixture/Library/Group Containers/TEAM123456.io.snackstud.latchkey/cli.sock")
        XCTAssertEqual(endpoint.authentication, .sameTeamApplication("TEAM123456"))
        XCTAssertEqual(try select(["LATCHKEY_BROKER": "direct"], store: true).path, "/direct/broker.sock")
        XCTAssertThrowsError(try select(["LATCHKEY_BROKER": "app-store"], team: nil))
        XCTAssertThrowsError(try select(["LATCHKEY_BROKER": "app-store"], team: "../other"))
        XCTAssertThrowsError(try select(["LATCHKEY_BROKER": "typo"]))
    }

    func testATrashedCopyBesideALiveOneIsIgnored() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copies-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("Applications/Test Flight/Pistachio 2.app")
        let trashed = root.appendingPathComponent(".Trash/Pistachio.app")
        let otherVolumeTrash = root.appendingPathComponent("Volumes/Work/.Trashes/501/Pistachio.app")
        for url in [live, trashed, otherVolumeTrash] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        XCTAssertEqual(BrokerEndpoint.usableCopies([trashed, live, otherVolumeTrash]), [live])
        XCTAssertEqual(BrokerEndpoint.usableCopies([root.appendingPathComponent("Missing.app")]), [], "a copy that isn't there")
        // With the trashed direct download gone from the list, only the live TestFlight kind is verified, so nothing
        // is refused as ambiguous.
        XCTAssertEqual(try BrokerEndpoint.installedKind(verified: [.store]) { _ in false }, .store)
    }

    /// The real install, when there is one: /Applications is on the writable data volume, not a disk image.
    func testAnAppInApplicationsIsUsable() throws {
        let app = URL(fileURLWithPath: "/Applications/Pistachio.app")
        guard FileManager.default.fileExists(atPath: app.path) else { throw XCTSkip("Pistachio isn't in /Applications") }
        XCTAssertEqual(BrokerEndpoint.usableCopies([app]), [app])
    }

    func testDuplicateCopiesAreResolvedByTheRunningVerifiedBrokerOrRefused() throws {
        func kind(_ verified: Set<BrokerEndpoint.InstalledKind>, running: Set<BrokerEndpoint.InstalledKind>) throws -> BrokerEndpoint.InstalledKind {
            try BrokerEndpoint.installedKind(verified: verified) { running.contains($0) }
        }
        XCTAssertEqual(try kind([], running: [.store]), .direct, "no verified copy: the direct socket, still authenticated")
        XCTAssertEqual(try kind([.store], running: []), .store)
        XCTAssertEqual(try kind([.direct], running: [.store]), .direct, "an unverified running copy never wins")
        XCTAssertEqual(try kind([.store, .direct], running: [.store]), .store)
        XCTAssertEqual(try kind([.store, .direct], running: [.direct]), .direct)
        XCTAssertThrowsError(try kind([.store, .direct], running: [.store, .direct])) {
            XCTAssertEqual($0 as? BrokerEndpoint.DiscoveryError, .bothRunning)
        }
        XCTAssertThrowsError(try kind([.store, .direct], running: [])) {
            XCTAssertEqual($0 as? BrokerEndpoint.DiscoveryError, .neitherRunning)
        }
    }

    func testOnlyASingleVerifiedCopyIsEverStarted() throws {
        let direct = URL(fileURLWithPath: "/Applications/Latchkey.app")
        let testFlight = URL(fileURLWithPath: "/Applications/Test Flight/Pistachio 2.app")
        XCTAssertNil(try BrokerEndpoint.copyToStart(verified: []), "nothing verified: nothing is started")
        XCTAssertEqual(try BrokerEndpoint.copyToStart(verified: [testFlight]), testFlight)
        XCTAssertEqual(try BrokerEndpoint.copyToStart(verified: [direct, URL(fileURLWithPath: "/Applications/./Latchkey.app/")]), direct,
                       "one copy listed twice is still one copy")
        XCTAssertThrowsError(try BrokerEndpoint.copyToStart(verified: [direct, testFlight])) {
            XCTAssertEqual($0 as? BrokerEndpoint.DiscoveryError, .severalToStart(2))
        }
    }

    func testForwardingIsExplicitAndCannotDisableLocalAuthentication() throws {
        let ssh = ["LATCHKEY_SOCKET": "/ssh/forward.sock"]
        XCTAssertEqual(try select(ssh).authentication, .sshForward)
        XCTAssertThrowsError(try select(ssh, store: true))
        XCTAssertEqual(try select(ssh.merging(["LATCHKEY_BROKER": "direct"]) { _, b in b }, store: true).authentication, .sshForward)
        XCTAssertEqual(BrokerEndpoint.local(path: "/local", team: "TEAM").authentication, .sameTeamApplication("TEAM"))
        XCTAssertEqual(try select(["LATCHKEY_BROKER": "app-store", "LATCHKEY_LOCAL_SOCKET": "/fixture"]).authentication,
                       .sameTeamApplication("TEAM123456"))
        XCTAssertThrowsError(try select(["LATCHKEY_LOCAL_SOCKET": "relative"]))
        XCTAssertThrowsError(try select(["LATCHKEY_LOCAL_SOCKET": "/local", "LATCHKEY_SOCKET": "/forward"]))
    }

    /// PISTACHIO_ names are read first; the LATCHKEY_ names keep working (#124).
    func testSettingsReadTheNewNameFirstAndFallBackToTheOld() throws {
        XCTAssertEqual(Setting.value("BROKER", in: ["LATCHKEY_BROKER": "direct"]), "direct")
        XCTAssertEqual(Setting.value("BROKER", in: ["PISTACHIO_BROKER": "app-store"]), "app-store")
        XCTAssertEqual(Setting.value("BROKER", in: ["PISTACHIO_BROKER": "direct", "LATCHKEY_BROKER": "app-store"]), "direct")
        XCTAssertEqual(Setting.value("SOCKET", in: ["PISTACHIO_SOCKET": "", "LATCHKEY_SOCKET": "/old"]), "", "a set new name wins even when empty")
        XCTAssertNil(Setting.value("BROKER", in: ["BROKER": "direct"]))

        XCTAssertEqual(try select(["PISTACHIO_BROKER": "direct"], store: true).path, "/direct/broker.sock")
        XCTAssertThrowsError(try select(["PISTACHIO_BROKER": "typo", "LATCHKEY_BROKER": "direct"]))
        XCTAssertEqual(try select(["PISTACHIO_SOCKET": "/ssh/new.sock"]).authentication, .sshForward)
        XCTAssertEqual(try select(["PISTACHIO_SOCKET": "/ssh/new.sock"]).path, "/ssh/new.sock")
        XCTAssertThrowsError(try select(["PISTACHIO_LOCAL_SOCKET": "/local", "LATCHKEY_SOCKET": "/forward"]))
        XCTAssertEqual(try select(["PISTACHIO_BROKER": "app-store", "PISTACHIO_LOCAL_SOCKET": "/fixture"]).path, "/fixture")
    }

    func testCommandContextParsesAllRunOptionsAndRejectsUnknownOnes() {
        func command(_ args: [String]) -> [String]? {
            PeerInfo(pid: 1, path: "/fixture/latchkey", cwd: "/project", chain: [],
                     arguments: ["latchkey", "run"] + args, isPistachioTool: true).runCommand
        }
        XCTAssertEqual(command(["--aws-role", "arn:fixture", "--aws-for", "15m", "--env-file=.env", "--proxy", "--", "node", "server.js"]), ["node", "server.js"])
        XCTAssertNil(command(["--new-unknown-option", "node"]))
        XCTAssertNil(command(["--aws-role"]))
        XCTAssertNil(command(["--"]))
    }

    func testCommandLineGateDoesNotExposeSafariFill() {
        XCTAssertEqual(Broker.Gate.commandLineTool.identifier, CodeIdentity.toolIdentifier)
        XCTAssertFalse(Broker.Gate.commandLineTool.ops.contains("fill"))
        XCTAssertTrue(Broker.Gate.commandLineTool.ops.contains("get"))
        XCTAssertFalse(Broker.Gate.safariExtension.ops.contains("get"))
    }
}
