import LaunchDeckCore
import SwiftUI

/// The seam between the two backends' detail panes, and the only place the model is injected into
/// `SystemdDetailView` — that view stays model-free so it can be rendered from a fixture.
struct ServiceDetailView: View {
    @Environment(AppModel.self) private var model
    let ref: ServiceRef

    var body: some View {
        switch ref {
        case .launchd(let job):
            JobDetailView(job: job)
        case .systemd(let unit):
            SystemdDetailView(
                unit: unit,
                risk: unit.risk(transportUnitNames: model.transportUnitNames(for: unit.host)),
                elevation: model.escalation(for: unit.host),
                logSource: model.journalSource(for: unit),
                definition: { await model.definition(for: unit) },
                perform: { operation in Task { await model.perform(operation, on: unit) } })
        }
    }
}
