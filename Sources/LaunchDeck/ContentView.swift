import LaunchDeckCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                Section {
                    ForEach(SidebarSection.localSections) { section in
                        row(SidebarSelection(host: .local, section: section))
                    }
                } header: {
                    Text("This Mac").eyebrow()
                }
                ForEach(model.hosts) { host in
                    Section {
                        ForEach(SidebarSection.remoteSystemdSections) { section in
                            row(SidebarSelection(host: .remote(alias: host.alias), section: section))
                        }
                    } header: {
                        HStack {
                            Text(host.displayName).eyebrow()
                            HostBadge(state: model.hostStates[.remote(alias: host.alias)])
                        }
                    }
                }
            }
            .themedSurface()
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } content: {
            Group {
                switch model.selection.section {
                case .crontab:
                    Label("Current user’s crontab", systemImage: "calendar.badge.clock")
                case .autostart:
                    BackgroundItemListView(
                        state: model.backgroundItems,
                        isLoading: model.isLoadingBackgroundItems,
                        showsGroupingRecords: $model.showsBTMGroupingRecords,
                        // The list owns no notion of the app's row selection, so the adaptation
                        // happens here rather than by teaching that view a second selection type.
                        selection: Binding(
                            get: {
                                if case .backgroundItem(let uuid) = model.rowSelection {
                                    return uuid
                                }
                                return nil
                            },
                            set: { model.rowSelection = $0.map(RowSelection.backgroundItem) }),
                        onRetry: { Task { await model.refreshBackgroundItems() } },
                        onOpenSettings: { model.openLoginItemsSettings() })
                default:
                    ServiceListView()
                }
            }
            .themedCanvas()
            .navigationSplitViewColumnWidth(min: 320, ideal: 380)
        } detail: {
            Group {
                switch model.selection.section {
                case .crontab:
                    CrontabView(model: model.crontab)
                case .autostart:
                    if let item = model.selectedBackgroundItem {
                        let match = model.matchedJob(for: item)
                        BackgroundItemDetailView(
                            item: item,
                            matchedJobLabel: match?.label,
                            onShowJob: match.map { job in
                                {
                                    model.selection = SidebarSelection(host: .local, section: .all)
                                    model.rowSelection = .service(ServiceRef.launchd(job).id)
                                }
                            })
                    } else {
                        ContentUnavailableView(
                            "No item selected", systemImage: "power",
                            description: Text(
                                "Pick an autostart record to see what macOS registered and who "
                                + "registered it."))
                    }
                default:
                    if case .failed(let failure) = model.hostStates[model.selection.host] {
                        HostStatusView(
                            host: model.selection.host, failure: failure,
                            onRetry: { Task { await model.probeHost(model.selection.host) } })
                    } else if let ref = model.selectedService {
                        // No .id(ref.id) here: that would rebuild the detail view's identity on
                        // every selection change and reset the Overview/Definition/Logs tab
                        // picker back to Overview. Each tab already re-keys its own async
                        // work via .task(id:), so per-service state stays fresh without forcing
                        // the whole subtree — and its @State — to reset.
                        ServiceDetailView(ref: ref)
                    } else {
                        ContentUnavailableView(
                            "No service selected", systemImage: "gearshape.2",
                            description: Text(
                                "Pick a service to inspect its state, logs and definition."))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isLoading)
                .help("Refresh (⌘R)")
            }
        }
        .safeAreaInset(edge: .bottom) { StatusBar() }
        .background(Theme.canvas)
        // Belt and braces. `NSApp.appearance` in the delegate is the authoritative switch, but the
        // SwiftUI environment is what system-drawn controls inside this tree read.
        .preferredColorScheme(.dark)
        .toolbarBackground(Theme.canvas, for: .windowToolbar)
        .toolbarColorScheme(.dark, for: .windowToolbar)
    }

    private func row(_ selection: SidebarSelection) -> some View {
        Label {
            HStack {
                Text(selection.section.displayName)
                Spacer()
                if selection.section.listsServices {
                    // Caption-grade, so `body` (10.13:1) rather than `mute` (6.19:1).
                    Text(model.count(for: selection.section, on: selection.host).display)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.body)
                        .monospacedDigit()
                }
            }
        } icon: {
            Image(systemName: selection.section.icon)
        }
        .tag(selection)
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            if model.isLoading || model.isLoadingBackgroundItems {
                ProgressView().controlSize(.small)
            }
            if let message = model.statusMessage {
                Image(
                    systemName: model.statusIsError
                        ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                // Never emerald. The symbol carries "this went well"; a second green on screen
                // would compete with the one signal this app sells.
                .foregroundStyle(model.statusIsError ? Theme.failure : Theme.success)
                Text(message)
                    .font(Theme.bodySm)
                    .lineLimit(2)
                    .textSelection(.enabled)
            } else {
                Text(summary)
                    .font(Theme.bodySm)
                    .foregroundStyle(Theme.body)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.xs)
        .background(Theme.canvasSoft)
        .overlay(alignment: .top) { HairlineRule() }
    }

    /// A source that was not read says so. Counting its rows would print a number this app has no
    /// evidence for, in the one place a user glances to confirm the app is telling the truth.
    private var summary: String {
        switch model.selection.section {
        case .crontab:
            return "User crontab"
        case .autostart:
            switch model.backgroundItems {
            case .unavailable(let reason): return reason.headline
            case .indexed(let index): return "\(index.snapshot.items.count) autostart items"
            }
        default:
            let count = model.count(for: model.selection.section, on: model.selection.host)
            return count == .unknown ? "Not enumerated" : "\(model.visibleRows.count) services"
        }
    }
}
