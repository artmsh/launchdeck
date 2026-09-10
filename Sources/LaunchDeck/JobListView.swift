import LaunchDeckCore
import SwiftUI

struct ServiceListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.rowSelection) {
            ForEach(model.visibleRows, id: \.id) { summary in
                ServiceRow(summary: summary)
                    .tag(RowSelection.service(summary.id))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Theme.hairline)
            }
        }
        .themedCanvas()
        .searchable(
            text: $model.searchText, placement: .toolbar, prompt: "Name, path or description"
        )
        .overlay { emptyState }
    }

    /// Three different facts, three different words. "No results" is reserved for a source we
    /// actually enumerated: saying it about a host we never reached would be the present-and-empty
    /// sin in the one column the user is looking at.
    @ViewBuilder
    private var emptyState: some View {
        if model.visibleRows.isEmpty {
            if model.count(for: model.selection.section, on: model.selection.host) == .unknown {
                ContentUnavailableView {
                    Label("Not enumerated", systemImage: "questionmark.circle")
                } description: {
                    Text(model.unenumeratedReason(for: model.selection))
                }
            } else if !model.searchText.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else if !model.isLoading {
                ContentUnavailableView(
                    "Nothing in this section", systemImage: "tray",
                    description: Text("This source was read and reported no matching services."))
            }
        }
    }
}

struct ServiceRow: View {
    /// The projection and nothing else. No `switch` over `ServiceRef`, no model lookup: a per-row
    /// backend test is how one backend's vocabulary leaks into every other backend's rows, and a
    /// per-row model lookup is how a ~900-row list gets slow.
    let summary: ServiceSummary

    var body: some View {
        HStack(spacing: Theme.Space.md) {
            HealthBadge(health: summary.health)
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                HStack(spacing: Theme.Space.sm) {
                    Text(summary.displayName)
                        .font(Theme.bodySm)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // Colour cannot say "we do not know", so the word is spelled out — never
                    // behind a hover, and the name truncates before this does.
                    if summary.health.showsLiteralChip {
                        Text("UNKNOWN")
                            .tracking(Theme.eyebrowTracking)
                            .pillTag(tint: Theme.statusColor(summary.health))
                            .layoutPriority(1)
                    }
                }
                HStack(spacing: Theme.Space.sm) {
                    if !summary.subtitle.isEmpty {
                        Text(summary.subtitle).lineLimit(1)
                    }
                    ForEach(summary.badges, id: \.text) { badge in
                        Text(badge.text)
                            .foregroundStyle(badge.tone == .warning ? Theme.warning : Theme.body)
                    }
                    if summary.isReadOnlyDefinition {
                        Image(systemName: "lock.fill")
                    }
                }
                // Caption-grade, so `body` rather than `mute`: 10.13:1 against the canvas.
                .font(Theme.caption)
                .foregroundStyle(Theme.body)
            }
            Spacer()
            if let pid = summary.pid {
                // `verbatim:`, because `Text("\(pid)")` resolves to `LocalizedStringKey` and groups
                // the digits: PID 72962 renders as "72 962". A PID is an identifier, not a quantity,
                // and the detail panes already print it with `String(pid)`.
                Text(verbatim: "\(pid)")
                    .font(Theme.codeSmall.monospacedDigit())
                    .foregroundStyle(Theme.body)
            }
        }
        .padding(.vertical, Theme.Space.xxs)
    }
}

/// The one place a health value becomes a symbol and a tint. Consumed by both the row and the
/// detail header; re-implementing the switch anywhere else is how the two drift apart.
struct HealthBadge: View {
    let health: ServiceHealth

    var body: some View {
        Image(systemName: Theme.symbol(health))
            .foregroundStyle(Theme.statusColor(health))
            .imageScale(.medium)
            .help(health.explanation)
            .accessibilityLabel(health.explanation)
            .frame(width: Theme.badgeWidth)
    }
}
