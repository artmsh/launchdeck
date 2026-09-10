import Foundation

/// Where a stream of log lines comes from.
public enum LogSource: Hashable, Sendable, Identifiable {
    /// A file named by StandardOutPath / StandardErrorPath.
    case file(URL)
    /// launchd's own commentary about the job, from the unified log. This is the only place
    /// "Service could not initialize", "bad ownership/permissions" and spawn failures appear —
    /// they never reach the job's own stdout, because the job never started.
    case unifiedLog(label: String)
    /// One unit's journal on a remote host. `sshArguments` is the COMPLETE argv after
    /// `/usr/bin/ssh`, built by `SSHArguments.build`, so this case carries no opinion about how
    /// the host is reached; `journalctlPath` is carried because the handshake resolved it and the
    /// Logs tab shows which binary produced the lines.
    case journal(
        host: HostID, scope: SystemdScope, unit: String, journalctlPath: String,
        sshArguments: [String])

    public var id: String {
        switch self {
        case .file(let url): return "file:\(url.path(percentEncoded: false))"
        case .unifiedLog(let label): return "oslog:\(label)"
        case .journal(let host, let scope, let unit, _, _):
            return "journal:\(host.token):\(scope.identifier):\(unit)"
        }
    }

    public var title: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .unifiedLog: return "launchd (system log)"
        case .journal(_, _, let unit, _, _): return "journal (\(unit))"
        }
    }

    /// journalctl's own commentary, which it interleaves with log lines: `-- No entries --`,
    /// `-- Journal begins at … --`, `-- Boot <id> --`, `-- Reboot --`. It is not content the unit
    /// wrote, so the Logs tab renders it as the tool speaking rather than as a log line.
    public static func isJournalMetaLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // A journal line always starts with its timestamp, so the `--` opener is unambiguous.
        // `--- something ---` is a capture-script separator, not journalctl, and is not matched.
        guard trimmed.hasPrefix("-- ") else { return false }
        return trimmed.hasSuffix(" --") || trimmed.hasPrefix("-- Journal begins at")
            || trimmed.hasPrefix("-- Logs begin at")
    }

    /// The declared log files for a job, deduplicated — stdout and stderr very often point at
    /// the same file, and tailing it twice would double every line.
    public static func fileSources(from plist: [String: Any]) -> [LogSource] {
        var seen: Set<String> = []
        var sources: [LogSource] = []
        for key in ["StandardOutPath", "StandardErrorPath"] {
            guard let path = plist[key] as? String, !path.isEmpty, seen.insert(path).inserted
            else { continue }
            sources.append(.file(URL(filePath: path)))
        }
        return sources
    }

    var command: (executable: String, arguments: [String]) {
        switch self {
        case .file(let url):
            // -F, not -f: the file often does not exist yet (launchd creates it on first
            // write) and gets rotated underneath us. -f would silently stream nothing.
            return ("/usr/bin/tail", ["-n", "200", "-F", url.path(percentEncoded: false)])
        case .unifiedLog(let label):
            return (
                "/usr/bin/log",
                [
                    "stream", "--style", "compact", "--level", "info",
                    "--predicate",
                    "(subsystem == \"com.apple.xpc.launchd\" OR process == \"launchd\") "
                        + "AND eventMessage CONTAINS \"\(label)\"",
                ]
            )
        case .journal(_, _, _, _, let sshArguments):
            // `.journal` is only ever built for a remote host — there is no systemd on this Mac —
            // and `sshArguments` already carries the options, the alias and the remote command.
            return ("/usr/bin/ssh", sshArguments)
        }
    }
}

/// A live tail. Streams lines until cancelled; cancelling terminates the child process.
public final class LogTail: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()
    private let onLine: @Sendable (String) -> Void
    private var buffer = Data()
    private let lock = NSLock()

    public init(source: LogSource, onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
        let (executable, arguments) = source.command
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
    }

    public func start() throws {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            self.emitLines(from: chunk)
        }
        try process.run()
    }

    /// Splits on newlines across chunk boundaries — a read can land mid-line, and emitting
    /// the fragment would corrupt the display.
    private func emitLines(from chunk: Data) {
        let lines: [String] = lock.withLock {
            buffer.append(chunk)
            var complete: [String] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                complete.append(String(decoding: lineData, as: UTF8.self))
            }
            return complete
        }
        for line in lines { onLine(line) }
    }

    public func stop() {
        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    deinit { stop() }
}
