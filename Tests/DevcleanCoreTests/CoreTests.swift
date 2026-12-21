import XCTest
@testable import DevcleanCore

/// Temporary directory with its literal /private/var path (temporaryDirectory gives /var/…,
/// and /var is a symlink — exactly the /tmp → /private/tmp situation devclean faces).
func makeTempDir() throws -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("devclean-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return URL(fileURLWithPath: (base.path as NSString).resolvingSymlinksInPath.replacingOccurrences(
        of: "^/var/", with: "/private/var/", options: .regularExpression))
}

func writeFile(_ url: URL, bytes: Int) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 7, count: bytes).write(to: url)
}

func mkdir(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// simctl answers from fixtures; everything else (du, rm, test) runs for real.
struct FakeRunner: CommandRunner {
    var devicesJSON: String? = #"{"devices":{}}"#
    var runtimesJSON: String? = "{}"
    let calls = CallLog()

    func run(_ args: [String]) throws -> CommandResult {
        calls.append(args)
        guard args.first == "xcrun" else { return try ProcessRunner().run(args) }
        if args == ["xcrun", "simctl", "list", "-j", "devices"] {
            guard let json = devicesJSON else { return CommandResult(status: 1, stdout: Data(), stderr: "boom") }
            return CommandResult(status: 0, stdout: Data(json.utf8), stderr: "")
        }
        if args == ["xcrun", "simctl", "runtime", "list", "-j"] {
            guard let json = runtimesJSON else { return CommandResult(status: 1, stdout: Data(), stderr: "boom") }
            return CommandResult(status: 0, stdout: Data(json.utf8), stderr: "")
        }
        return CommandResult(status: 0, stdout: Data(), stderr: "")
    }
}

final class CallLog: @unchecked Sendable {
    private var calls: [[String]] = []
    private let lock = NSLock()
    func append(_ c: [String]) { lock.lock(); calls.append(c); lock.unlock() }
    var simctlCalls: [[String]] { lock.lock(); defer { lock.unlock() }; return calls.filter { $0.first == "xcrun" } }
}

let devicesFixture = #"""
{"devices":{
 "com.apple.CoreSimulator.SimRuntime.iOS-27-1":[
   {"udid":"A","name":"iPhone Duo","state":"Booted","dataPathSize":6700000000,"isAvailable":true},
   {"udid":"B","name":"iPhone 17","state":"Shutdown","dataPathSize":6100000000,"isAvailable":true}],
 "com.apple.CoreSimulator.SimRuntime.iOS-18-6":[]
}}
"""#

let runtimesFixture = #"""
{"U1":{"identifier":"U1","version":"27.1","build":"24A94401","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-1","state":"Ready","sizeBytes":9000000000,"deletable":true},
 "U2":{"identifier":"U2","version":"18.6","build":"22G86","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-6","state":"Ready","sizeBytes":8838255185,"deletable":true},
 "U3":{"identifier":"U3","version":"27.0","build":"24A5390f","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-0","state":"Deleting","sizeBytes":1,"deletable":true}}
"""#

final class FormatTests: XCTestCase {
    func testFormatBytes() {
        XCTAssertEqual(formatBytes(0), "0 B")
        XCTAssertEqual(formatBytes(999), "999 B")
        XCTAssertEqual(formatBytes(262_000_000), "262 MB")
        XCTAssertEqual(formatBytes(47_600_000_000), "47.6 GB")
        XCTAssertEqual(formatBytes(1_000_000_000), "1.0 GB")
    }

    func testRuntimeShortName() {
        XCTAssertEqual(runtimeShortName("com.apple.CoreSimulator.SimRuntime.iOS-27-1"), "iOS 27.1")
    }

    func testCustomPaths() {
        let home = URL(fileURLWithPath: "/Users/me")
        let text = "# comment\n\n~/Library/Caches/foo\nrelative/bad\n/abs/ok\n/abs/../escape\n"
        XCTAssertEqual(parseCustomPaths(text, home: home).map(\.path), ["/Users/me/Library/Caches/foo", "/abs/ok"])
    }
}

final class PathGuardTests: XCTestCase {
    func testInsideOutsideAndRoot() throws {
        let t = try makeTempDir()
        let root = t.appendingPathComponent("root")
        try mkdir(root.appendingPathComponent("a"))
        let guardian = PathGuard(roots: [root])
        XCTAssertTrue(guardian.allows(root.appendingPathComponent("a")))
        XCTAssertTrue(guardian.allows(root.appendingPathComponent("a/b with space (1),x")))
        XCTAssertFalse(guardian.allows(root), "root itself is never deletable")
        XCTAssertFalse(guardian.allows(t.appendingPathComponent("other/a")))
        XCTAssertFalse(guardian.allows(URL(fileURLWithPath: root.path + "/../other")))
        XCTAssertFalse(guardian.allows(URL(fileURLWithPath: root.path + "x/a")), "prefix must match whole components")
    }

    func testSymlinkLeafAllowedButNotTraversed() throws {
        let t = try makeTempDir()
        let root = t.appendingPathComponent("root")
        let outside = t.appendingPathComponent("outside")
        try mkdir(root)
        try mkdir(outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        let guardian = PathGuard(roots: [root])
        XCTAssertTrue(guardian.allows(root.appendingPathComponent("link")))
        XCTAssertFalse(guardian.allows(root.appendingPathComponent("link/child")))
    }

    func testSymlinkAboveRootIsFine() throws {
        // Root under /private/var (literal); /var itself is a symlink above the root.
        let t = try makeTempDir()
        XCTAssertTrue(t.path.hasPrefix("/private/"))
        try mkdir(t.appendingPathComponent("s/1/scratchpad/dd"))
        let guardian = PathGuard(roots: [t.appendingPathComponent("s")])
        XCTAssertTrue(guardian.allows(t.appendingPathComponent("s/1/scratchpad/dd")))
        // The /var spelling is not inside the literal /private/var root.
        let varSpelling = URL(fileURLWithPath: t.path.replacingOccurrences(of: "/private/var/", with: "/var/"))
        XCTAssertFalse(guardian.allows(varSpelling.appendingPathComponent("s/1/scratchpad/dd")))
    }
}

final class SimctlTests: XCTestCase {
    func testDecodeAndBinding() throws {
        let devices = try decodeDevices(Data(devicesFixture.utf8))
        let runtimes = try decodeRuntimes(Data(runtimesFixture.utf8))
        XCTAssertEqual(runtimes.count, 3)
        XCTAssertEqual(devices["com.apple.CoreSimulator.SimRuntime.iOS-27-1"]?.count, 2)
        XCTAssertEqual(boundDeviceCount(runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-1", devices: devices), 2)
        XCTAssertEqual(boundDeviceCount(runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-18-6", devices: devices), 0)
    }
}

final class ScannerTests: XCTestCase {
    var home: URL!
    var sessions: URL!

    override func setUpWithError() throws {
        let t = try makeTempDir()
        home = t.appendingPathComponent("home")
        sessions = t.appendingPathComponent("claude/s")
        try mkdir(home)
        try mkdir(sessions)
    }

    func scanner(devices: String? = devicesFixture, runtimes: String? = runtimesFixture,
                 now: Date = Date()) -> CacheScanner {
        CacheScanner(config: ScanConfig(home: home, claudeSessionsRoot: sessions, now: now),
                runner: FakeRunner(devicesJSON: devices, runtimesJSON: runtimes))
    }

    func makeDerivedData(_ url: URL, bytes: Int = 2_000_000) throws {
        try writeFile(url.appendingPathComponent("Build/Intermediates.noindex/x.o"), bytes: bytes)
    }

    func testDerivedDataChildrenAndDeviceSupportWithSpaces() throws {
        try makeDerivedData(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc"))
        try makeDerivedData(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/Other-def"))
        let ds = home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport/iPhone12,1 26.7.1 (23H30)")
        try writeFile(ds.appendingPathComponent("Symbols/lib.dylib"), bytes: 2_000_000)

        let items = scanner().scan().items
        XCTAssertEqual(items.filter { $0.group == .buildCache }.count, 2)
        let dsItem = try XCTUnwrap(items.first { $0.group == .deviceSupport })
        guard case .deletePaths(let urls) = dsItem.action else { return XCTFail("wrong action") }; XCTAssertEqual(urls.map(\.path), [ds.path])
        XCTAssertGreaterThan(dsItem.sizeBytes, 0)
    }

    func testClaudeSessionsDetectDerivedDataAndLockActiveOnes() throws {
        let oldSession = sessions.appendingPathComponent("111/scratchpad")
        try makeDerivedData(oldSession.appendingPathComponent("dd-final"))
        try makeDerivedData(oldSession.appendingPathComponent("base-dd"))
        try writeFile(oldSession.appendingPathComponent("shots/a.png"), bytes: 1000)  // evidence: not DerivedData
        let activeSession = sessions.appendingPathComponent("222/scratchpad")
        try makeDerivedData(activeSession.appendingPathComponent("dd"))

        // Age everything to 3 hours, then make session 222 look like it is building now.
        let old = Date().addingTimeInterval(-3 * 3600)
        let fm = FileManager.default
        for path in try fm.subpathsOfDirectory(atPath: sessions.path) {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: sessions.appendingPathComponent(path).path)
        }
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: activeSession.appendingPathComponent("dd/Build/Intermediates.noindex").path)

        let items = scanner().scan().items.filter { $0.group == .claudeScratch }
        let oldItem = try XCTUnwrap(items.first { $0.id == "claude:111" })
        XCTAssertNil(oldItem.disabledReason)
        guard case .deletePaths(let oldURLs) = oldItem.action else { return XCTFail("wrong action") }; XCTAssertEqual(oldURLs.map(\.path), [oldSession.appendingPathComponent("base-dd").path,
                                                     oldSession.appendingPathComponent("dd-final").path])
        let activeItem = try XCTUnwrap(items.first { $0.id == "claude:222" })
        XCTAssertNotNil(activeItem.disabledReason)
    }

    func testRecentBuildsLockAgentDDAndWarnBuildCache() throws {
        let agent = home.appendingPathComponent("Library/Developer/agent-dd/my-app")
        let idleAgent = home.appendingPathComponent("Library/Developer/agent-dd/old")
        let xcodeDD = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc")
        for dd in [agent, idleAgent, xcodeDD] { try makeDerivedData(dd) }
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-3 * 3600)
        for path in try fm.subpathsOfDirectory(atPath: home.path) {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: home.appendingPathComponent(path).path)
        }
        // An incremental build rewrites build.db deep inside; directory mtimes stay old.
        for dd in [agent, xcodeDD] {
            let db = dd.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/build.db")
            try writeFile(db, bytes: 10)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: db.deletingLastPathComponent().path)
            try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: db.path)
        }

        let items = scanner().scan().items
        XCTAssertNotNil(items.first { $0.id == agent.path }?.disabledReason)
        XCTAssertNil(items.first { $0.id == idleAgent.path }?.disabledReason)
        let xcode = try XCTUnwrap(items.first { $0.id == xcodeDD.path })
        XCTAssertNil(xcode.disabledReason, "user's own build cache stays selectable")
        XCTAssertTrue(xcode.excludedFromBulk)

        var state = SelectionState(
            itemGroups: items.map(\.group),
            disabled: Set(items.indices.filter { items[$0].disabledReason != nil }),
            safe: Set(items.indices.filter { items[$0].group.safety == .safe && !items[$0].excludedFromBulk }))
        _ = state.handle(.toggleSafe)
        let picked = state.selected.map { items[$0].id }
        XCTAssertTrue(picked.contains(idleAgent.path))
        XCTAssertFalse(picked.contains(agent.path))
        XCTAssertFalse(picked.contains(xcodeDD.path))
    }

    func testCustomDerivedDataUnderDeveloperIsFound() throws {
        let custom = home.appendingPathComponent("Library/Developer/my-tool-dd")
        try makeDerivedData(custom)
        try writeFile(home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/X/data/f"), bytes: 2_000_000)
        let items = scanner().scan().items.filter { $0.group == .buildCache }
        XCTAssertEqual(items.map(\.id), [custom.path])
        XCTAssertEqual(items.first?.title, "DerivedData khác · my-tool-dd")
    }

    func testSymlinkNotFollowedForSize() throws {
        let dd = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App")
        try makeDerivedData(dd, bytes: 2_000_000)
        let big = home.appendingPathComponent("elsewhere/big.bin")
        try writeFile(big, bytes: 20_000_000)
        try FileManager.default.createSymbolicLink(at: dd.appendingPathComponent("link"), withDestinationURL: big)
        let item = try XCTUnwrap(scanner().scan().items.first { $0.group == .buildCache })
        XCTAssertLessThan(item.sizeBytes, 10_000_000)
    }

    func testSimulatorsAndRuntimes() throws {
        let items = scanner().scan().items
        let duo = try XCTUnwrap(items.first { $0.id == "sim:A" })
        XCTAssertEqual(duo.action, .eraseSimulator(udid: "A", booted: true))
        XCTAssertEqual(duo.title, "iPhone Duo · iOS 27.1")
        let r271 = try XCTUnwrap(items.first { $0.id == "runtime:U1" })
        XCTAssertEqual(r271.note, "⚠ 2 máy ảo đang dùng")
        let r186 = try XCTUnwrap(items.first { $0.id == "runtime:U2" })
        XCTAssertEqual(r186.note, "không máy ảo nào dùng")
        XCTAssertNil(items.first { $0.id == "runtime:U3" }, "runtimes already being deleted are hidden")
    }

    func testSimctlFailureKeepsOtherGroups() throws {
        try makeDerivedData(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App"))
        let result = scanner(devices: nil, runtimes: nil).scan()
        XCTAssertFalse(result.items.contains { $0.group == .simulator || $0.group == .runtime })
        XCTAssertTrue(result.items.contains { $0.group == .buildCache })
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testNpxIsNeverListed() throws {
        try writeFile(home.appendingPathComponent(".npm/_cacache/x"), bytes: 2_000_000)
        try writeFile(home.appendingPathComponent(".npm/_npx/server/index.js"), bytes: 1000)
        let paths = scanner().scan().items.flatMap { item -> [String] in
            if case .deletePaths(let urls) = item.action { return urls.map(\.path) }
            return []
        }
        XCTAssertTrue(paths.contains(home.appendingPathComponent(".npm/_cacache").path))
        XCTAssertFalse(paths.contains { $0.contains("_npx") })
    }

    func testEveryScannedPathPassesGuard() throws {
        try makeDerivedData(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App"))
        try makeDerivedData(sessions.appendingPathComponent("9/scratchpad/dd"))
        try writeFile(home.appendingPathComponent("Library/Caches/org.swift.swiftpm/x"), bytes: 2_000_000)
        let s = scanner(now: Date().addingTimeInterval(7200))
        let guardian = PathGuard(roots: s.allowedRoots())
        for item in s.scan().items {
            if case .deletePaths(let urls) = item.action {
                for url in urls { XCTAssertTrue(guardian.allows(url), url.path) }
            }
        }
    }
}

final class CleanerTests: XCTestCase {
    func testDeletesPathWithSpacesAndRefusesOutside() throws {
        let t = try makeTempDir()
        let root = t.appendingPathComponent("root")
        let target = root.appendingPathComponent("iPhone12,1 26.7.1 (23H30)")
        try writeFile(target.appendingPathComponent("f"), bytes: 10)
        let outside = t.appendingPathComponent("keep")
        try writeFile(outside.appendingPathComponent("f"), bytes: 10)
        let cleaner = Cleaner(pathGuard: PathGuard(roots: [root]), runner: FakeRunner())

        let ok = CleanItem(id: "1", group: .deviceSupport, title: "x", action: .deletePaths([target]))
        XCTAssertNoThrow(try cleaner.execute(ok).get())
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))

        let bad = CleanItem(id: "2", group: .custom, title: "x", action: .deletePaths([outside]))
        XCTAssertEqual(failureOf(cleaner.execute(bad)), .refusedPath(outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testDeletingSymlinkKeepsTarget() throws {
        let t = try makeTempDir()
        let root = t.appendingPathComponent("root")
        try mkdir(root)
        let target = t.appendingPathComponent("precious/f")
        try writeFile(target, bytes: 10)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target.deletingLastPathComponent())
        let cleaner = Cleaner(pathGuard: PathGuard(roots: [root]), runner: FakeRunner())
        XCTAssertNoThrow(try cleaner.execute(CleanItem(id: "l", group: .custom, title: "l", action: .deletePaths([link]))).get())
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testSimctlCommands() {
        let runner = FakeRunner()
        let cleaner = Cleaner(pathGuard: PathGuard(roots: []), runner: runner)
        _ = cleaner.execute(CleanItem(id: "a", group: .simulator, title: "a", action: .eraseSimulator(udid: "X", booted: true)))
        _ = cleaner.execute(CleanItem(id: "b", group: .simulator, title: "b", action: .eraseSimulator(udid: "Y", booted: false)))
        _ = cleaner.execute(CleanItem(id: "c", group: .runtime, title: "c", action: .deleteRuntime(identifier: "R")))
        XCTAssertEqual(runner.calls.simctlCalls, [
            ["xcrun", "simctl", "shutdown", "X"], ["xcrun", "simctl", "erase", "X"],
            ["xcrun", "simctl", "erase", "Y"],
            ["xcrun", "simctl", "runtime", "delete", "R"],
        ])
    }

    func testDisabledItemIsNeverTouched() throws {
        let t = try makeTempDir()
        let dd = t.appendingPathComponent("root/dd")
        try writeFile(dd.appendingPathComponent("f"), bytes: 10)
        let cleaner = Cleaner(pathGuard: PathGuard(roots: [t.appendingPathComponent("root")]), runner: FakeRunner())
        let item = CleanItem(id: "x", group: .claudeScratch, title: "x", action: .deletePaths([dd]), disabledReason: "đang chạy")
        XCTAssertEqual(failureOf(cleaner.execute(item)), .disabled("đang chạy"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dd.path))
    }

    func testWaitUntilStable() {
        var samples: [Int64] = [100_000_000_000, 105_000_000_000, 110_000_000_000, 110_020_000_000]
        var sleeps = 0
        let result = waitUntilStable(sample: { samples.removeFirst() }, sleep: { _ in sleeps += 1 })
        XCTAssertEqual(result, 110_020_000_000)
        XCTAssertEqual(sleeps, 3)

        var growing: Int64 = 0
        let timedOut = waitUntilStable(sample: { growing += 1_000_000_000; return growing },
                                       sleep: { _ in }, interval: 10, maxWait: 30)
        XCTAssertEqual(timedOut, 4_000_000_000)
    }
}

final class SelectionStateTests: XCTestCase {
    // items: 0,1 = buildCache; 2 = simulator (disabled); 3 = simulator
    let groups: [ItemGroup] = [.buildCache, .buildCache, .simulator, .simulator]

    func testRowsCursorAndItemToggles() {
        var s = SelectionState(itemGroups: groups, disabled: [2], safe: [0, 1])
        XCTAssertEqual(s.rows, [.group(.buildCache), .item(0), .item(1), .group(.simulator), .item(2), .item(3)])
        XCTAssertEqual(s.currentRow, .item(0), "starts on first selectable item")
        XCTAssertEqual(s.handle(.enter), .keepGoing, "nothing selected yet")
        _ = s.handle(.space)
        XCTAssertEqual(s.selected, [0])
        _ = s.handle(.down); _ = s.handle(.down); _ = s.handle(.down)
        XCTAssertEqual(s.currentRow, .item(2))
        _ = s.handle(.space)
        XCTAssertEqual(s.selected, [0], "disabled row cannot be ticked")
        _ = s.handle(.down); _ = s.handle(.down)
        XCTAssertEqual(s.currentRow, .group(.buildCache), "down from last row wraps")
    }

    func testGroupToggleAndCollapse() {
        var s = SelectionState(itemGroups: groups, disabled: [2], safe: [0, 1], collapsed: [.simulator])
        XCTAssertEqual(s.rows, [.group(.buildCache), .item(0), .item(1), .group(.simulator)])
        _ = s.handle(.up); _ = s.handle(.up)   // item0 → header buildCache → wraps? no: item0 -> header
        XCTAssertEqual(s.currentRow, .group(.simulator))
        _ = s.handle(.space)
        XCTAssertEqual(s.selected, [3], "space on a header ticks its enabled items, even collapsed")
        _ = s.handle(.space)
        XCTAssertEqual(s.selected, [])
        _ = s.handle(.right)
        XCTAssertEqual(s.rows.count, 6)
        _ = s.handle(.down)
        XCTAssertEqual(s.currentRow, .item(2))
        _ = s.handle(.left)
        XCTAssertEqual(s.currentRow, .group(.simulator), "collapsing from an item moves to its header")
        XCTAssertEqual(s.rows.count, 4)
    }

    func testBulkKeysAndOutcomes() {
        var s = SelectionState(itemGroups: groups, disabled: [2], safe: [0, 1])
        _ = s.handle(.toggleSafe)
        XCTAssertEqual(s.selected, [0, 1])
        _ = s.handle(.toggleSafe)
        XCTAssertEqual(s.selected, [])
        _ = s.handle(.toggleAll)
        XCTAssertEqual(s.selected, [0, 1, 3])
        _ = s.handle(.toggleAll)
        XCTAssertEqual(s.selected, [])
        _ = s.handle(.toggleAll)
        XCTAssertEqual(s.handle(.enter), .confirmed([0, 1, 3]))
        XCTAssertEqual(s.handle(.quit), .cancelled)
    }
}

func failureOf(_ result: Result<Void, CleanError>) -> CleanError? {
    if case .failure(let error) = result { return error }
    return nil
}
