import Foundation

/// Where a stream of log lines comes from.
public enum LogSource: Hashable, Sendable, Identifiable {
    /// A file named by StandardOutPath / StandardErrorPath.
    case file(URL)
    /// launchd's own commentary about the job, from the unified log. This is the only place
    /// "Service could not initialize", "bad ownership/permissions" and spawn failures appear —
    /// they never reach the job's own stdout, because the job never started.
    case unifiedLog(label: String)

    public var id: String {
        switch self {
        case .file(let url): return "file:\(url.path(percentEncoded: false))"
        case .unifiedLog(let label): return "oslog:\(label)"
        }
    }

    public var title: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .unifiedLog: return "launchd (system log)"
        }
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
