import Foundation
@testable import SanductorData
import Testing

extension PinnedDescriptionTests {
    enum Update: CaseIterable {
        case remoteBase
        case shortenedTemplate
        case removedTemplate
        case noTemplate
        case missingRevision
        case editedHeading
    }

    @Test(arguments: Update.allCases)
    func `pinned updates honour the PR base and the last completed template`(update: Update) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let base = update == .remoteBase ? "release/stable" : "main"
        let hasNotes = [.removedTemplate, .editedHeading, .shortenedTemplate].contains(update)
        let previous = try await Self.preparePreviousHead(in: world, base: base, hasNotes: hasNotes)
        if update == .shortenedTemplate || update == .editedHeading {
            try "## Checklist".write(toFile: path + "/PULL_REQUEST_TEMPLATE.md", atomically: true, encoding: .utf8)
            try await TestSupport.runGit(["add", "PULL_REQUEST_TEMPLATE.md"], in: path)
        }
        let runner = RecordingRunner()
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        let url = "https://github.com/example/repository/pull/1"
        let key = PullRequestAutomation.key(for: url)
        let pinned = update == .missingRevision ? "unavailable" : previous
        for title in ["First update", "Second update"] {
            try await TestSupport.runGit(
                ["commit", "--amend", "--allow-empty", "-m", title, "-m", "New body"], in: path,
            )
            let head = try #require(await service.git.commitHash(of: "HEAD", worktreePath: path))
            let notes = update == .editedHeading ? "My tests" : "## Testing"
            let body = "Old body" + (hasNotes ? "\\n\\n" + notes + "\\nAuthor notes\\n## Checklist\\nChecked" : "")
            runner.standardOutput = """
            {"number":1,"title":"Old","url":"\(url)","headRefName":"feature","headRefOid":"\(head)",
            "baseRefName":"\(base)","state":"OPEN","body":"\(body)","statusCheckRollup":[]}
            """
            let summary = try #require(try await service.github.pullRequestSummary(repositoryPath: path, number: 1))
            service.pullRequests.rememberListing(repositoryPath: path, scope: .branch("feature"), summaries: [summary])
            if title == "First update" {
                try service.pullRequests.updateAutomation(repositoryPath: path, summary: summary) { state in
                    state.pinnedDescription = PinnedDescription(worktreePath: path, head: pinned)
                }
            }
            await service.refreshPinnedDescriptions(repositoryPath: path, branches: ["feature"])
            await service.feedbackCollector.wait("description#" + key)
            let edits = runner.commands.filter { $0.starts(with: ["gh", "pr", "edit"]) && $0.contains(title) }
            let deferReset = update == .editedHeading || update == .missingRevision
            let expectedBody = "New body" + (hasNotes ? "\n\n## Testing\nAuthor notes\n## Checklist\nChecked" : "")
            #expect(edits.map(\.last) == (deferReset ? [] : [expectedBody]))
            let remembered = service.store.load().pullRequestAutomation[key]?.pinnedDescription?.head
            #expect(remembered == (deferReset ? pinned : head))
        }
    }

    private static func preparePreviousHead(in world: World, base: String, hasNotes: Bool) async throws -> String {
        let path = world.repository.path
        try await TestSupport.runGit(["update-ref", "refs/remotes/origin/main", "HEAD"], in: path)
        try await TestSupport.runGit(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: path)
        try await TestSupport.runGit(["switch", "-c", "feature"], in: path)
        if base != "main" {
            try await TestSupport.runGit(["commit", "--allow-empty", "-m", "Release work"], in: path)
            try await TestSupport.runGit(["update-ref", "refs/remotes/origin/" + base, "HEAD"], in: path)
        }
        if hasNotes {
            try "## Testing\n## Checklist".write(
                toFile: path + "/PULL_REQUEST_TEMPLATE.md", atomically: true, encoding: .utf8,
            )
            try await TestSupport.runGit(["add", "PULL_REQUEST_TEMPLATE.md"], in: path)
        }
        try await TestSupport.runGit(["commit", "--allow-empty", "-m", "Previous title"], in: path)
        let previous = try #require(await world.service.git.commitHash(of: "HEAD", worktreePath: path))
        if hasNotes {
            try await TestSupport.runGit(["rm", "PULL_REQUEST_TEMPLATE.md"], in: path)
        }
        return previous
    }
}
