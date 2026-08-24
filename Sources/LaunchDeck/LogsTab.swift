import LaunchDeckCore
import SwiftUI

struct LogsTab: View {
    let job: Job

    @State private var sources: [LogSource] = []
    @State private var selection: LogSource?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Source", selection: $selection) {
                ForEach(sources) { source in
                    Text(source.title).tag(Optional(source))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()

            if let selection {
                LogTailView(source: selection)
                    .id(selection.id)
            } else {
                ContentUnavailableView(
                    "No log source", systemImage: "text.alignleft",
                    description: Text("This job declares no output paths."))
            }
        }
        .task(id: job.id) { buildSources() }
    }

    private func buildSources() {
        var found: [LogSource] = []
        if let url = job.plistURL, let text = try? String(contentsOf: url, encoding: .utf8),
            case .success(let plist) = PlistValidator.parse(text)
        {
            found = LogSource.fileSources(from: plist)
        }
        // Always offered: when a job fails to spawn its own log file stays empty and the
        // only explanation lives in launchd's unified-log output.
        found.append(.unifiedLog(label: job.label))
        sources = found
        selection = found.first
    }
}

struct LogTailView: View {
    let source: LogSource

    @State private var lines: [LogLine] = []
    @State private var tail: LogTail?
    @State private var follow = true
    @State private var error: String?
    @State private var filter = ""

    /// Bounded so a chatty job cannot grow the view's memory without limit.
    private static let maxLines = 5_000

    private var visible: [LogLine] {
        guard !filter.isEmpty else { return lines }
        return lines.filter { $0.text.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Toggle("Follow", isOn: $follow).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text("\(visible.count) lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Clear") { lines.removeAll() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()

            if let error {
                ContentUnavailableView(
                    "Cannot tail", systemImage: "exclamationmark.triangle",
                    description: Text(error))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(visible) { line in
                                Text(line.text)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: lines.count) { _, _ in
                        guard follow, let last = visible.last else { return }
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .onAppear(perform: start)
        .onDisappear { tail?.stop(); tail = nil }
    }

    private func start() {
        let tail = LogTail(source: source) { line in
            Task { @MainActor in
                lines.append(LogLine(text: line))
                if lines.count > Self.maxLines {
                    lines.removeFirst(lines.count - Self.maxLines)
                }
            }
        }
        do {
            try tail.start()
            self.tail = tail
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let text: String
}
