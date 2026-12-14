import Foundation
import XCTest
import PistachioCore
@testable import pistachio

final class ShellHookTests: XCTestCase {
    func testTheNearestFolderWithAReferenceIsTheProjectAndTheSearchStopsAtHome() {
        let files = ["/Users/me/shop/.env.local": "DB=pistachio://shop/development/DB\n",
                     "/Users/me/site/.env": "PORT=3000\n",
                     "/Users/me/.env": "TOKEN=pistachio://TOKEN\n",
                     "/Users/.env": "TOKEN=pistachio://TOKEN\n"]
        func find(_ start: String) -> String? { ShellHook.projectFolder(from: start, home: "/Users/me", read: { files[$0] }) }
        XCTAssertEqual(find("/Users/me/shop/src/app"), "/Users/me/shop")
        XCTAssertEqual(find("/Users/me/site"), "/Users/me", "a file without references doesn't count; the search goes on up")
        XCTAssertEqual(find("/Users/me"), "/Users/me")
        XCTAssertNil(ShellHook.projectFolder(from: "/Users/me/site", home: "/Users/me/site", read: { files[$0] }),
                     "nothing above the home folder is read")
    }

    func testOnlyVariablesHoldingReferencesAreLoadedAndLocalOverridesTheEnvFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pistachio-hook-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "DB=pistachio://shop/development/DB\nPORT=3000\nKEY=pistachio://shop/development/OLD\n"
            .write(to: folder.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try "KEY=pistachio://shop/development/KEY\nCERT=pistachio-file://shop/development/CERT\n"
            .write(to: folder.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
        let env = try ShellHook.referencedVariables(in: folder.path)
        XCTAssertEqual(env, ["DB": "pistachio://shop/development/DB", "KEY": "pistachio://shop/development/KEY",
                             "CERT": "pistachio-file://shop/development/CERT"])
    }

    func testTheScriptQuotesValuesUnsetsWhatLeftAndRefusesNamesThatArentVariables() {
        let script = ShellHook.script(previous: ["OLD", "DB", "bad;rm"], values: ["DB": "a'b $(x) `y`", "bad name": "z"],
                                      folder: "/Users/me/it's")
        XCTAssertEqual(script.components(separatedBy: "\n"), [
            "unset OLD",
            "export DB='a'\\''b $(x) `y`'",
            "export PISTACHIO_SHELL_DIR='/Users/me/it'\\''s'",
            "export PISTACHIO_SHELL_VARS='DB'",
        ])
        XCTAssertEqual(ShellHook.script(previous: ["DB"], values: [:], folder: nil), "unset DB\nunset PISTACHIO_SHELL_DIR PISTACHIO_SHELL_VARS")
    }

    func testTheHookRunsOnChangeOfFolder() {
        XCTAssertTrue(ShellHook.hook(.zsh, tool: "/usr/local/bin/pst").contains("add-zsh-hook chpwd _pistachio_hook"))
        XCTAssertTrue(ShellHook.hook(.bash, tool: "/usr/local/bin/pst").contains(#"[[ "$PWD" == "${_PISTACHIO_PWD-}" ]] && return"#))
        XCTAssertTrue(ShellHook.hook(.zsh, tool: "/opt/my tools/pst").contains(#"eval "$('/opt/my tools/pst' shell-env)""#))
    }
}
