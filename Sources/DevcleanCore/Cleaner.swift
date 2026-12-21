import Foundation

public enum CleanError: Error, Equatable, Sendable {
    case refusedPath(String)
    case commandFailed(String)
    case disabled(String)

    public var message: String {
        switch self {
        case .refusedPath(let path): return "từ chối xoá ngoài vùng cho phép: \(path)"
        case .commandFailed(let detail): return detail
        case .disabled(let reason): return reason
        }
    }
}

public struct Cleaner: Sendable {
    public let pathGuard: PathGuard
    public let runner: CommandRunner

    public init(pathGuard: PathGuard, runner: CommandRunner) {
        self.pathGuard = pathGuard
        self.runner = runner
    }

    public func execute(_ item: CleanItem) -> Result<Void, CleanError> {
        if let reason = item.disabledReason { return .failure(.disabled(reason)) }
        switch item.action {
        case .deletePaths(let urls):
            if let refused = urls.first(where: { !pathGuard.allows($0) }) {
                return .failure(.refusedPath(refused.path))
            }
            var errors: [String] = []
            for url in urls {
                // rm keeps going past unremovable entries and reports them; a partial
                // failure (e.g. an app rewriting its cache meanwhile) must not abort the rest.
                if let result = try? runner.run(["/bin/rm", "-rf", "--", url.path]), result.status == 0 {
                    continue
                } else if let result = try? runner.run(["/bin/test", "-e", url.path]), result.status != 0 {
                    continue  // gone anyway
                }
                errors.append(url.lastPathComponent)
            }
            return errors.isEmpty ? .success(())
                : .failure(.commandFailed("xoá chưa hết (có thể app đang ghi lại): " + errors.joined(separator: ", ")))

        case .eraseSimulator(let udid, let booted):
            if booted, let failure = simctl(["shutdown", udid]) { return .failure(failure) }
            if let failure = simctl(["erase", udid]) { return .failure(failure) }
            return .success(())

        case .deleteRuntime(let identifier):
            if let failure = simctl(["runtime", "delete", identifier]) { return .failure(failure) }
            return .success(())
        }
    }

    private func simctl(_ args: [String]) -> CleanError? {
        do {
            let result = try runner.run(["xcrun", "simctl"] + args)
            return result.status == 0 ? nil : .commandFailed(result.firstErrorLine)
        } catch {
            return .commandFailed("không chạy được xcrun simctl")
        }
    }
}

// MARK: - Free space

public struct VolumeStats: Sendable {
    public var total: Int64
    public var used: Int64
    public var available: Int64
}

/// Same numbers as `df` for the Data volume (where user data, caches and /private/tmp live).
public func volumeStats(path: String = "/System/Volumes/Data") -> VolumeStats {
    var s = statfs()
    guard statfs(path, &s) == 0 else { return VolumeStats(total: 0, used: 0, available: 0) }
    let block = Int64(s.f_bsize)
    return VolumeStats(total: Int64(s.f_blocks) * block,
                       used: (Int64(s.f_blocks) - Int64(s.f_bfree)) * block,
                       available: Int64(s.f_bavail) * block)
}

/// APFS and `simctl runtime delete` free space asynchronously. Poll until two consecutive
/// samples agree within `tolerance`, or `maxWait` passes; return the last sample.
public func waitUntilStable(sample: () -> Int64, sleep: (TimeInterval) -> Void,
                            interval: TimeInterval = 10, maxWait: TimeInterval = 120,
                            tolerance: Int64 = 100_000_000, tick: () -> Void = {}) -> Int64 {
    var previous = sample()
    var waited: TimeInterval = 0
    while waited < maxWait {
        sleep(interval)
        waited += interval
        tick()
        let current = sample()
        if abs(current - previous) <= tolerance { return current }
        previous = current
    }
    return previous
}
