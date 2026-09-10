import LaunchDeckCore
import SwiftUI

/// The confirmation gate for systemd control operations, in the shape of the Apple-owned gate
/// `JobDetailView` already uses.
///
/// Only the operations that can take something away are gated. `start`, `enableUnit` and
/// `enableNow` add capability and are never blocked behind a dialog: a gate on a harmless action
/// is how users learn to dismiss gates without reading them.
enum SystemdGuard {
    static func requiresConfirmation(_ operation: SystemdOperation, risk: SystemdRisk) -> Bool {
        guard risk != .routine else { return false }
        switch operation {
        case .stop, .restart, .disableNow, .disableUnit: return true
        case .start, .enableUnit, .enableNow: return false
        }
    }

    static func title(for operation: SystemdOperation, unit: SystemdUnit) -> String {
        switch operation {
        case .stop: return "Stop \(unit.name)?"
        case .restart: return "Restart \(unit.name)?"
        case .disableNow: return "Disable and stop \(unit.name)?"
        case .disableUnit: return "Disable \(unit.name) at boot?"
        case .start, .enableUnit, .enableNow: return "\(operation.verb) \(unit.name)?"
        }
    }

    static func confirmLabel(for operation: SystemdOperation) -> String {
        switch operation {
        case .stop: return "Stop"
        case .restart: return "Restart"
        case .disableNow: return "Disable and stop"
        case .disableUnit: return "Disable"
        case .start: return "Start"
        case .enableUnit, .enableNow: return "Enable"
        }
    }

    /// The lockout sentence is a CONDITIONAL, not an assertion. `transportUnitNames` proves which
    /// unit *names* exist on the host, not which one carries this particular connection, so the
    /// copy says "if" and lets the user decide.
    static func message(for operation: SystemdOperation, unit: SystemdUnit, risk: SystemdRisk)
        -> String
    {
        switch risk {
        case .lockoutRisk:
            return "LaunchDeck reaches \(unit.host.description) over SSH. If \(unit.name) provides "
                + "that access, \(consequence(for: operation)) and you may not be able to reconnect."
        case .vendorOwned:
            let path = unit.detail?.fragmentPath ?? "a vendor directory"
            return "This unit is shipped by the operating system (\(path)). Changing it can break "
                + "boot, login or networking on \(unit.host.description), and a package upgrade may "
                + "put it back. Only continue if you know what this unit does."
        case .routine:
            return "Only continue if you know what this unit does."
        }
    }

    private static func consequence(for operation: SystemdOperation) -> String {
        switch operation {
        case .stop, .disableNow: return "stopping it ends this connection"
        case .restart: return "restarting it drops this connection"
        case .disableUnit: return "disabling it ends that access at the next boot"
        case .start, .enableUnit, .enableNow: return "this changes that access"
        }
    }
}

extension View {
    /// One dialog for every gated operation. `pending` is the operation awaiting confirmation;
    /// setting it is what opens the sheet, so the button handlers stay one line each.
    func systemdConfirmation(
        pending: Binding<SystemdOperation?>,
        unit: SystemdUnit,
        risk: SystemdRisk,
        confirm: @escaping (SystemdOperation) -> Void
    ) -> some View {
        confirmationDialog(
            pending.wrappedValue.map { SystemdGuard.title(for: $0, unit: unit) } ?? "",
            isPresented: Binding(
                get: { pending.wrappedValue != nil },
                set: { if !$0 { pending.wrappedValue = nil } }),
            titleVisibility: .visible
        ) {
            if let operation = pending.wrappedValue {
                Button(SystemdGuard.confirmLabel(for: operation), role: .destructive) {
                    confirm(operation)
                    pending.wrappedValue = nil
                }
            }
            Button("Cancel", role: .cancel) { pending.wrappedValue = nil }
        } message: {
            if let operation = pending.wrappedValue {
                Text(SystemdGuard.message(for: operation, unit: unit, risk: risk))
            }
        }
    }
}
