import LaunchDeckCore
import Observation
import SwiftUI

@MainActor
@Observable
final class CrontabModel {
    var text = ""
    private(set) var snapshot: CrontabSnapshot?
    private(set) var isBusy = false
    var message: String?
    var isError = false
    private let store = CrontabStore()

    var isDirty: Bool { snapshot.map { text != $0.text } ?? false }

    func load() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let loaded = try await store.load()
            snapshot = loaded
            text = loaded.text
            message = loaded.exists ? nil : "No crontab yet. Add a schedule below and save to create one."
            isError = false
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    func save() async {
        guard !isBusy, let snapshot else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let saved = try await store.save(text, replacing: snapshot)
            self.snapshot = saved
            text = saved.text
            message = "Crontab saved. Cron will use the updated schedule."
            isError = false
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }
}

struct CrontabView: View {
    @Bindable var model: CrontabModel
    @State private var confirmReload = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("User Crontab").font(.title2)
                if model.isDirty { Text("Edited").foregroundStyle(.secondary) }
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Reload") {
                    if model.isDirty { confirmReload = true }
                    else { Task { await model.load() } }
                }
                .disabled(model.isBusy)
                Button("Save") { Task { await model.save() } }
                    .disabled(model.isBusy || !model.isDirty)
            }
            Text("Current user’s schedule. Use # to comment out a job. Saving applies changes immediately.")
                .foregroundStyle(.secondary)
            Text("minute  hour  day-of-month  month  day-of-week  command\nExample: 0 9 * * 1-5 /path/to/script")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            if let message = model.message {
                Text(message)
                    .foregroundStyle(model.isError ? .red : .secondary)
                    .textSelection(.enabled)
            }
            TextEditor(text: $model.text)
                .font(.system(.body, design: .monospaced))
                .disabled(model.isBusy || model.snapshot == nil)
                .accessibilityLabel("Crontab definition")
            Text("Cron does not expose per-job running state or log paths. This editor manages your user crontab only.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .task { if model.snapshot == nil { await model.load() } }
        .confirmationDialog("Discard unsaved crontab edits?", isPresented: $confirmReload) {
            Button("Discard and reload", role: .destructive) { Task { await model.load() } }
        }
    }
}
