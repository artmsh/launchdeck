import LaunchDeckCore
import SwiftUI

/// One sidebar row's identity, within a host.
enum SidebarSection: String, Hashable, Identifiable, CaseIterable, Sendable {
    // launchd (local Mac only)
    case all, userAgents, globalAgents, globalDaemons, systemAgents, systemDaemons
    // cross-backend
    case problems
    // whole-pane sections (no service rows)
    case crontab
    case autostart  // macOS Background Task Management — local only
    // systemd (remote hosts only)
    case systemdSystem

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return "All"
        case .userAgents: return "User Agents"
        case .globalAgents: return "Global Agents"
        case .globalDaemons: return "Global Daemons"
        case .systemAgents: return "System Agents"
        case .systemDaemons: return "System Daemons"
        case .problems: return "Needs attention"
        case .crontab: return "User Crontab"
        case .autostart: return "Autostart Items"
        case .systemdSystem: return "systemd services"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .userAgents: return "person"
        case .globalAgents: return "person.2"
        case .globalDaemons: return "gearshape"
        case .systemAgents: return "lock"
        case .systemDaemons: return "lock.shield"
        case .problems: return "exclamationmark.triangle"
        case .crontab: return "calendar.badge.clock"
        case .autostart: return "power"
        case .systemdSystem: return "server.rack"
        }
    }

    /// `.crontab` and `.autostart` list no `ServiceRef` at all, so they never filter services and
    /// never show a service count.
    var listsServices: Bool { self != .crontab && self != .autostart }

    /// The launchd search-path display name this section filters on, or nil.
    var searchPathDisplayName: String? {
        switch self {
        case .userAgents: return "User Agents"
        case .globalAgents: return "Global Agents"
        case .globalDaemons: return "Global Daemons"
        case .systemAgents: return "System Agents"
        case .systemDaemons: return "System Daemons"
        default: return nil
        }
    }

    static let localSections: [SidebarSection] =
        [
            .all, .userAgents, .globalAgents, .globalDaemons, .systemAgents, .systemDaemons,
            .problems, .crontab, .autostart,
        ]
    static let remoteSystemdSections: [SidebarSection] = [.systemdSystem, .problems]
}

/// The sidebar's selection value. Host and section move independently and both survive a refresh.
struct SidebarSelection: Hashable, Identifiable, Sendable {
    let host: HostID
    let section: SidebarSection
    var id: String { "\(host.token)/\(section.rawValue)" }
    static let localDefault = SidebarSelection(host: .local, section: .userAgents)
}

/// The content column's selection value. One type covering every kind of row this app can list.
enum RowSelection: Hashable, Sendable {
    case service(ServiceID)
    /// `BackgroundItem.uuid`.
    case backgroundItem(String)
}
