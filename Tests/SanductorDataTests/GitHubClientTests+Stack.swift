import Foundation
@testable import SanductorData
import SanductorDomain
import Synchronization
import Testing

extension GitHubClientTests {
    @Test
    func `cleanup checks open PRs both on and targeting each stack branch`() async throws {
        let runner = RecordingRunner()
        runner.standardOutput = #"[{"state":"OPEN","headRefName":"retargeted"},{"state":"OPEN","headRefName":"upper"}]"#
        let client = GitHubClient(runner: runner) { true }
        let remaining = try await client.stackReviews(
            repositoryPath: "/repo", branches: ["lower", "retargeted"], registered: nil,
        )
        #expect(remaining.map(\.headRefName) == ["retargeted", "upper"])
        let call = try #require(runner.commands.first)
        let query = try #require(call.first { $0.hasPrefix("query=") })
        #expect(query.contains("headRefName: $branch1"))
        #expect(query.contains("baseRefName: $branch0"))
        #expect(runner.commands.count == 1)
    }

    @Test
    func `cleanup follows registered PR numbers when GitHub retargets higher layers`() async throws {
        let runner = StackAPIRunner(rows: [])
        let first = PullRequestSummary(
            number: 12,
            title: "First",
            url: "",
            headBranch: "lower",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            stackStanding: StackStanding(position: 1, height: 2, number: 42),
        )
        _ = try await GitHubClient(runner: runner) { true }.stackReviews(
            repositoryPath: "/repo", branches: ["lower"], registered: first,
        )
        let calls = runner.calls.withLock { $0 }
        #expect(calls.count == 2)
        #expect(calls.last?.contains { $0.hasPrefix("query=") && $0.contains("pullRequest(number: 7)") } == true)
    }

    @Test
    func `REST stack positions survive missing neighbouring pull requests`() throws {
        let json = """
        [{"number":7,"title":"Work","html_url":"https://github.com/o/r/pull/7",
          "head":{"ref":"top","repo":{"full_name":"fork/r"}},"base":{"ref":"middle"},"state":"open",
          "stack":{"number":42,"size":3,"position":3,"base":{"ref":"main","sha":"base"}}}]
        """
        let summary = try #require(GitHubClient.summaries(fromRESTJSON: json).first)
        let standing = StackStanding(position: 3, height: 3, base: "middle", number: 42)
        #expect(summary.headRepository == "fork/r")
        #expect(summary.stackStanding == standing)
        #expect(summary.retitled("Updated", body: "Body").stackStanding == standing)
        #expect(summary.awaitingChecks().stackStanding == standing)
        let saved = try JSONEncoder().encode(summary)
        #expect(try JSONDecoder().decode(PullRequestSummary.self, from: saved).stackStanding == standing)
    }

    @Test(arguments: [
        "null", #"{"base":{"ref":"main","sha":"base"}}"#,
        #"{"size":2,"position":0}"#, #"{"size":2,"position":3}"#,
    ])
    func `missing or invalid stack positions keep the pull request readable`(stack: String) throws {
        let json = """
        [{"number":7,"title":"Work","html_url":"https://github.com/o/r/pull/7",
          "head":{"ref":"top"},"base":{"ref":"middle"},"state":"open","stack":\(stack)}]
        """
        let summary = try #require(GitHubClient.summaries(fromRESTJSON: json).first)
        #expect(summary.stackStanding == nil)
    }

    @Test
    func `linking creates a stack through the REST API`() async throws {
        let runner = StackAPIRunner(rows: [
            Self.layer(Self.lowerNumber, "lower", "main"),
            Self.layer(Self.middleNumber, "middle", "lower"),
        ])
        #expect(try await runner.link())
        let calls = runner.calls.withLock { $0 }
        #expect(calls.count == 2)
        #expect(calls.last == [
            "gh", "api", "--method", "POST", "--header", "Accept: application/vnd.github+json",
            "--header", "X-GitHub-Api-Version: 2026-03-10", "repos/{owner}/{repo}/stacks",
            "--field", "pull_requests[]=12", "--field", "pull_requests[]=7",
        ])
    }

    @Test
    func `linking retries a listing that has not caught up with creation`() async throws {
        let runner = StackAPIRunner(rows: [Self.lower, Self.middle], stale: true)
        #expect(try await runner.link() == false)
        let calls = runner.calls.withLock { $0 }
        #expect(calls.count { $0.contains("graphql") } == 2)
    }

    @Test
    func `linking an existing stack appends only new members`() async throws {
        let runner = StackAPIRunner(rows: [Self.lower, Self.middle, Self.layer(9, "upper$work", "middle")])
        #expect(try await runner.link())
        let calls = runner.calls.withLock { $0 }
        #expect(calls.count == 2)
        #expect(calls.last?.contains("repos/{owner}/{repo}/stacks/42/add") == true)
        #expect(calls.last?.suffix(2) == ["--field", "pull_requests[]=9"])
        #expect(calls.last?.contains("pull_requests[]=12") == false)
    }

    @Test(arguments: [false, true], [false, true])
    func `linking skips a verified merged bottom with or without its local branch`(
        retained: Bool, append: Bool,
    ) async throws {
        var rows = [
            Self.layer(12, "lower", "main", position: 2, size: 3),
            Self.layer(7, "middle", "lower", position: 3, size: 3),
        ]
        if append {
            rows.append(Self.layer(9, "upper$work", "middle"))
        }
        let runner = StackAPIRunner(rows: rows, bottom: Self.mergedBottom)
        #expect(try await runner.link(retainingBottom: retained) == append)
        let writes = runner.calls.withLock { $0.filter { $0.contains("--method") } }
        #expect(writes.count == (append ? 1 : 0))
        if append {
            #expect(writes.first?.contains("repos/{owner}/{repo}/stacks/42/add") == true)
            #expect(writes.first?.suffix(2) == ["--field", "pull_requests[]=9"])
        }
    }

    @Test
    func `rebuilding releases and retargets only the unmerged layers`() async throws {
        let runner = StackAPIRunner(rows: [
            Self.layer(12, "lower", "bottom", position: 2, size: 3),
            Self.layer(7, "middle", "lower", position: 3, size: 3),
        ], bottom: Self.mergedBottom)
        #expect(try await runner.link(retainingBottom: true))
        let writes = runner.calls.withLock { $0.filter { $0.contains("--method") } }
        try #require(writes.count == 3)
        #expect(writes[0].contains("repos/{owner}/{repo}/stacks/42/unstack"))
        #expect(writes[1].suffix(3) == ["repos/{owner}/{repo}/pulls/12", "-f", "base=main"])
        #expect(writes[2].suffix(4) == ["--field", "pull_requests[]=12", "--field", "pull_requests[]=7"])

        let rebuilt = StackAPIRunner(rows: [Self.lower, Self.middle], bottom: Self.mergedBottom)
        #expect(try await rebuilt.link(retainingBottom: true) == false)
        #expect(rebuilt.calls.withLock { $0.allSatisfy { $0.contains("--method") == false } })
    }

    @Test(arguments: [false, true])
    func `retrying after unstack verifies the missing local branch before writing`(merged: Bool) async throws {
        let runner = StackAPIRunner(rows: [
            Self.layer(12, "lower", "main"), Self.layer(7, "middle", "lower"),
        ], bottom: merged ? Self.mergedBottom : nil)
        if merged {
            #expect(try await runner.link(retainingBottom: true))
            let writes = runner.calls.withLock { $0.filter { $0.contains("--method") } }
            #expect(writes.count == 1)
            #expect(writes.last?.suffix(4) == ["--field", "pull_requests[]=12", "--field", "pull_requests[]=7"])
        } else {
            await #expect(throws: (any Error).self) { try await runner.link(retainingBottom: true) }
            #expect(runner.calls.withLock { $0.allSatisfy { $0.contains("--method") == false } })
        }
    }

    @Test
    func `a missing open bottom prevents linking`() async {
        let runner = StackAPIRunner(rows: [
            Self.layer(12, "lower", "main", position: 2, size: 3),
            Self.layer(7, "middle", "lower", position: 3, size: 3),
            Self.layer(9, "upper$work", "middle"),
        ], bottom: #"{"number":1,"head":{"ref":"bottom"},"merged_at":null}"#)
        await #expect(throws: (any Error).self) { try await runner.link() }
        #expect(runner.calls.withLock { $0.allSatisfy { $0.contains("--method") == false } })
    }

    @Test
    func `a correct stack takes one ordered query even with an unpublished branch`() async throws {
        let runner = StackAPIRunner(rows: [Self.lower, Self.middle, ""])
        #expect(try await runner.link() == false)
        let calls = runner.calls.withLock { $0 }
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.contains("graphql"))
        #expect(call.contains("branch2=upper$work"))
        let query = try #require(call.first { $0.hasPrefix("query=") })
        #expect(query.contains("upper$work") == false)
        #expect(query.contains("stackEntry"))
        #expect(query.contains("baseRefName"))
    }

    @Test
    func `linking repairs a reversed stack using local order`() async throws {
        let runner = StackAPIRunner(rows: [
            Self.layer(Self.lowerNumber, "lower", "middle", position: 2),
            Self.layer(Self.middleNumber, "middle", "main", position: 1),
        ])
        #expect(try await runner.link())
        let calls = runner.calls.withLock { $0 }
        try #require(calls.count == 5)
        #expect(calls[1].contains("repos/{owner}/{repo}/stacks/42/unstack"))
        #expect(calls[2].suffix(3) == ["repos/{owner}/{repo}/pulls/12", "-f", "base=main"])
        #expect(calls[3].suffix(3) == ["repos/{owner}/{repo}/pulls/7", "-f", "base=lower"])
        #expect(calls.last?.suffix(4) == ["--field", "pull_requests[]=12", "--field", "pull_requests[]=7"])
    }

    @Test
    func `inserting a layer only retargets the PR above it`() async throws {
        let runner = StackAPIRunner(rows: [
            Self.lower, Self.layer(Self.middleNumber, "middle", "lower"),
            Self.layer(9, "upper$work", "lower", position: 2),
        ])
        #expect(try await runner.link())
        let calls = runner.calls.withLock { $0 }
        try #require(calls.count == 4)
        #expect(calls[1].contains("repos/{owner}/{repo}/stacks/42/unstack"))
        #expect(calls[2].suffix(3) == ["repos/{owner}/{repo}/pulls/9", "-f", "base=middle"])
        #expect(calls[3].suffix(6) == [
            "--field", "pull_requests[]=12", "--field", "pull_requests[]=7", "--field", "pull_requests[]=9",
        ])
    }

    @Test(arguments: [
        "not JSON", "", layer(12, "middle", "lower", position: 2), layer(7, "wrong", "lower", position: 2),
        middle.replacing("42", with: "43"), middle.replacing("false", with: "true"),
        middle.replacing("lower", with: "main").replacing("Queue\":false", with: "Queue\":true"),
        middle + "," + middle,
    ])
    func `unsafe stack membership fails before writing`(other: String) async {
        let runner = StackAPIRunner(rows: [Self.lower, other, Self.layer(9, "upper$work", "middle")])
        await #expect(throws: (any Error).self) { try await runner.link() }
        #expect(runner.calls.withLock { $0.count } == 1)
    }

    @Test
    func `a partial unstack stops before retargeting`() async {
        let runner = StackAPIRunner(rows: [Self.lower, Self.middle.replacing("lower", with: "main")], locked: true)
        await #expect(throws: (any Error).self) { try await runner.link() }
        #expect(runner.calls.withLock { $0.count } == 2)
    }

    private static let lowerNumber = 12
    private static let mergedBottom = #"{"number":1,"head":{"ref":"bottom"},"merged_at":"2026-12-05T20:00:00Z"}"#
    private static let middleNumber = 7
    private static let middlePosition = 2
    private static let lower = layer(lowerNumber, "lower", "main", position: 1)
    private static let middle = layer(middleNumber, "middle", "lower", position: middlePosition)

    private static func layer(
        _ number: Int, _ head: String, _ base: String, position: Int? = nil, size: Int = 2,
    ) -> String {
        let entry = position.map { index in
            #"{"position":\#(index),"stack":{"number":42,"size":\#(size),"baseRefName":"main"}}"#
        } ?? "null"
        return """
        {"number":\(number),"headRefName":"\(head)","baseRefName":"\(base)",
         "isCrossRepository":false,"isInMergeQueue":false,"stackEntry":\(entry)}
        """
    }
}

// MARK: - StackAPIRunner

private final class StackAPIRunner: ProcessRunner, Sendable {
    // MARK: Lifecycle

    init(rows: [String], locked: Bool = false, stale: Bool = false, bottom: String? = nil) {
        self.bottom = bottom
        self.stale = stale
        self.rows = rows
        self.locked = locked
    }

    deinit {
        // Nothing to clean up.
    }

    // MARK: Internal

    let calls: Mutex = .init([[String]]())

    func link(retainingBottom: Bool = false) async throws -> Bool {
        let branches = (retainingBottom ? ["bottom"] : []) + Array(Self.branchNames.prefix(rows.count))
        return try await GitHubClient(runner: self) { true }.linkStack(
            repositoryPath: "/repo",
            stack: BranchStack(base: "main", branches: branches, checkedOut: "lower"),
            including: "lower",
        )
    }

    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment _: [String: String],
        outputLimit _: Int?,
    ) -> ProcessResult {
        #expect(workingDirectory == "/repo")
        let first = calls.withLock { calls in
            calls.append(arguments)
            return calls.count == 1
        }
        let output: String
        if first, stale {
            output = "[[], []]"
        } else if arguments.contains("graphql"), arguments.contains("branch0=bottom"),
                  arguments.contains("branch1=lower") == false
        {
            output = bottom == nil ? "[]" : #"["bottom"]"#
        } else if arguments.contains("graphql") {
            let listed = (arguments.contains("branch0=bottom") ? [""] : []) + rows
            output = "[" + listed.lazy.map { "[" + $0 + "]" }.joined(separator: ",") + "]"
        } else if arguments.contains(where: { $0.hasSuffix("/unstack") }), locked == false {
            output = bottom.map { #"{"number":42,"open":false,"pull_requests":[\#($0)]}"# } ?? ""
        } else {
            let existing = arguments.contains("repos/{owner}/{repo}/stacks") ? "" : bottom.map { $0 + "," } ?? ""
            let extra = rows.count == Self.branchNames.count && arguments.contains("POST")
                ? #",{"number":9,"head":{"ref":"upper$work"},"base":{"ref":"middle"}}"# : ""
            let stack = """
            {"number":42,"open":true,"base":{"ref":"main"},"pull_requests":[\(existing)
            {"number":12,"head":{"ref":"lower"},"base":{"ref":"main"}},
            {"number":7,"head":{"ref":"middle"},"base":{"ref":"lower"}}\(extra)]}
            """
            output = arguments.contains("POST") ? stack : "[" + stack + "]"
        }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }

    // MARK: Private

    private static let branchNames = ["lower", "middle", "upper$work"]

    private let rows: [String]
    private let bottom: String?
    private let locked: Bool
    private let stale: Bool
}
