import XCTest
@testable import PistachioCore

/// #285: two copies of Pistachio sharing the grants item count a limited grant's use one at a time, through an
/// advisory lock on a file in the App Group container. Here the copies are two GrantStores on one shared backing, and
/// the lock file is in a temporary folder.
final class GrantLockTests: XCTestCase {
    func lockPath() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("grant-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("grants.lock").path
    }

    /// Holds every save until both copies have made both of their reads (one to see whether the grant is limited, one to
    /// count), or `patience` passes: the interleaving the lock exists to prevent. With the lock, the second copy can't
    /// make its counting read, so the first one's save goes ahead when `patience` runs out.
    final class MeetingBacking: GrantBacking, @unchecked Sendable {
        let inner = MemoryGrantBacking()
        let patience: TimeInterval
        private let changed = NSCondition()
        private var loads = 0
        private var meeting = false
        init(patience: TimeInterval) { self.patience = patience }

        func start() { changed.withLock { loads = 0; meeting = true } }

        func load() -> Data? {
            let data = inner.load()
            changed.withLock { loads += 1; changed.broadcast() }
            return data
        }

        func save(_ data: Data) -> Bool {
            changed.withLock {
                let end = Date().addingTimeInterval(patience)
                while meeting, loads < 4, changed.wait(until: end) {}
            }
            return inner.save(data)
        }
    }

    func race(patience: TimeInterval, changeLock: (() -> GrantLock?)) -> Int {
        let shared = MeetingBacking(patience: patience)
        let id = GrantStore(backing: shared).add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600,
                                                  createdBy: "t", uses: 1).id
        let copies = [GrantStore(backing: shared, changeLock: changeLock()), GrantStore(backing: shared, changeLock: changeLock())]
        shared.start()
        let lock = NSLock(), done = DispatchGroup()
        nonisolated(unsafe) var counted = 0
        // A thread each: a busy machine may run a concurrentPerform's iterations one after the other.
        for copy in copies {
            done.enter()
            Thread.detachNewThread {
                if copy.used([id]) { lock.withLock { counted += 1 } }
                done.leave()
            }
        }
        done.wait()
        return lock.withLock { counted }
    }

    func testWithoutTheLockTwoCopiesCanBothCountTheLastUse() {
        // The negative control: this is the race #285 closes.
        XCTAssertEqual(race(patience: 30, changeLock: { nil }), 2)
    }

    func testWithTheLockOnlyOneCopyCountsTheLastUse() throws {
        let path = try lockPath()
        XCTAssertEqual(race(patience: 0.3, changeLock: { FileGrantLock(path: path) }), 1)
    }

    func testManyConcurrentUsesAcrossTwoCopiesReleaseOnce() throws {
        let path = try lockPath()
        let shared = MemoryGrantBacking()
        let id = GrantStore(backing: shared).add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600,
                                                  createdBy: "t", uses: 1).id
        let copies = [GrantStore(backing: shared, changeLock: FileGrantLock(path: path)),
                      GrantStore(backing: shared, changeLock: FileGrantLock(path: path))]
        let lock = NSLock()
        var counted = 0
        DispatchQueue.concurrentPerform(iterations: 16) { i in
            if copies[i % 2].used([id]) { lock.withLock { counted += 1 } }
        }
        XCTAssertEqual(counted, 1)
    }

    /// Holds the lock on another thread until told to let go.
    func hold(_ path: String) -> DispatchSemaphore {
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = FileGrantLock(path: path).withLock { held.signal(); release.wait() }
        }
        held.wait()
        return release
    }

    func testAHeldLockRefusesTheUseAndTheBrokerReleasesNothing() throws {
        let path = try lockPath()
        let grants = GrantStore(backing: MemoryGrantBacking(), changeLock: FileGrantLock(path: path, timeout: 0.2))
        grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t", uses: 1)
        let items = MemoryStore()
        try items.save(name: "shop/dev/API", value: "fixture-value", kind: .token, agentSafe: false, note: "")
        let broker = Broker(store: items, approver: FixedApprover(false), logURL: nil, grants: grants)
        let release = hold(path)
        let started = Date()
        let r = broker.handle(Request(op: "get", names: ["shop/dev/API"]),
                              peer: PeerInfo(pid: 1, path: "/usr/local/bin/pst", cwd: "/tmp/shop", chain: ["zsh"]))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertFalse(r.ok)
        XCTAssertNil(r.values)
        release.signal()
        // Once it's free the grant is still there, unspent.
        XCTAssertEqual(broker.handle(Request(op: "get", names: ["shop/dev/API"]),
                                     peer: PeerInfo(pid: 1, path: "/usr/local/bin/pst", cwd: "/tmp/shop", chain: ["zsh"])).values?["shop/dev/API"],
                       "fixture-value")
    }

    func testARevokeWithoutTheLockEndsTheGrantHereAndIsReportedUnsaved() throws {
        let path = try lockPath()
        let shared = MemoryGrantBacking()
        let grants = GrantStore(backing: shared, changeLock: FileGrantLock(path: path, timeout: 0.1))
        let g = grants.add(names: ["shop/dev/API"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        let release = hold(path)
        defer { release.signal() }
        XCTAssertEqual(grants.revoke(g.id), 1)
        XCTAssertTrue(grants.saveFailed)
        XCTAssertNil(grants.covering("shop/dev/API", cwd: "/tmp/shop"))
        XCTAssertNotNil(GrantStore(backing: shared).covering("shop/dev/API", cwd: "/tmp/shop"))
    }

    func testALockHeldByAProcessThatDiesIsFreeAgain() throws {
        let path = try lockPath()
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-I", "-c", """
            import fcntl, os, sys, time
            fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX)
            print("held", flush=True)
            time.sleep(60)
            """, path]
        let out = Pipe()
        holder.standardOutput = out
        try holder.run()
        addTeardownBlock { if holder.isRunning { holder.terminate() } }
        XCTAssertEqual(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "held")
        XCTAssertNil(FileGrantLock(path: path, timeout: 0.1).withLock { true })
        kill(holder.processIdentifier, SIGKILL)
        holder.waitUntilExit()
        XCTAssertEqual(FileGrantLock(path: path, timeout: 1).withLock { true }, true)
    }

    final class CountingSaves: GrantBacking, @unchecked Sendable {
        let inner = MemoryGrantBacking()
        private let lock = NSLock()
        private var n = 0
        var saves: Int { lock.withLock { n } }
        func load() -> Data? { inner.load() }
        func save(_ data: Data) -> Bool { lock.withLock { n += 1 }; return inner.save(data) }
    }

    func testReadingNeverWritesSoItCantPutBackAUseAnotherCopyCounted() {
        let backing = CountingSaves()
        let now = Date()
        let grants = GrantStore(backing: backing)
        grants.add(names: ["shop/dev/OLD"], folder: "/tmp/shop", duration: 60, createdBy: "t", now: now.addingTimeInterval(-120))
        let before = backing.saves
        XCTAssertTrue(grants.all(now: now).isEmpty)
        XCTAssertEqual(backing.saves, before)
        // The next change drops it from the store.
        grants.add(names: ["shop/dev/NEW"], folder: "/tmp/shop", duration: 3600, createdBy: "t")
        XCTAssertEqual(GrantStore(backing: backing.inner).all().flatMap(\.names), ["shop/dev/NEW"])
    }

    func testTheLockFileIsCreatedOwnerOnlyAndHoldsNothing() throws {
        let path = try lockPath()
        _ = FileGrantLock(path: path).withLock { () }
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((attrs[.size] as? NSNumber)?.intValue, 0)
    }
}
