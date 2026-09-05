import Foundation
import Testing
@testable import LaunchDeckCore

private actor FakeCrontab: CrontabRunning {
    var results: [CommandResult]
    var calls: [[String]] = []
    var installed: String?
    var stagedPath: String?

    init(_ results: [CommandResult]) { self.results = results }

    func run(_ arguments: [String]) async -> CommandResult {
        calls.append(arguments)
        if arguments != ["-l"], let path = arguments.first {
            installed = try? String(contentsOfFile: path, encoding: .utf8)
            stagedPath = path
        }
        return results.removeFirst()
    }
}

private func result(_ text: String = "", error: String = "", code: Int32 = 0) -> CommandResult {
    CommandResult(exitCode: code, stdout: text, stderr: error)
}

@Test func crontabPreservesDefinition() async throws {
    let text = "# daily job\nPATH=/usr/bin:/bin\n@daily echo 'hello%world'\n"
    let store = CrontabStore(runner: FakeCrontab([result(text)]))
    #expect(try await store.load() == CrontabSnapshot(text: text, exists: true))
}

@Test func missingCrontabIsEditable() async throws {
    let store = CrontabStore(runner: FakeCrontab([
        result(error: "crontab: no crontab for \(NSUserName())\n", code: 1)
    ]))
    #expect(try await store.load() == CrontabSnapshot(text: "", exists: false))
}

@Test func crontabReadFailureIsNotEmpty() async {
    let store = CrontabStore(runner: FakeCrontab([result(error: "Operation not permitted", code: 1)]))
    await #expect(throws: CrontabError.self) { try await store.load() }
}

@Test func crontabSaveStagesLiteralTextAndCleansUp() async throws {
    let runner = FakeCrontab([result("# original\n"), result()])
    let store = CrontabStore(runner: runner)
    let text = "# preserved\n* * * * * echo '$(touch /tmp/never)'"
    let saved = try await store.save(text, replacing: .init(text: "# original\n", exists: true))
    #expect(saved.text == text + "\n")
    #expect(await runner.installed == text + "\n")
    let path = try #require(await runner.stagedPath)
    #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func crontabConflictPreventsInstall() async {
    let runner = FakeCrontab([result("# external change\n")])
    let store = CrontabStore(runner: runner)
    await #expect(throws: CrontabError.self) {
        try await store.save("# edit", replacing: .init(text: "", exists: true))
    }
    #expect(await runner.calls == [["-l"]])
}

@Test func crontabValidationFailureCleansUp() async throws {
    let runner = FakeCrontab([result(), result(error: "bad minute", code: 1)])
    let store = CrontabStore(runner: runner)
    await #expect(throws: CrontabError.self) {
        try await store.save("invalid", replacing: .init(text: "", exists: true))
    }
    let path = try #require(await runner.stagedPath)
    #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func crontabCanBeCreatedOrCleared() async throws {
    let runner = FakeCrontab([
        result(error: "crontab: no crontab for \(NSUserName())\n", code: 1), result(),
        result("@reboot /usr/bin/true\n"), result()
    ])
    let store = CrontabStore(runner: runner)
    let created = try await store.save("@reboot /usr/bin/true\n", replacing: .init(text: "", exists: false))
    #expect(created.exists)
    let cleared = try await store.save("", replacing: created)
    #expect(cleared.text.isEmpty)
    #expect(await runner.installed == "")
}
