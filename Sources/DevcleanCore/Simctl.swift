import Foundation

public struct SimDevice: Decodable, Equatable, Sendable {
    public var udid: String
    public var name: String
    public var state: String
    public var dataPathSize: Int64?
    public var isAvailable: Bool?
}

public struct SimRuntimeImage: Decodable, Equatable, Sendable {
    public var identifier: String
    public var version: String?
    public var build: String?
    public var runtimeIdentifier: String?
    public var state: String?
    public var sizeBytes: Int64?
    public var deletable: Bool?
}

/// `xcrun simctl list -j devices` → devices keyed by runtimeIdentifier.
public func decodeDevices(_ data: Data) throws -> [String: [SimDevice]] {
    struct Wrapper: Decodable { let devices: [String: [SimDevice]] }
    return try JSONDecoder().decode(Wrapper.self, from: data).devices
}

/// `xcrun simctl runtime list -j` → disk images (top level keyed by image UUID).
public func decodeRuntimes(_ data: Data) throws -> [SimRuntimeImage] {
    try JSONDecoder().decode([String: SimRuntimeImage].self, from: data)
        .values
        .sorted { $0.identifier < $1.identifier }
}

/// Devices bound to a runtime, joined on runtimeIdentifier (never on the printed name).
public func boundDeviceCount(runtimeIdentifier: String, devices: [String: [SimDevice]]) -> Int {
    devices[runtimeIdentifier]?.count ?? 0
}

/// `com.apple.CoreSimulator.SimRuntime.iOS-27-1` → `iOS 27.1`.
public func runtimeShortName(_ runtimeIdentifier: String) -> String {
    let last = runtimeIdentifier.split(separator: ".").last.map(String.init) ?? runtimeIdentifier
    let parts = last.split(separator: "-").map(String.init)
    guard let platform = parts.first, parts.count > 1 else { return last }
    return platform + " " + parts.dropFirst().joined(separator: ".")
}
