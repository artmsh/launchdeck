import LaunchDeckCore
import SwiftUI

struct JobListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(model.visibleJobs, selection: $model.selectedJobID) { job in
            JobRow(job: job).tag(job.id)
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Label or path")
        .overlay {
            if model.visibleJobs.isEmpty && !model.isLoading {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }
}

struct JobRow: View {
    @Environment(AppModel.self) private var model
    let job: Job

    var body: some View {
        HStack(spacing: 10) {
            HealthBadge(health: job.health)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(model.directoryName(job))
                    // Shown only when it disagrees with the load state, which is the
                    // combination that confuses people.
                    if job.overrideState == .disabled && job.loadState.isLoaded {
                        Text("override: disabled").foregroundStyle(.orange)
                    }
                    if job.tier == .immutable && job.existsOnDisk {
                        Image(systemName: "lock.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if case .loaded(let pid, _) = job.loadState, let pid {
                Text("\(pid)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct HealthBadge: View {
    let health: JobHealth

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .imageScale(.medium)
            .help(health.label)
            .frame(width: 18)
    }

    private var symbol: String {
        switch health {
        case .running: return "play.circle.fill"
        case .loadedIdle: return "pause.circle.fill"
        case .notLoaded: return "circle.dashed"
        case .notLoadedDisabled: return "xmark.circle.fill"
        case .orphanedDefinition: return "questionmark.circle"
        case .unknown: return "circle.dotted"
        }
    }

    private var tint: Color {
        switch health {
        case .running: return .green
        case .loadedIdle: return .blue
        case .notLoaded: return .orange
        case .notLoadedDisabled: return .red
        case .orphanedDefinition, .unknown: return .secondary
        }
    }
}
