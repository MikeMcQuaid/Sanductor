import CryptoKit
import Darwin
import Foundation
@testable import SanductorData
import Testing

struct RepositoryTokenTests {
    @Test
    func `only the launched agent and its children receive both token variables`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let value = "github_pat_" + UUID().uuidString.replacing("-", with: "")
        let name = "sanductor--repo--main--claude"
        let output = world.repository.path + "/result"
        let command = """
        /bin/sh -c 'if [ -n "${GH_TOKEN:-}" ] && [ "$GH_TOKEN" = "${GITHUB_TOKEN:-}" ]; then \
        printf %s "$GH_TOKEN" | /usr/bin/shasum -a 256; \
        elif [ -z "${GH_TOKEN+x}${GITHUB_TOKEN+x}" ]; then echo absent; fi'
        """ + " > " + output.shellQuoted
        try await world.service.startFresh(
            sessionName: name,
            directory: world.repository.path,
            command: command,
            probed: "test",
            repositoryToken: RepositoryTokenDelivery(
                repositoryKey: "R_test", sandboxUID: getuid(), value: value, expiresAt: .now.addingTimeInterval(3_600),
            ),
        )
        let digest = SHA256.hash(data: Data(value.utf8)).map { unsafe String(format: "%02x", $0) }.joined()
        try #require(await TestSupport.poll {
            (try? String(contentsOfFile: output, encoding: .utf8)) == digest + "  -\n"
        })
        let pane = try #require(await world.herdr.panes().first)
        let scrollback = try await world.herdr.herdr(["pane", "read", pane.paneID])
        #expect(scrollback.standardOutput.contains(value) == false)
        try await world.herdr.herdr(["pane", "run", pane.paneID, command])
        try #require(await TestSupport.poll {
            (try? String(contentsOfFile: output, encoding: .utf8)) == "absent\n"
        })
        try FileManager.default.removeItem(atPath: output)
        try await world.service.startFresh(
            sessionName: name, directory: world.repository.path, command: command, probed: "test",
        )
        #expect(await TestSupport.poll {
            (try? String(contentsOfFile: output, encoding: .utf8)) == "absent\n"
        })
    }

    @Test
    func `a token request without a saved PAT fails before creating a worktree`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        try await TestSupport.runGit(
            ["remote", "add", "origin", "https://github.com/org/repo"], in: world.repository.path,
        )
        let runner = RecordingRunner()
        runner.standardOutput = #"{"id":"R_one","nameWithOwner":"org/repo","accountID":"U_one"}"#
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        let before = try await service.git.worktrees(of: world.repository)
        do {
            _ = try await service.createSession(
                repository: world.repository,
                prompt: "Read issues",
                agent: .claudeCode,
                options: AgentLaunchOptions(repositoryTokenID: "U_one/R_one"),
            )
            Issue.record("Created a session without a saved token")
        } catch let error as SessionServiceError {
            #expect(error.message.contains("Save a new repository token"))
        }
        #expect(try await service.git.worktrees(of: world.repository) == before)
    }

    @Test
    func `a pane running as another account receives no token and starts no agent`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let token = RepositoryTokenDelivery(
            repositoryKey: "R_test",
            sandboxUID: getuid() + 1,
            value: "github_pat_test",
            expiresAt: .now.addingTimeInterval(3_600),
        )
        await #expect(throws: SessionServiceError.self) {
            try await world.service.startFresh(
                sessionName: "sanductor--repo--main--claude",
                directory: world.repository.path,
                command: "/usr/bin/touch started",
                probed: "test",
                repositoryToken: token,
            )
        }
        #expect(FileManager.default.fileExists(atPath: world.repository.path + "/started") == false)
    }

    @Test(arguments: [Date.distantPast, .distantFuture])
    func `expired and long-lived tokens are refused before delivery`(expiry: Date) {
        #expect(throws: SessionServiceError.self) {
            try RepositoryTokenDelivery(
                repositoryKey: "R_test", sandboxUID: getuid(), value: "github_pat_test", expiresAt: expiry,
            ).validate()
        }
    }

    @Test
    func `the host login shell preserves the delivery command and another pane cannot claim the token`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let token = RepositoryTokenDelivery(
            repositoryKey: "R_test",
            sandboxUID: getuid(),
            value: "github_pat_fixture",
            expiresAt: .now.addingTimeInterval(3_600),
        )
        await #expect(throws: SessionServiceError.self) {
            try await token.withEnvironment(in: world.paths.sharedWorkspace, for: world.herdr) { setup, send in
                let echoed = try await FoundationProcessRunner().run(
                    TestSupport.sudoLoginArguments(["/usr/bin/printf", "%s", setup]),
                    workingDirectory: nil,
                    environment: ["GH_TOKEN": "ambient"],
                )
                #expect(echoed.succeeded && echoed.standardOutput == setup)
                #expect(setup.contains("github_pat_fixture") == false)
                try await world.herdr.newSession(
                    name: "sandbox-test",
                    directory: world.repository.path,
                    command: "/usr/bin/touch started",
                    setup: setup,
                ) { _ in try await send("another-pane") }
            }
        }
        #expect(FileManager.default.fileExists(atPath: world.repository.path + "/started") == false)
    }
}
