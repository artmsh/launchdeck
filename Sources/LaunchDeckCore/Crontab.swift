import Foundation

public struct CrontabSnapshot: Equatable, Sendable {
    public let text: String
    public let exists: Bool

    public init(text: String, exists: Bool) {
        self.text = text
        self.exists = exists
    }
}

public protocol CrontabRunning: Sendable {
    func run(_ arguments: [String]) async -> CommandResult
}

public struct SystemCrontab: CrontabRunning {
    public init() {}

    public func run(_ arguments: [String]) async -> CommandResult {
        await Subprocess.run(executable: "/usr/bin/crontab", arguments: arguments)
    }
}

public enum CrontabError: LocalizedError {
    case command(String)
    case changed

    public var errorDescription: String? {
        switch self {
        case .command(let message): return message
        case .changed:
            return "The crontab changed outside LaunchDeck. Copy your edits, then reload before saving."
        }
    }
}

/// Uses the supported crontab interface; never edits cron's spool files.
public struct CrontabStore: Sendable {
    private let runner: any CrontabRunning

    public init(runner: any CrontabRunning = SystemCrontab()) {
        self.runner = runner
    }

    public func load() async throws -> CrontabSnapshot {
        let result = await runner.run(["-l"])
        if result.succeeded { return CrontabSnapshot(text: result.stdout, exists: true) }
        if result.exitCode == 1,
           result.stdout.isEmpty,
           result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            == "crontab: no crontab for \(NSUserName())" {
            return CrontabSnapshot(text: "", exists: false)
        }
        throw CrontabError.command(result.message)
    }

    /// Optimistic conflict check. crontab offers no atomic compare-and-swap operation.
    public func save(_ text: String, replacing original: CrontabSnapshot) async throws -> CrontabSnapshot {
        guard try await load() == original else { throw CrontabError.changed }
        let normalized = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaunchDeck-crontab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("crontab")
        try Data(normalized.utf8).write(to: file)
        let result = await runner.run([file.path])
        guard result.succeeded else { throw CrontabError.command(result.message) }
        return CrontabSnapshot(text: normalized, exists: true)
    }
}
