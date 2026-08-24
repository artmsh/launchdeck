import Foundation

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
    /// launchctl puts its diagnostics on either stream depending on the subcommand.
    public var message: String {
        let combined = (stderr + "\n" + stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        return combined.isEmpty ? "exit \(exitCode)" : combined
    }
}

/// The seam. Every `launchctl` invocation goes through here so the parsers can be tested
/// against captured fixtures instead of the live machine.
public protocol LaunchctlRunning: Sendable {
    func run(_ arguments: [String]) async -> CommandResult
    /// Runs with administrator rights (one authorization prompt per call).
    func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult
}

public struct SystemLaunchctl: LaunchctlRunning {
    private let executable: String

    public init(executable: String = "/bin/launchctl") {
        self.executable = executable
    }

    public func run(_ arguments: [String]) async -> CommandResult {
        await Subprocess.run(executable: executable, arguments: arguments)
    }

    public func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult {
        // `do shell script ... with administrator privileges` is the only route that gets a
        // real authorization dialog without shipping a privileged helper tool.
        let quoted = ([executable] + arguments).map(Subprocess.singleQuote).joined(separator: " ")
        let script =
            "do shell script \(Subprocess.appleScriptString(quoted)) "
            + "with prompt \(Subprocess.appleScriptString(prompt)) with administrator privileges"
        return await Subprocess.run(
            executable: "/usr/bin/osascript", arguments: ["-e", script])
    }
}

public enum Subprocess {
    public static func run(executable: String, arguments: [String]) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: executable)
                process.arguments = arguments
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do {
                    try process.run()
                } catch {
                    continuation.resume(
                        returning: CommandResult(
                            exitCode: -1, stdout: "", stderr: error.localizedDescription))
                    return
                }
                // Read before waitUntilExit: a full pipe buffer deadlocks the child otherwise.
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(
                    returning: CommandResult(
                        exitCode: process.terminationStatus,
                        stdout: String(decoding: outData, as: UTF8.self),
                        stderr: String(decoding: errData, as: UTF8.self)))
            }
        }
    }

    public static func singleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptString(_ s: String) -> String {
        let escaped =
            s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
