import LaunchDeckCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.filter) {
                Section("Location") {
                    ForEach(AppModel.Filter.allCases) { filter in
                        Label {
                            HStack {
                                Text(filter.rawValue)
                                Spacer()
                                if filter != .crontab {
                                    Text("\(model.counts(for: filter))")
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        } icon: {
                            Image(systemName: icon(for: filter))
                        }
                        .tag(filter)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } content: {
            Group {
                if model.filter == .crontab {
                    Label("Current user’s crontab", systemImage: "calendar.badge.clock")
                } else {
                    JobListView()
                }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: 380)
        } detail: {
            if model.filter == .crontab {
                CrontabView(model: model.crontab)
            } else if let job = model.selectedJob {
                // No .id(job.id) here: that would rebuild JobDetailView's identity on
                // every selection change and reset the Overview/Definition/Logs tab
                // picker back to Overview. Each tab already re-keys its own async
                // work off job.id via .task(id:), so per-job state stays fresh
                // without forcing the whole subtree — and its @State — to reset.
                JobDetailView(job: job)
            } else {
                ContentUnavailableView(
                    "No job selected", systemImage: "gearshape.2",
                    description: Text("Pick a job to inspect its state, logs and definition."))
            }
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
    }

    private func icon(for filter: AppModel.Filter) -> String {
        switch filter {
        case .crontab: return "calendar.badge.clock"
        case .all: return "square.grid.2x2"
        case .userAgents: return "person"
        case .globalAgents: return "person.2"
        case .globalDaemons: return "gearshape"
        case .systemAgents: return "lock"
        case .systemDaemons: return "lock.shield"
        case .problems: return "exclamationmark.triangle"
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if model.isLoading {
                ProgressView().controlSize(.small)
            }
            if let message = model.statusMessage {
                Image(
                    systemName: model.statusIsError
                        ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                .foregroundStyle(model.statusIsError ? .red : .green)
                Text(message)
                    .font(.callout)
                    .lineLimit(2)
                    .textSelection(.enabled)
            } else {
                Text(model.filter == .crontab ? "User crontab" : "\(model.visibleJobs.count) jobs")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
