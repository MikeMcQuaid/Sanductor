import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

/// Exercises what the pickers ask GitHub past their own lists.
struct GitHubClientPickerSearchTests {
    @Test
    func `one cached query suggests familiar repositories and both sides of personal forks`() async throws {
        let runner = RecordingRunner()
        runner.standardOutput = """
        {"data":{"viewer":{
          "starredRepositories": {"nodes":[{"nameWithOwner":"one/star"}]},
          "watching": {"nodes":[{"nameWithOwner":"two/watch"}]},
          "repositoriesContributedTo": {"nodes":[{"nameWithOwner":"three/contribution"}]},
          "forks": {"nodes":[{"nameWithOwner":"me/fork","parent":{"nameWithOwner":"four/original"}}]},
          "repositories": {"nodes":[
            {"nameWithOwner":"five/project","viewerPermission":"WRITE"},
            {"nameWithOwner":"six/project","viewerPermission":"MAINTAIN"},
            {"nameWithOwner":"seven/project","viewerPermission":"ADMIN"},
            {"nameWithOwner":"eight/project","viewerPermission":"READ"},
            {"nameWithOwner":"nine/project","viewerPermission":null}
          ]}
        }}}
        """
        let suggestions = try await GitHubClient(runner: runner) { true }.suggestedRepositories()
        #expect(Set(suggestions) == [
            "one/star", "two/watch", "three/contribution", "me/fork", "four/original",
            "five/project", "six/project", "seven/project",
        ])
        #expect(runner.commands.count == 1)
        let command = try #require(runner.commands.first)
        #expect(command.starts(with: ["gh", "api", "graphql"]))
        #expect(command.contains("--cache"))
        #expect(command.contains("--jq") == false)
        #expect(GitHubClient.isReadOnly(Array(command.dropFirst())))
    }

    @Test
    func `a protected fork parent leaves the accessible suggestions intact`() async throws {
        let runner = RecordingRunner()
        runner.status = 1
        runner.standardError = "gh: Resource protected by organisation SAML enforcement."
        runner.standardOutput = """
        {
          "data": {"viewer": {
            "starredRepositories": {"nodes": [{"nameWithOwner":"one/star"}]},
            "watching": {"nodes": []},
            "repositoriesContributedTo": {"nodes": []},
            "forks": {"nodes": [
              {"nameWithOwner":"me/first","parent":null},
              {"nameWithOwner":"me/second","parent":{"nameWithOwner":"two/original"}}
            ]},
            "repositories": {"nodes": []}
          }},
          "errors": [{"type":"FORBIDDEN","path":["viewer","forks","nodes",0,"parent"]}]
        }
        """
        let client = GitHubClient(runner: runner) { true }
        #expect(try await client.suggestedRepositories() == ["one/star", "me/first", "me/second", "two/original"])
        runner.standardOutput = #"{"data":null,"errors":[{"type":"FORBIDDEN"}]}"#
        await #expect(throws: (any Error).self) { try await client.suggestedRepositories() }
    }

    @Test
    func `picker searches look numbers up and send text to GitHub's search`() async {
        let runner = RecordingRunner()
        let client = GitHubClient(runner: runner) { true }
        _ = await client.searchOpenIssues(repositoryPath: "/repo", query: " #12345\n")
        _ = await client.searchOpenIssues(repositoryPath: "/repo", query: "fork crash")
        _ = await client.searchOpenPullRequests(repositoryPath: "/repo", query: "12345")
        _ = await client.searchOpenPullRequests(repositoryPath: "/repo", query: "#fork crash")
        #expect(runner.commands.map { Array($0.prefix(4)) } == [
            ["gh", "issue", "view", "12345"],
            ["gh", "issue", "list", "--state"],
            ["gh", "pr", "view", "12345"],
            ["gh", "pr", "list", "--state"],
        ])
        let searched = runner.commands.filter { $0.contains("--search") }
        #expect(searched.count == 2)
        #expect(searched.allSatisfy { $0.contains("fork crash") && $0.contains("open") && $0.contains("50") })
    }

    @Test
    func `picker searches decode what GitHub answers`() async {
        let runner = RecordingRunner()
        let client = GitHubClient(runner: runner) { true }
        runner.standardOutput = #"[{"number": 4321, "title": "Old issue"}]"#
        let issues = await client.searchOpenIssues(repositoryPath: "/repo", query: "4321")
        #expect(issues == [IssueSummary(number: 4_321, title: "Old issue")])

        runner.standardOutput = """
        [{"number": 8765, "title": "Old work", "url": "https://github.com/o/r/pull/8765",
          "headRefName": "old", "baseRefName": "main", "state": "OPEN"}]
        """
        let pullRequests = await client.searchOpenPullRequests(repositoryPath: "/repo", query: "old work")
        #expect(pullRequests.map(\.number) == [8_765])
        #expect(pullRequests.map(\.headBranch) == ["old"])

        runner.standardOutput = ""
        #expect(await client.searchOpenIssues(repositoryPath: "/repo", query: "gone").isEmpty)
    }
}
