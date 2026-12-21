import Foundation

public enum Safety: Sendable {
    /// Rebuildable cache: deleting only costs a slower next build / re-download.
    case safe
    /// Loses state or needs time to regenerate (simulator data, runtimes, DeviceSupport).
    case caution
}

public enum ItemGroup: Int, CaseIterable, Sendable {
    case claudeScratch, agentDD, buildCache, toolCache, custom, simulator, runtime, deviceSupport

    public var title: String {
        switch self {
        case .claudeScratch: return "SCRATCHPAD CLAUDE"
        case .agentDD: return "AGENT-DD"
        case .buildCache: return "CACHE BUILD XCODE"
        case .toolCache: return "CACHE CÔNG CỤ & APP"
        case .custom: return "TUỲ CHỈNH"
        case .simulator: return "SIMULATOR"
        case .runtime: return "RUNTIME iOS"
        case .deviceSupport: return "iOS DEVICESUPPORT"
        }
    }

    /// One-line reminder of what deleting this group costs.
    public var hint: String {
        switch self {
        case .claudeScratch: return "DerivedData agent tạo trong /private/tmp"
        case .agentDD: return "DerivedData cố định của agent"
        case .buildCache: return "lần build sau chậm hơn"
        case .toolCache: return "tự tải / tạo lại"
        case .custom: return "~/.config/devclean/paths"
        case .simulator: return "erase: mất app & dữ liệu test"
        case .runtime: return "phải tải lại nếu cần"
        case .deviceSupport: return "Xcode tạo lại khi cắm máy"
        }
    }

    public var safety: Safety {
        switch self {
        case .simulator, .runtime, .deviceSupport: return .caution
        default: return .safe
        }
    }
}

public enum ItemAction: Equatable, Sendable {
    case deletePaths([URL])
    case eraseSimulator(udid: String, booted: Bool)
    case deleteRuntime(identifier: String)
}

public struct CleanItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var group: ItemGroup
    public var title: String
    public var note: String?
    public var sizeBytes: Int64
    public var action: ItemAction
    /// Non-nil means the item is shown but cannot be selected.
    public var disabledReason: String?
    /// Selectable one by one, but skipped by the "select all safe" shortcut (recently used).
    public var excludedFromBulk = false

    public init(id: String, group: ItemGroup, title: String, note: String? = nil,
                sizeBytes: Int64 = 0, action: ItemAction, disabledReason: String? = nil) {
        self.id = id
        self.group = group
        self.title = title
        self.note = note
        self.sizeBytes = sizeBytes
        self.action = action
        self.disabledReason = disabledReason
    }
}

/// Decimal units like Finder: 1 GB = 1_000_000_000 bytes.
public func formatBytes(_ bytes: Int64) -> String {
    let value = Double(bytes)
    if value >= 1e12 { return String(format: "%.1f", value / 1e12) + " TB" }
    if value >= 1e9 { return String(format: "%.1f", value / 1e9) + " GB" }
    if value >= 1e6 { return String(format: "%.0f", value / 1e6) + " MB" }
    if value >= 1e3 { return String(format: "%.0f", value / 1e3) + " KB" }
    return "\(bytes) B"
}
