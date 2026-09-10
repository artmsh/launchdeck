import Foundation

/// A launchd service domain. Directory does *not* determine domain: both
/// `~/Library/LaunchAgents` and `/System/Library/LaunchAgents` resolve to `gui/<uid>`.
public enum ServiceDomain: Hashable, Sendable {
    case gui(uid: uid_t)
    case system

    /// The `<domain>` half of a `launchctl` service target.
    public var target: String {
        switch self {
        case .gui(let uid): return "gui/\(uid)"
        case .system: return "system"
        }
    }

    /// A fully qualified service target. Always pass these explicitly — an implicit
    /// target resolves against the caller's domain and silently hits the wrong job.
    public func serviceTarget(label: String) -> String {
        "\(target)/\(label)"
    }
}

/// What we are allowed to do to a job's plist on disk.
public enum PrivilegeTier: Int, Comparable, Sendable {
    /// Under `~/Library` — plain file writes.
    case userWritable = 0
    /// Under `/Library` — needs an administrator authorization per write.
    case rootWritable = 1
    /// Under `/System/Library` — SIP blocks edits even as root. Read-only, always.
    case immutable = 2

    public static func < (a: PrivilegeTier, b: PrivilegeTier) -> Bool {
        a.rawValue < b.rawValue
    }

    public var isEditable: Bool { self != .immutable }
}

/// One of the directories launchd scans for job definitions.
public struct SearchPath: Hashable, Sendable {
    public let url: URL
    public let tier: PrivilegeTier
    /// `true` for LaunchDaemons (→ `system`), `false` for LaunchAgents (→ `gui/<uid>`).
    public let isDaemon: Bool
    public let displayName: String

    public init(url: URL, tier: PrivilegeTier, isDaemon: Bool, displayName: String) {
        self.url = url
        self.tier = tier
        self.isDaemon = isDaemon
        self.displayName = displayName
    }

    public func domain(uid: uid_t) -> ServiceDomain {
        isDaemon ? .system : .gui(uid: uid)
    }

    /// Path as a comparable string. `URL` equality is the wrong tool here: `deletingLast`
    /// `PathComponent()` yields a trailing slash that a directory URL built from a string
    /// does not have, so two URLs naming the same directory compare unequal.
    var comparablePath: String {
        Self.comparablePath(url)
    }

    public static func comparablePath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Which search path a plist belongs to, or nil when it lives somewhere unscanned.
    public static func displayName(forPlistAt url: URL, in searchPaths: [SearchPath]) -> String? {
        let parent = comparablePath(url.deletingLastPathComponent())
        return searchPaths.first { $0.comparablePath == parent }?.displayName
    }

    /// The five directories launchd actually reads, in the order we want them listed.
    public static func standard(home: URL) -> [SearchPath] {
        [
            SearchPath(
                url: home.appending(path: "Library/LaunchAgents"),
                tier: .userWritable, isDaemon: false, displayName: "User Agents"),
            SearchPath(
                url: URL(filePath: "/Library/LaunchAgents"),
                tier: .rootWritable, isDaemon: false, displayName: "Global Agents"),
            SearchPath(
                url: URL(filePath: "/Library/LaunchDaemons"),
                tier: .rootWritable, isDaemon: true, displayName: "Global Daemons"),
            SearchPath(
                url: URL(filePath: "/System/Library/LaunchAgents"),
                tier: .immutable, isDaemon: false, displayName: "System Agents"),
            SearchPath(
                url: URL(filePath: "/System/Library/LaunchDaemons"),
                tier: .immutable, isDaemon: true, displayName: "System Daemons"),
        ]
    }
}
