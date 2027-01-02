@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - SessionServiceStartupTests

struct SessionServiceStartupTests {
    @Test(arguments: ["replacement", nil])
    func `a refused resume remembers the successful fallback`(fallback: String?) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let worktree = await world.service.mainCheckout(of: world.repository, baseRef: nil)
        let name = SessionName.make(repository: worktree.repositoryName, branch: worktree.branch, agent: .codexCLI)
        let runner = StartupRunner(finished: true, name: name)
        let service = world.service(herdr: HerdrClient(
            runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true,
        ))
        service.store.update { metadata in
            metadata.agentVersions[name] = "test"
            metadata.resumeIDs[name] = fallback ?? "refused"
        }
        let past = TranscriptSession(
            id: "refused", path: world.root + "/refused.jsonl", agent: .codexCLI, modifiedAt: 1, title: "",
        )
        try await service.resumePast(past, worktree: worktree)
        #expect(await runner.creations == 2)
        #expect(service.store.load().resumeIDs[name] == fallback)
        #expect((service.store.load().resumedAt[name] != nil) == (fallback != nil))
    }

    @Test(arguments: [false, true])
    func `a missing startup pane waits but a finished pane tries the next command`(finished: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let runner = StartupRunner(finished: finished)
        let service = world.service(herdr: HerdrClient(
            runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true,
        ))

        try await service.start(
            sessionName: "starting", directory: world.repository.path, trying: [("first", nil), ("second", nil)],
        )

        #expect(await runner.creations == (finished ? 2 : 1))
    }
}

// MARK: - StartupRunner

private actor StartupRunner: ProcessRunner {
    // MARK: Lifecycle

    init(finished: Bool, name: String = "starting") {
        self.finished = finished
        self.name = name
    }

    // MARK: Internal

    private(set) var creations = 0

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        var output = ""
        if arguments.contains("create") {
            creations += 1
            active = true
            readings = 0
            output = #"{"result":{"root_pane":{"pane_id":"pane"}}}"#
        } else if arguments.contains("close") {
            active = false
        } else if arguments.contains("snapshot") {
            if active {
                readings += 1
            }
            output = active && readings > 1 ? #"""
            {"result":{"snapshot":{"workspaces":[{"workspace_id":"workspace","label":"\#(name)"}],
            "panes":[{"workspace_id":"workspace","pane_id":"pane","cwd":"/repo"}]}}}
            """# : #"{"result":{"snapshot":{"workspaces":[],"panes":[]}}}"#
        } else if arguments.contains("process-info") {
            // Distinct fixture process IDs.
            // swiftlint:disable:next no_magic_numbers
            let pid = finished && creations == 1 && readings > 1 ? 1 : 2
            output = """
            {"result":{"process_info":{"shell_pid":1,"foreground_process_group_id":\(pid),
            "foreground_processes":[{"name":"sleep"}]}}}
            """
        }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }

    // MARK: Private

    private let finished: Bool
    private let name: String
    private var active = false
    private var readings = 0
}
