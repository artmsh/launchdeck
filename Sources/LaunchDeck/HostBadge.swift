import LaunchDeckCore
import SwiftUI

/// The three-state sidebar indicator. `nil` — never probed — draws the same as `.failed`, because
/// "we have not asked" and "we asked and could not tell" are both *not known*, and neither may
/// look like a host that answered.
struct HostBadge: View {
    let state: HostState?

    var body: some View {
        switch state {
        case .ready:
            Image(systemName: "circle.fill")
                .font(Theme.caption)
                // Ink, not emerald: the brand accent belongs to a running service and to nothing
                // else, and this dot sits two columns away from a list full of them.
                .foregroundStyle(Theme.ink)
                .help("Connected")
                .accessibilityLabel("Connected")
        case .probing:
            ProgressView()
                .controlSize(.mini)
                .help("Checking the connection…")
                .accessibilityLabel("Checking the connection")
        case .failed(let failure):
            Image(systemName: "questionmark.circle")
                .foregroundStyle(Theme.statusColor(.unknown))
                .help(failure.description)
                .accessibilityLabel(failure.description)
        case nil:
            Image(systemName: "questionmark.circle")
                .foregroundStyle(Theme.statusColor(.unknown))
                .help("Not contacted yet")
                .accessibilityLabel("Not contacted yet")
        }
    }
}
