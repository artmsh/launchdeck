import LaunchDeckCore
import SwiftUI

/// Text-primary editor. The bytes shown are the bytes written — validation reads a parsed
/// copy but never rewrites the user's formatting.
struct DefinitionTab: View {
    @Environment(AppModel.self) private var model
    let job: Job

    @State private var text = ""
    @State private var originalText = ""
    @State private var issues: [ValidationIssue] = []
    @State private var loadError: String?
    @State private var isSaving = false
    @State private var confirmReload = false
    @State private var confirmSaveWithErrors = false
    /// The text does not parse as a plist at all — distinct from "parses but is misconfigured".
    @State private var isMalformed = false

    private var isDirty: Bool { text != originalText }
    private var hasErrors: Bool { issues.contains { $0.severity == .error } }

    var body: some View {
        VSplitView {
            editor
            issuePane
        }
        .task(id: job.id) { load() }
        .onChange(of: text) { _, _ in revalidate() }
        .confirmationDialog(
            "Reload \(job.label) so the change takes effect?",
            isPresented: $confirmReload, titleVisibility: .visible
        ) {
            Button("Save and reload") { Task { await save(thenReload: true) } }
            Button("Save only") { Task { await save(thenReload: false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This job is currently loaded. launchd holds the definition it was "
                + "bootstrapped with and never re-reads the file, so saving alone changes "
                + "nothing until it is unloaded and loaded again.")
        }
        .confirmationDialog(
            "Save with \(issues.filter { $0.severity == .error }.count) unresolved error(s)?",
            isPresented: $confirmSaveWithErrors, titleVisibility: .visible
        ) {
            Button("Save anyway") { afterErrorConfirmation() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The file parses, so it can be written. launchd may still refuse to run the "
                + "job — the errors listed below say why.")
        }
    }

    /// Errors do not block the save. A plist that already had an error before this session
    /// would otherwise be uneditable in the app, and those are the files most in need of a fix.
    /// Only text that fails to parse is refused, because writing it is certainly destructive.
    private func requestSave() {
        if hasErrors {
            confirmSaveWithErrors = true
        } else if job.loadState.isLoaded {
            confirmReload = true
        } else {
            Task { await save(thenReload: false) }
        }
    }

    private func afterErrorConfirmation() {
        if job.loadState.isLoaded {
            confirmReload = true
        } else {
            Task { await save(thenReload: false) }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let url = job.plistURL {
                    Text(url.lastPathComponent).font(.callout.monospaced())
                    Spacer()
                    if isDirty { Text("Edited").font(.caption).foregroundStyle(.orange) }
                    Button("Revert") { text = originalText }
                        .disabled(!isDirty)
                    Button(isSaving ? "Saving…" : "Save") { requestSave() }
                        .keyboardShortcut("s")
                        .disabled(!isDirty || isSaving || isMalformed || !job.tier.isEditable)
                        .help(
                            isMalformed
                                ? "The text does not parse as a plist"
                                : "Save the definition (⌘S)")
                }
            }
            .padding(10)
            Divider()

            if let loadError {
                ContentUnavailableView(
                    "Cannot show the definition", systemImage: "doc.questionmark",
                    description: Text(loadError))
            } else if job.plistURL == nil {
                ContentUnavailableView(
                    "No file to edit", systemImage: "questionmark.folder",
                    description: Text(
                        "This job was submitted programmatically and has no plist on disk."))
            } else {
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .disabled(!job.tier.isEditable)
                    .frame(minHeight: 220)
            }
        }
    }

    private var issuePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Validation").font(.callout.weight(.medium))
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()

            if issues.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("No issues found.")
                }
                .padding(10)
                Spacer()
            } else {
                List(issues) { issue in
                    HStack(alignment: .top, spacing: 8) {
                        Image(
                            systemName: issue.severity == .error
                                ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(issue.severity == .error ? .red : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            if let key = issue.key {
                                Text(key).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Text(issue.message)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(minHeight: 140)
    }

    private var summary: String {
        let errors = issues.filter { $0.severity == .error }.count
        let warnings = issues.count - errors
        if issues.isEmpty { return "clean" }
        return "\(errors) error\(errors == 1 ? "" : "s"), \(warnings) warning\(warnings == 1 ? "" : "s")"
    }

    private func load() {
        guard let url = job.plistURL else {
            text = ""
            originalText = ""
            issues = []
            return
        }
        do {
            let contents = try model.store.read(url)
            text = contents
            originalText = contents
            loadError = nil
            revalidate()
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func revalidate() {
        guard job.plistURL != nil else { return }
        switch PlistValidator.parse(text) {
        case .failure(let issue):
            issues = [issue]
            isMalformed = true
        case .success(let plist):
            isMalformed = false
            let stem = job.plistURL?.deletingPathExtension().lastPathComponent
            issues = PlistValidator.validate(plist, expectedLabel: stem)
                .sorted { $0.severity > $1.severity }
        }
    }

    private func save(thenReload: Bool) async {
        guard let url = job.plistURL else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await model.store.write(text, to: url, tier: job.tier)
            originalText = text
            if thenReload {
                await model.reload(job)
            } else {
                model.report(info: "Saved \(url.lastPathComponent).")
                await model.refresh()
            }
        } catch {
            model.report(error: error.localizedDescription)
        }
    }
}
