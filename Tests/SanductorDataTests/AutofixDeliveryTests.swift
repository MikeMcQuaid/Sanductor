import Foundation
@testable import SanductorData
import Testing

// MARK: - AutofixDeliveryTests

struct AutofixDeliveryTests {
    @Test(arguments: ["fix", "commit", "rebase"])
    func `autofix submits its task to the existing visible pane without launching an agent`(
        task: String,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let runner = ForegroundRunner(known: true)
        let service = world.service(
            herdr: HerdrClient(runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true),
        )
        var attempt = AutofixAttempt(
            id: "attempt",
            sources: task == "rebase" ? [.conflicts] : [.checks],
            head: "head",
            remoteHead: "head",
            localThreadIDs: [],
            branch: "feature",
            worktreePath: world.repository.path,
            sessionName: "agent",
            paneID: "pane",
            threads: [:],
        )
        if task == "rebase" {
            attempt.rebase = AutofixRebase(baseBranch: "main", baseHead: "base")
        }
        try await service.deliverAutofix(attempt, text: "Required CI: test failed\nFailure details")
        if task == "commit" {
            attempt.commitRequestedHead = "head"
            try await service.deliverAutofix(attempt, text: "")
        }
        let commands = await runner.commands
        let sent = try #require(commands.last { $0.contains("prompt") })
        #expect(sent.prefix(4) == ["herdr", "agent", "prompt", "pane"])
        let delivered = try #require(sent.last)
        #expect(delivered.contains("Follow the existing commit practice in this session."))
        #expect(delivered.contains("ask for guidance"))
        #expect(delivered.contains("Do not amend") == false)
        #expect(delivered.contains("Only the requested rebase may rewrite commits") == false)
        #expect(commands.allSatisfy { arguments in
            arguments.contains("snapshot") || arguments.contains("process-info")
                || arguments.contains("prompt")
        })
        let prompt = try #require(commands.first { $0.contains("prompt") }?.last)
        #expect(FileManager.default.fileExists(atPath: world.paths.promptsDirectory + "/autofix-attempt.md") == false)
        #expect(prompt.contains("Required CI: test failed\nFailure details"))
        #expect(prompt.contains("Preserve unrelated uncommitted work"))
        #expect(prompt.contains("start another session or push"))
        if task == "commit" {
            #expect(delivered.contains("commit only the fixes you made"))
            #expect(delivered.contains("already supplied in this conversation"))
            #expect(delivered.contains("start another session or push"))
            #expect(delivered.contains("Sanductor will verify your committed result and keep watching"))
        }
    }

    @Test(arguments: [true, false])
    func `delivery requires a known live foreground process`(known: Bool) async throws {
        let runner = ForegroundRunner(known: known)
        let client = HerdrClient(runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true)
        if known {
            try await client.sendAutofix("Fix feedback", sessionName: "agent", paneID: "pane")
        } else {
            await #expect(throws: (any Error).self) {
                try await client.sendAutofix("Fix feedback", sessionName: "agent", paneID: "pane")
            }
        }
        #expect(await runner.sent == known)
    }
}

// MARK: - ForegroundRunner

private actor ForegroundRunner: ProcessRunner {
    // MARK: Lifecycle

    init(known: Bool) {
        self.known = known
    }

    // MARK: Internal

    let known: Bool
    var sent = false
    var commands: [[String]] = []

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        commands.append(arguments)
        let response: String
        if arguments.contains("snapshot") {
            response = """
            {"result":{"snapshot":{"workspaces":[{"workspace_id":"workspace","label":"agent"}],
            "panes":[{"pane_id":"pane","workspace_id":"workspace","agent":"codex","agent_status":"idle"}]}}}
            """
        } else if arguments.contains("process-info"), known {
            response = """
            {"result":{"process_info":{"shell_pid":1,"foreground_process_group_id":2,
            "foreground_processes":[{"name":"codex"}]}}}
            """
        } else {
            sent = sent || arguments.contains("prompt")
            response = "{}"
        }
        return ProcessResult(status: 0, standardOutput: response, standardError: "")
    }
}
