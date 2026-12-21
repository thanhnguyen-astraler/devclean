import Foundation

public struct ScanConfig: Sendable {
    public var home: URL
    /// `/private/tmp/claude-<uid>/s` — Claude Code session scratchpads live under `<id>/scratchpad`.
    public var claudeSessionsRoot: URL
    public var customPaths: [URL]
    public var now: Date
    /// A Claude session touched within this window counts as running and is locked.
    public var activeWindow: TimeInterval

    public init(home: URL, claudeSessionsRoot: URL, customPaths: [URL] = [],
                now: Date = Date(), activeWindow: TimeInterval = 3600) {
        self.home = home
        self.claudeSessionsRoot = claudeSessionsRoot
        self.customPaths = customPaths
        self.now = now
        self.activeWindow = activeWindow
    }

    public static func live() -> ScanConfig {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        // Literal /private/tmp: /tmp is a symlink and must not appear in guarded paths.
        let sessions = URL(fileURLWithPath: "/private/tmp/claude-\(getuid())/s", isDirectory: true)
        let configFile = home.appendingPathComponent(".config/devclean/paths")
        let text = (try? String(contentsOf: configFile, encoding: .utf8)) ?? ""
        return ScanConfig(home: home, claudeSessionsRoot: sessions,
                          customPaths: parseCustomPaths(text, home: home))
    }
}

public struct ScanResult: Sendable {
    public var items: [CleanItem]
    public var warnings: [String]
}

/// One path per line; `#` comments and blank lines ignored; leading `~/` expands to home.
public func parseCustomPaths(_ text: String, home: URL) -> [URL] {
    text.split(separator: "\n").compactMap { raw in
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { return nil }
        let path = line.hasPrefix("~/") ? home.path + "/" + line.dropFirst(2) : line
        guard path.hasPrefix("/"), PathGuard.components(path) != nil else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// True when `url` is an Xcode DerivedData folder (default or `-derivedDataPath`).
public func looksLikeDerivedData(_ url: URL) -> Bool {
    let fm = FileManager.default
    func has(_ sub: String) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(sub).path) }
    return has("Build/Intermediates.noindex") || has("Index.noindex") || has("ModuleCache.noindex")
        || (has("SourcePackages") && has("Build"))
}

func modificationDate(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
}

/// Cheap "is a build still writing here" check: newest mtime of the scratchpad and the
/// spots a build touches, without walking millions of files.
public func lastActivity(scratchpad: URL, derivedData: [URL]) -> Date {
    let own = [scratchpad, scratchpad.deletingLastPathComponent()].compactMap(modificationDate)
    return (own + derivedData.map(derivedDataActivity)).max() ?? .distantPast
}

/// Newest mtime among files every build rewrites (build.db, the log manifest, fast-ui locks).
/// Directory mtimes alone miss incremental builds that only touch deep files.
public func derivedDataActivity(_ dd: URL) -> Date {
    let subpaths = ["", "Logs/Build", "Logs/Build/LogStoreManifest.plist", "Logs/Test",
                    "Build/Products", "Build/Intermediates.noindex",
                    "Build/Intermediates.noindex/XCBuildData",
                    "Build/Intermediates.noindex/XCBuildData/build.db",
                    "Index.noindex", "Index.noindex/DataStore",
                    ".fastui-build.lock", ".fastui-build-state.json"]
    return subpaths.compactMap { modificationDate(dd.appendingPathComponent($0)) }.max() ?? .distantPast
}

public struct CacheScanner: Sendable {
    public let config: ScanConfig
    public let runner: CommandRunner

    public init(config: ScanConfig, runner: CommandRunner) {
        self.config = config
        self.runner = runner
    }

    /// Roots the cleaner may delete inside. Everything the scanner emits must fall under one.
    public func allowedRoots() -> [URL] {
        let home = config.home
        return [
            home.appendingPathComponent("Library/Developer"),
            home.appendingPathComponent("Library/Caches"),
            home.appendingPathComponent(".cocoapods"),
            home.appendingPathComponent(".npm"),
            home.appendingPathComponent(".Trash"),
            config.claudeSessionsRoot,
        ] + config.customPaths.map { $0.deletingLastPathComponent() }
    }

    public func scan(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) -> ScanResult {
        var warnings: [String] = []
        var items = pathCandidates(warnings: &warnings)
        items = measure(items, progress: progress)
        items += simulatorItems(warnings: &warnings)
        // Hide items too small to be worth it (empty build folders, freshly erased simulators).
        items = items.filter { $0.sizeBytes >= ($0.group == .simulator ? 100_000_000 : 1_000_000) }
        items.sort { ($0.group.rawValue, -$0.sizeBytes, $0.title) < ($1.group.rawValue, -$1.sizeBytes, $1.title) }
        return ScanResult(items: items, warnings: warnings)
    }

    // MARK: - Path-based items (sizes filled by `measure`)

    func pathCandidates(warnings: inout [String]) -> [CleanItem] {
        let home = config.home
        let dev = home.appendingPathComponent("Library/Developer")
        let caches = home.appendingPathComponent("Library/Caches")
        var items: [CleanItem] = claudeSessionItems()

        func pathItem(_ group: ItemGroup, _ title: String, _ url: URL, note: String? = nil) -> CleanItem {
            CleanItem(id: url.path, group: group, title: title, note: note, action: .deletePaths([url]))
        }

        for child in children(of: dev.appendingPathComponent("agent-dd")) {
            var item = pathItem(.agentDD, child.lastPathComponent, child)
            if let minutes = minutesSinceActive(child) {
                item.disabledReason = "agent đang build (hoạt động \(minutes) phút trước)"
            }
            items.append(item)
        }
        var buildCaches: [(String, URL)] = []
        for child in children(of: dev.appendingPathComponent("Xcode/DerivedData")) {
            buildCaches.append((child.lastPathComponent, child))
        }
        for child in children(of: dev.appendingPathComponent("XcodeBuildMCP/workspaces")) {
            buildCaches.append(("XcodeBuildMCP · " + child.lastPathComponent, child))
        }
        // Any other DerivedData folder directly under ~/Library/Developer (custom
        // -derivedDataPath used by test tools); Xcode/, CoreSimulator/ etc. never match.
        for child in children(of: dev) where looksLikeDerivedData(child) {
            buildCaches.append(("DerivedData khác · " + child.lastPathComponent, child))
        }
        for (title, url) in buildCaches {
            var item = pathItem(.buildCache, title, url)
            if let minutes = minutesSinceActive(url) {
                item.note = "⚠ vừa build \(minutes) phút trước"
                item.excludedFromBulk = true
            }
            items.append(item)
        }

        let toolCaches: [(String, URL)] = [
            ("Cache fast-ios-device-test", caches.appendingPathComponent("fast-ios-device-test")),
            ("Cache SwiftPM", caches.appendingPathComponent("org.swift.swiftpm")),
            ("CocoaPods specs (~/.cocoapods/repos)", home.appendingPathComponent(".cocoapods/repos")),
            ("Cache npm (~/.npm/_cacache)", home.appendingPathComponent(".npm/_cacache")),
            ("Cache Chrome (Caches/Google)", caches.appendingPathComponent("Google")),
            ("Cache Homebrew", caches.appendingPathComponent("Homebrew")),
            ("Bản cập nhật Orca còn sót", caches.appendingPathComponent("orca-updater")),
            ("Bản cập nhật Slack còn sót", caches.appendingPathComponent("com.tinyspeck.slackmacgap.ShipIt")),
        ]
        for (title, url) in toolCaches where exists(url) {
            items.append(pathItem(.toolCache, title, url))
        }

        let trash = home.appendingPathComponent(".Trash")
        if exists(trash) {
            if let contents = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                let entries = contents.filter { $0.lastPathComponent != ".DS_Store" }
                if !entries.isEmpty {
                    items.append(CleanItem(id: trash.path, group: .toolCache, title: "Thùng rác",
                                           note: "\(entries.count) mục", action: .deletePaths(entries)))
                }
            } else {
                warnings.append("Không đọc được Thùng rác (cần Full Disk Access cho Terminal) — bỏ qua.")
            }
        }

        for url in config.customPaths where exists(url) {
            items.append(pathItem(.custom, url.path.replacingOccurrences(of: home.path, with: "~"), url))
        }

        for child in children(of: dev.appendingPathComponent("Xcode/iOS DeviceSupport")) {
            items.append(pathItem(.deviceSupport, child.lastPathComponent, child))
        }
        return items
    }

    func claudeSessionItems() -> [CleanItem] {
        var items: [CleanItem] = []
        for session in children(of: config.claudeSessionsRoot) {
            let scratchpad = session.appendingPathComponent("scratchpad")
            let dds = children(of: scratchpad).filter(looksLikeDerivedData)
            guard !dds.isEmpty else { continue }
            let last = lastActivity(scratchpad: scratchpad, derivedData: dds)
            let minutes = Int(config.now.timeIntervalSince(last) / 60)
            let names = dds.map(\.lastPathComponent).sorted()
            let shown = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? ", …" : "")
            let disabled = config.now.timeIntervalSince(last) < config.activeWindow
                ? "phiên đang chạy (hoạt động \(max(minutes, 0)) phút trước)" : nil
            items.append(CleanItem(
                id: "claude:" + session.lastPathComponent, group: .claudeScratch,
                title: "Phiên \(session.lastPathComponent) · \(dds.count) thư mục",
                note: "\(shown) · sửa lần cuối \(Self.dateFormatter.string(from: last))",
                action: .deletePaths(dds), disabledReason: disabled))
        }
        return items
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return f
    }()

    // MARK: - Sizes

    /// Fills `sizeBytes` for path items with `du -skx`, several at a time.
    func measure(_ items: [CleanItem], progress: @escaping @Sendable (Int, Int) -> Void) -> [CleanItem] {
        let results = SizeBox(count: items.count)
        let total = items.count
        DispatchQueue.concurrentPerform(iterations: total) { index in
            if case .deletePaths(let urls) = items[index].action {
                results.set(index, diskUsage(urls))
            }
            progress(results.markDone(), total)
        }
        return items.enumerated().map { index, item in
            var copy = item
            copy.sizeBytes = results.value(index)
            return copy
        }
    }

    func diskUsage(_ urls: [URL]) -> Int64 {
        guard !urls.isEmpty,
              let result = try? runner.run(["/usr/bin/du", "-skx"] + urls.map(\.path)) else { return 0 }
        // du exits 1 on unreadable entries but still prints totals for the rest.
        return String(decoding: result.stdout, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line in line.split(separator: "\t").first.flatMap { Int64($0) } }
            .reduce(0, +) * 1024
    }

    // MARK: - Simulators and runtimes (sizes come from simctl JSON)

    func simulatorItems(warnings: inout [String]) -> [CleanItem] {
        let devices: [String: [SimDevice]]
        do {
            let result = try runner.run(["xcrun", "simctl", "list", "-j", "devices"])
            guard result.status == 0 else {
                warnings.append("Không đọc được danh sách simulator: \(result.firstErrorLine)")
                return []
            }
            devices = try decodeDevices(result.stdout)
        } catch {
            warnings.append("Không chạy được xcrun simctl — bỏ qua simulator và runtime.")
            return []
        }

        var items: [CleanItem] = []
        for (runtimeID, list) in devices {
            for device in list {
                let booted = device.state == "Booted"
                items.append(CleanItem(
                    id: "sim:" + device.udid, group: .simulator,
                    title: "\(device.name) · \(runtimeShortName(runtimeID))",
                    note: booted ? "đang bật, sẽ tắt trước khi erase" : nil,
                    sizeBytes: device.dataPathSize ?? 0,
                    action: .eraseSimulator(udid: device.udid, booted: booted)))
            }
        }

        do {
            let result = try runner.run(["xcrun", "simctl", "runtime", "list", "-j"])
            guard result.status == 0 else {
                warnings.append("Không đọc được danh sách runtime: \(result.firstErrorLine)")
                return items
            }
            for runtime in try decodeRuntimes(result.stdout)
            where runtime.state == "Ready" && runtime.deletable != false {
                let bound = runtime.runtimeIdentifier.map { boundDeviceCount(runtimeIdentifier: $0, devices: devices) } ?? 0
                let name = "iOS \(runtime.version ?? "?")" + (runtime.build.map { " (\($0))" } ?? "")
                items.append(CleanItem(
                    id: "runtime:" + runtime.identifier, group: .runtime, title: name,
                    note: bound > 0 ? "⚠ \(bound) máy ảo đang dùng" : "không máy ảo nào dùng",
                    sizeBytes: runtime.sizeBytes ?? 0,
                    action: .deleteRuntime(identifier: runtime.identifier)))
            }
        } catch {
            warnings.append("Không đọc được danh sách runtime.")
        }
        return items
    }

    // MARK: - Helpers

    /// Minutes since the folder's last build, when that is within `activeWindow`; else nil.
    func minutesSinceActive(_ derivedData: URL) -> Int? {
        let age = config.now.timeIntervalSince(derivedDataActivity(derivedData))
        return age < config.activeWindow ? max(Int(age / 60), 0) : nil
    }

    func children(of dir: URL) -> [URL] {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return contents
            .filter { $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

private final class SizeBox: @unchecked Sendable {
    private var sizes: [Int64]
    private var done = 0
    private let lock = NSLock()

    init(count: Int) { sizes = Array(repeating: 0, count: count) }

    func set(_ index: Int, _ value: Int64) {
        lock.lock(); sizes[index] = value; lock.unlock()
    }

    func value(_ index: Int) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return sizes[index]
    }

    func markDone() -> Int {
        lock.lock(); defer { lock.unlock() }
        done += 1
        return done
    }
}
