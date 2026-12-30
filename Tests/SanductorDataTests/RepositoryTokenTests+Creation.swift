import Foundation
@testable import SanductorData
import Testing

extension RepositoryTokenTests {
    @Test
    func `a token request reads the selected worktree origin afresh`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.paths.worktreesDirectory + "/topic"
        let runner = RecordingRunner()
        let helper = RecordingRunner()
        let service = world.service(
            herdr: world.herdr, github: GitHubClient(runner: runner) { true }, processes: helper,
        )
        try await TestSupport.runGit(["config", "extensions.worktreeConfig", "true"], in: world.repository.path)
        try await TestSupport.runGit(["worktree", "add", "-b", "topic", path], in: world.repository.path)
        try await TestSupport.runGit(
            ["config", "--worktree", "remote.origin.url", "git@github.com:owner/parent.git"], in: world.repository.path,
        )
        for name in ["org/.github", "administrate/platform"] {
            try await TestSupport.runGit(
                ["config", "--worktree", "remote.origin.url", "ssh://git@github.com/" + name + ".git"], in: path,
            )
            runner.standardOutput = #"{"id":"R_test","nameWithOwner":"\#(name)","accountID":"U_test"}"#
            let owner = try #require(name.split(separator: "/").first)
            helper.standardOutput = "https://github.com/settings/personal-access-tokens/new?target_name=\(owner)"
                + "&name=sandvault-example&description=Select+only+\(name)+for+read-only+API+access"
                + "&expires_in=30&contents=read&issues=read&pull_requests=read&actions=read&statuses=read"
                + "&vulnerability_alerts=read\n"
            guard case let .create(key, repo, url, notice) = try await service.repositoryTokenEligibility(at: path)
            else {
                Issue.record("The session should offer GitHub token creation")
                return
            }

            #expect(helper.commands.last == ["sv-gh-token", "--days", "30", "url", name])
            #expect(repo == name)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(query.contains(URLQueryItem(name: "name", value: "Sanductor " + name)))
            #expect(query.contains(URLQueryItem(
                name: "description",
                value: "Lets Sanductor agents working on " + name
                    + " read code, issues, pull requests and CI results in the selected repositories.",
            )))
            #expect(query.contains(URLQueryItem(name: "target_name", value: String(owner))))
            #expect(query.contains(URLQueryItem(name: "expires_in", value: "30")))
            for permission in ["contents", "issues", "pull_requests", "actions", "statuses"] {
                #expect(query.contains(URLQueryItem(name: permission, value: "read")))
            }
            #expect(query.count == 9)
            #expect(key == "U_test/R_test")
            #expect(notice == nil)
            #expect(runner.commands.last?.contains("owner=" + owner) == true)
            #expect(runner.commands.last?.contains("name=" + name.split(separator: "/")[1]) == true)
        }
    }

    @Test
    func `long token names identify the primary repository within GitHub’s limit`() throws {
        let owner = "an-organisation-with-a-long-name"
        let form = "https://github.com/settings/personal-access-tokens/new?target_name=" + owner + "&expires_in=30"
        let names = try ["platform-dependency-service", "platform-dependency-server"].map { repo in
            let url = try #require(RepositoryTokenForm.url(from: form, for: owner + "/" + repo))
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return try #require(query.first { $0.name == "name" }?.value)
        }
        #expect(names.allSatisfy { $0.count <= 40 && $0.hasPrefix("Sanductor platform-dependency") })
        #expect(names[0] != names[1])
    }

    @Test
    func `an outdated helper and unexpected token forms leave the draft blocked`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        try await TestSupport.runGit(
            ["remote", "add", "origin", "https://github.com/org/repo"], in: world.repository.path,
        )
        let github = RecordingRunner()
        github.standardOutput = #"{"id":"R_one","nameWithOwner":"org/repo","accountID":"U_test"}"#
        let helper = RecordingRunner()
        let service = world.service(
            herdr: world.herdr, github: GitHubClient(runner: github) { true }, processes: helper,
        )
        helper.status = 1
        do {
            _ = try await service.repositoryTokenEligibility(at: world.repository.path)
            Issue.record("The missing url command must block creation")
        } catch let error as SessionServiceError {
            #expect(error.message.contains("brew upgrade sandvault"))
        }
        helper.status = 0
        let form = "https://github.com/settings/personal-access-tokens/new?"
        for address in [
            "https://example.com/settings/personal-access-tokens/new?target_name=org&expires_in=30",
            form + "target_name=other&expires_in=30", form + "target_name=org&expires_in=90",
            form + "target_name=org&expires_in=30&contents=write", form + "target_name=org&expires_in=30&members=read",
            form + "target_name=org&expires_in=30&vulnerability_alerts=write",
        ] {
            helper.standardOutput = address
            await #expect(throws: SessionServiceError.self) {
                try await service.repositoryTokenEligibility(at: world.repository.path)
            }
        }
    }

    @Test
    func `missing and invalid origins stop before contacting GitHub`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let runner = RecordingRunner()
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        for origin in [
            nil, "https://example.com/github.com/org/repo", "https://github.com/org/..",
            "https://github.com/org/repo/issues", "https://credential@github.com/org/repo",
        ] {
            if let origin {
                try await TestSupport.runGit(["config", "remote.origin.url", origin], in: world.repository.path)
            }
            await #expect(throws: SessionServiceError.self) {
                try await service.repositoryTokenEligibility(at: world.repository.path)
            }
        }
        #expect(runner.commands.isEmpty)
    }
}
