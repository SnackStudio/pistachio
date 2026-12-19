import XCTest
@testable import PistachioCore

/// Values a platform sets or fills in itself are neither stored nor sent.
final class PlatformValueTests: XCTestCase {
    let peer = PeerInfo(pid: 1, path: "/usr/local/bin/pistachio", cwd: "/tmp", chain: ["zsh"])

    func testImportLeavesWhatRailwaySetsAndFillsIn() throws {
        let text = "RAILWAY_PROJECT_ID=p\nRAILWAY_GIT_BRANCH=main\nRAILWAY_RUN_UID=0\nDATABASE_URL=${{Postgres.DATABASE_URL}}\nMIXED=https://${{ api.RAILWAY_PUBLIC_DOMAIN }}/v1\nAPI_TOKEN=abc$" + "{{\n"
        let p = try EnvImport.plan(text, source: ".env")
        XCTAssertEqual(p.ignored.keys.sorted(), ["DATABASE_URL", "MIXED", "RAILWAY_GIT_BRANCH", "RAILWAY_PROJECT_ID"])
        XCTAssertEqual(p.items.map(\.name), ["API_TOKEN", "RAILWAY_RUN_UID"], "a setting you make, and a value that only looks a little like a reference")
        XCTAssertEqual(try EnvImport.plan("A=${{Postgres.URL}}", source: ".env", kinds: ["A": .token]).items.map(\.name), ["A"], "named, it's what you said")
    }

    func testAPushHoldsThemAndSendsTheRest() throws {
        let store = MemoryStore(), remotes = MemoryRemoteStore(), runner = FakeRunner()
        for (name, value) in [("VERCEL_ENV", "preview"), ("VERCEL_TOKEN", "t"), ("DB", "${{Postgres.DATABASE_URL}}"), ("KEY", "k")] {
            try store.save(name: "shop/preview/\(name)", value: value, kind: .token, agentSafe: false, note: "")
        }
        let vercel = RemoteLink(scope: "shop/preview", target: RemoteTarget(service: .vercel, project: "shop", environment: "preview"))
        let railway = RemoteLink(scope: "shop/preview", target: RemoteTarget(service: .railway, project: "p", environment: "staging", serviceName: "api"))
        try remotes.save(vercel)
        try remotes.save(railway)
        let b = Broker(store: store, approver: FixedApprover(true), logURL: nil, remotes: remotes, runner: runner)
        let r = b.handle(Request(op: "push", names: ["shop/preview"]), peer: peer)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(Set(runner.ran.filter { $0.tool == "vercel" }.map { $0.args[2] }), ["VERCEL_TOKEN", "KEY"])
        XCTAssertEqual(Set(runner.ran.filter { $0.tool == "railway" }.map { $0.args[2] }), ["VERCEL_ENV", "VERCEL_TOKEN", "DB", "KEY"], "Railway fills its own references in")
        XCTAssertEqual(Set((r.pushResults ?? []).filter { !$0.ok }.map(\.item)), ["shop/preview/VERCEL_ENV", "shop/preview/DB"])
        XCTAssertFalse((r.pushResults ?? []).contains { $0.error?.contains("${{") == true }, "an error never quotes a value")
    }

    func testOnlyNamesReadAtBuildGetTheNote() {
        XCTAssertNil(EnvImport.buildNote(["DB", "PUBLICITY"]))
        XCTAssertEqual(EnvImport.buildNote(["DB", "VITE_API"]), "VITE_API is read when the site is built: redeploy with a new build to use the new value.")
        XCTAssertEqual(EnvImport.readAtBuild(["VITE_B", "NEXT_PUBLIC_A", "VITE_B"]), ["NEXT_PUBLIC_A", "VITE_B"])
    }
}
