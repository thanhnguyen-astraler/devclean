import Foundation

/// Last line of defence before anything is removed from disk.
///
/// Paths are compared literally (no symlink resolution, no `standardizingPath`, which
/// strips `/private`). A path is allowed only if it lies strictly inside a root and every
/// directory between the root and the leaf is a real directory, not a symlink. The leaf
/// itself may be a symlink: removing a link never touches its target.
public struct PathGuard: Sendable {
    private let roots: [[String]]

    public init(roots: [URL]) {
        self.roots = roots.compactMap { PathGuard.components($0.path) }
    }

    public func allows(_ url: URL) -> Bool {
        guard let comps = PathGuard.components(url.path) else { return false }
        for root in roots where comps.count > root.count && Array(comps.prefix(root.count)) == root {
            if PathGuard.ancestorsAreRealDirectories(root: root, comps: comps) { return true }
        }
        return false
    }

    /// Absolute path split into components; nil for relative paths or any `.`/`..` component.
    static func components(_ path: String) -> [String]? {
        guard path.hasPrefix("/") else { return nil }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if comps.contains(".") || comps.contains("..") { return nil }
        return comps
    }

    private static func ancestorsAreRealDirectories(root: [String], comps: [String]) -> Bool {
        var current = "/" + root.joined(separator: "/")
        for component in comps[root.count..<(comps.count - 1)] {
            current += "/" + component
            var st = stat()
            guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        }
        return true
    }
}
