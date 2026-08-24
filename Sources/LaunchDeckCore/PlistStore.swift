import Foundation

public enum PlistStoreError: LocalizedError {
    case immutable(URL)
    case notUTF8(URL)
    case writeFailed(String)
    case privilegedWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .immutable(let url):
            return
                "\(url.path(percentEncoded: false)) is under /System/Library, which System "
                + "Integrity Protection makes read-only even for root."
        case .notUTF8(let url):
            return "\(url.lastPathComponent) is not UTF-8 text and cannot be edited as text."
        case .writeFailed(let detail):
            return "Could not write the file: \(detail)"
        case .privilegedWriteFailed(let detail):
            return "The administrator write was refused or failed: \(detail)"
        }
    }
}

/// Reads and writes job definitions as **text**.
///
/// Deliberately not a parse/re-serialise round trip: `PropertyListSerialization` would
/// normalise the format, reorder keys and drop XML comments, rewriting parts of the file the
/// user never touched. The parsed dictionary is used for validation only; the bytes the user
/// sees are the bytes that get written.
public struct PlistStore: Sendable {
    private let launchctl: LaunchctlRunning

    public init(launchctl: LaunchctlRunning) {
        self.launchctl = launchctl
    }

    public func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            // Binary plists are legal; surface them as text via plutil rather than failing.
            return try convertToXML(url)
        }
        return text
    }

    private func convertToXML(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil)
        let xml = try PropertyListSerialization.data(
            fromPropertyList: object, format: .xml, options: 0)
        guard let text = String(data: xml, encoding: .utf8) else {
            throw PlistStoreError.notUTF8(url)
        }
        return text
    }

    /// Writes via temp-file + `replaceItemAt`, so a crash mid-write cannot leave a truncated
    /// job definition that launchd would refuse at next login.
    public func write(_ text: String, to url: URL, tier: PrivilegeTier) async throws {
        guard tier.isEditable else { throw PlistStoreError.immutable(url) }
        guard let data = text.data(using: .utf8) else { throw PlistStoreError.notUTF8(url) }

        if tier == .userWritable {
            try writeDirectly(data, to: url)
        } else {
            try await writePrivileged(data, to: url)
        }
    }

    private func writeDirectly(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let temp = directory.appending(path: ".launchdeck-\(UUID().uuidString).tmp")
        do {
            try data.write(to: temp, options: .atomic)
            // Preserve the original mode; a fresh temp file would otherwise get the umask.
            if let attributes = try? FileManager.default.attributesOfItem(
                atPath: url.path(percentEncoded: false)),
                let mode = attributes[.posixPermissions]
            {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: mode], ofItemAtPath: temp.path(percentEncoded: false))
            }
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw PlistStoreError.writeFailed(error.localizedDescription)
        }
    }

    /// For `/Library`: stage in a user-writable temp file, then move it into place with one
    /// authorization prompt. launchd requires root:wheel 0644 on these.
    private func writePrivileged(_ data: Data, to url: URL) async throws {
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "launchdeck-\(UUID().uuidString).plist")
        do {
            try data.write(to: temp, options: .atomic)
        } catch {
            throw PlistStoreError.writeFailed(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: temp) }

        let source = Subprocess.singleQuote(temp.path(percentEncoded: false))
        let destination = Subprocess.singleQuote(url.path(percentEncoded: false))
        let command =
            "/bin/mv \(source) \(destination) && /usr/sbin/chown root:wheel \(destination) "
            + "&& /bin/chmod 644 \(destination)"
        let script =
            "do shell script \(Subprocess.appleScriptString(command)) with prompt "
            + Subprocess.appleScriptString("LaunchDeck needs to save \(url.lastPathComponent).")
            + " with administrator privileges"
        let result = await Subprocess.run(
            executable: "/usr/bin/osascript", arguments: ["-e", script])
        guard result.succeeded else {
            throw PlistStoreError.privilegedWriteFailed(result.message)
        }
    }
}
