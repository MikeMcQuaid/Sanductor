import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

struct ReaderReplyIntegrationTests {
    @Test
    func `both Readers find Codex sessions resumed in another worktree`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let directory = world.paths.sandboxHome + "/.codex/sessions"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let rollout = directory + "/rollout-one.jsonl"
        let header = #"{"type":"session_meta","payload":{"cwd":"/deleted","id":"original"}}"#
        try Data(header.utf8).write(to: URL(filePath: rollout))
        let path = world.repository.path
        let name = SessionName.make(repository: world.repository.name, branch: "old", agent: .codexCLI)
        world.service.store.update { metadata in
            metadata.sessionsByWorktree[path] = name
            metadata.resumeIDs[name] = "original"
            metadata.resumedAt[name] = Date()
        }
        let pane = HerdrPane(
            sessionName: name,
            paneID: "p1",
            isFinished: false,
            activity: .done,
            foregroundCommand: nil,
            currentPath: path,
        )
        let item = await world.service.item(
            worktree: world.service.mainCheckout(of: world.repository, baseRef: nil),
            baseRef: nil,
            facts: nil,
            reading: SidebarReading(panes: [pane], activity: [:], metadata: world.service.store.load()),
        )
        #expect(item.session?.transcriptPath == rollout)
        #expect(await world.service.liveTranscript(agent: .codexCLI, in: path)?.path == rollout)

        let next = directory + "/rollout-two.jsonl"
        let conversation = """
        {"type":"session_meta","payload":{"cwd":"\(path)","id":"new"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"new reply"}}
        """
        try Data(conversation.utf8).write(to: URL(filePath: next))
        try await Task.sleep(for: .milliseconds(1_100))
        let updated = await world.service.item(
            worktree: item.worktree,
            baseRef: nil,
            facts: nil,
            reading: SidebarReading(panes: [pane], activity: [:], metadata: world.service.store.load()),
        )
        #expect(updated.session?.transcriptPath == next)
        #expect(updated.pastSessions.map(\.resumeID) == ["original"])
        #expect(await world.service.lastReply(agent: .codexCLI, in: path) == "new reply")
        let attempts = await world.service.resumeCommands(sessionName: name, agent: .codexCLI, worktreePath: path)
        #expect(attempts.first?.resumeID == "new")
    }

    @Test
    func `opening a Claude reader leaves the Codex index untouched`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let codex = world.paths.sandboxHome + "/.codex/sessions"
        try FileManager.default.createDirectory(atPath: codex, withIntermediateDirectories: true)
        _ = await world.service.liveTranscript(agent: .claudeCode, in: world.repository.path)
        let rollout = codex + "/new.jsonl"
        let metadata = #"{"type":"session_meta","payload":{"cwd":"\#(world.repository.path)","id":"new"}}"#
        try Data(metadata.utf8).write(to: URL(fileURLWithPath: rollout))
        #expect(await world.service.liveTranscript(agent: .codexCLI, in: world.repository.path)?.path == rollout)
    }

    @Test
    func `the last reply can start before the Reader display window`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let directory = try #require(PromptCaptureRunner().transcriptDirectory(
            workingDirectory: world.repository.path,
            sandboxHome: world.paths.sandboxHome,
        ))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let transcript = URL(fileURLWithPath: directory + "/saved.jsonl")
        let first = #"{"type":"assistant","message":{"content":"first"}}"#
        let ending = String(repeating: "z", count: 20_000)
        let last = #"{"type":"assistant","message":{"content":"\#(ending)"}}"#
        let hidden = String(repeating: "x", count: 8_388_608)
        try Data((first + "\n" + hidden + "\n" + last).utf8).write(to: transcript)
        #expect(await world.service.lastReply(agent: .claudeCode, in: world.repository.path) == "first\n\n" + ending)
    }

    @Test(arguments: ["hello from Reader", "--wait"])
    func `sending from Reader delivers the literal reply and Enter to the selected agent`(_ text: String) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let paneID = try await TestSupport.recordingAgent(client: world.herdr, directory: world.root, activity: "idle")
        try await world.service.reply(#require(ReaderReply(text)), paneID: paneID)
        #expect(await TestSupport.poll {
            (try? String(contentsOfFile: world.root + "/submitted", encoding: .utf8)) ==
                "\u{1B}[200~" + text + "\u{1B}[201~\r"
        })
    }
}
