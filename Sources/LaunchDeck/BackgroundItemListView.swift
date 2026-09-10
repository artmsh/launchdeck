import LaunchDeckCore
import SwiftUI

/// The Background Task Management records, as `sfltool dumpbtm` reports them.
///
/// Model-free on purpose: it is handed a state and two bindings, so the whole pane can be
/// rendered from a fixture and its unavailable arm is not reachable only through a live
/// `sfltool` run.
struct BackgroundItemListView: View {
    let state: BackgroundItemState
    let isLoading: Bool
    @Binding var showsGroupingRecords: Bool
    /// `BackgroundItem.uuid`. A plain string rather than the app's row-selection type, because
    /// this list is the only place those rows exist.
    @Binding var selection: String?
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        switch state {
        case .unavailable(let reason):
            unavailable(reason)
        case .indexed(let index):
            records(index.snapshot)
        }
    }

    // MARK: - Records

    private func records(_ snapshot: BTMSnapshot) -> some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(Array(snapshot.sections.enumerated()), id: \.offset) { _, section in
                    let items = visibleItems(section)
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in
                                BackgroundItemRow(item: item)
                                    .tag(item.uuid)
                                    .listRowBackground(Color.clear)
                            }
                        } header: {
                            Text(header(for: section)).eyebrow()
                        }
                    }
                }
            }
            .themedCanvas()
            .overlay {
                // Says what is hidden and why, rather than letting an empty list imply the dump
                // was empty. The dump was read; the rows are filtered.
                if snapshot.sections.allSatisfy({ visibleItems($0).isEmpty }) {
                    ContentUnavailableView(
                        "Only grouping records in this dump", systemImage: "person.crop.circle",
                        description: Text(
                            "Every record `sfltool` reported is a `developer` grouping row. "
                            + "Turn on Show grouping records to list them."))
                }
            }
            HairlineRule()
            HStack {
                // Off by default: every grouping record in the capture carries a `disabled`
                // disposition that is not a user setting, so showing them by default would
                // put 13 false "off" rows in front of the real ones.
                Toggle("Show grouping records", isOn: $showsGroupingRecords)
                    .toggleStyle(.checkbox)
                    .help(
                        "`developer` records group an app's items under its signing identity. "
                        + "They are not startup items and their disposition is not a switch.")
                Spacer()
                Button("Open Login Items & Extensions", action: onOpenSettings)
                    .buttonStyle(QuietButtonStyle())
            }
            .font(Theme.caption)
            .foregroundStyle(Theme.body)
            .padding(Theme.Space.sm)
            .background(Theme.canvasSoft)
        }
    }

    private func visibleItems(_ section: BackgroundItemSection) -> [BackgroundItem] {
        showsGroupingRecords
            ? section.items
            : section.items.filter { $0.kind != .developer }
    }

    /// The raw token is kept when the UID did not parse — `-2` never fits `uid_t`, and a
    /// section we cannot fully name still lists its records.
    private func header(for section: BackgroundItemSection) -> String {
        if section.uidRaw == "-2" { return "UID -2 (system)" }
        guard let uid = section.uid else { return "UID \(section.uidRaw)" }
        if uid == 0 { return "UID 0 (root)" }
        if uid == getuid() { return "UID \(uid) (you)" }
        return "UID \(uid)"
    }

    // MARK: - Unavailable

    private func unavailable(_ reason: BTMUnavailableReason) -> some View {
        ContentUnavailableView {
            Label(
                isLoading ? "Reading autostart items" : "Autostart items unknown",
                systemImage: isLoading ? "hourglass" : "questionmark.circle")
        } description: {
            VStack(spacing: Theme.Space.md) {
                // A load in flight is not a verdict: the pane must not say "unknown" while the
                // 20s deadline is still running.
                if isLoading {
                    ProgressView()
                    Text("Running `sfltool dumpbtm`. It has up to 20 seconds to answer.")
                } else {
                    Text(reason.headline)
                    if let detail = reason.detail {
                        Text(detail).codeChip()
                    }
                }
                Text(
                    "LaunchDeck reads these with `sfltool dumpbtm`, which on some Macs needs "
                    + "Full Disk Access for the app you launched it from, and on others needs "
                    + "to run as root. Everything else in LaunchDeck is unaffected. You can "
                    + "see the same list in System Settings › General › Login Items & "
                    + "Extensions.")
            }
        } actions: {
            HStack {
                Button("Try again", action: onRetry)
                    .disabled(isLoading)
                    .buttonStyle(OutlineButtonStyle())
                Button("Open Login Items & Extensions", action: onOpenSettings)
                    .buttonStyle(OutlineButtonStyle())
            }
        }
    }
}

struct BackgroundItemRow: View {
    let item: BackgroundItem

    var body: some View {
        HStack(spacing: Theme.Space.md) {
            Image(systemName: glyph)
                .foregroundStyle(Theme.body)
                .imageScale(.medium)
                .frame(width: Theme.badgeWidth)
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Text(item.name ?? item.strippedLabel ?? item.identifier)
                    .font(Theme.bodySm)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: Theme.Space.sm) {
                    Text(item.kind.displayName)
                    if let developer = item.developerName {
                        Text(developer).lineLimit(1)
                    }
                }
                .font(Theme.caption)
                .foregroundStyle(Theme.body)
            }
            Spacer()
            disposition
        }
        .padding(.vertical, Theme.Space.xxs)
    }

    /// Only what disagrees with the boring default is drawn, the same rule `JobRow` uses for
    /// `override: disabled`. A grouping record's `disabled` is not a user setting, so it is
    /// never rendered as a state word.
    @ViewBuilder
    private var disposition: some View {
        if item.kind == .developer {
            Text("—").font(Theme.caption).foregroundStyle(Theme.body)
        } else {
            switch item.disposition {
            case .disabled:
                Text("Disabled").font(Theme.caption).foregroundStyle(Theme.warning)
            case .unrecognized:
                // The honest-unknown colour, the loudest on the palette — this is a word
                // `sfltool` printed that we have no case for, not a quiet default.
                Text("Unknown")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.statusColor(.unknown))
            case .enabled:
                EmptyView()
            }
        }
    }

    private var glyph: String {
        switch item.kind {
        case .loginItem: return "person.badge.clock"
        case .app: return "app.badge"
        case .agent, .daemon, .legacyAgent, .legacyDaemon: return "gearshape"
        case .spotlight: return "magnifyingglass"
        case .quicklook: return "eye"
        case .dockTile: return "dock.rectangle"
        case .developer: return "person.crop.circle"
        case .other: return "questionmark.square.dashed"
        }
    }
}
