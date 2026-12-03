import AppKit
@testable import PRFeature
import SanductorData
import SanductorDomain
import TerminalUI
import Testing

extension PullRequestsModelTests {
    @Test(arguments: ["SUCCESS", "FAILURE"])
    func `copying a check from its row includes every group without timestamps`(conclusion: String) async {
        let check = PullRequestCheck(
            name: "build",
            status: "COMPLETED",
            conclusion: conclusion,
            requirement: .optional,
            link: "https://github.com/o/r/actions/runs/1/job/2",
        )
        let model = makeModel()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("stale", forType: .string)
        model.fetchCheckLog = { requested, failedStepsOnly in
            #expect(failedStepsOnly == false)
            #expect(requested == check)
            #expect(pasteboard.string(forType: .string) == nil)
            return CheckLogDocument("""
            2026-11-10T10:00:00Z ##[group]Build
            2026-11-10T10:00:01Z ##[command]make
            2026-11-10T10:00:02Z output
            2026-11-10T10:00:03Z ##[endgroup]
            """)
        }
        var listed = summary(1, head: "remote", base: "lower")
        listed.stackStanding = StackStanding(position: 3, height: 4, base: "lower", number: 42)
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("remote"), summaries: [listed])
        model.preparePrompt = { text in
            #expect(Thread.isMainThread == false)
            #expect(text == "Feedback for remote (stack #42, layer 3 of 4, base: lower)\n\nBuild\n  make\n  output")
            return "prepared log"
        }
        #expect(await model.copyCheckLog(
            check, for: summary(1, head: "remote"), to: ClipboardCopy(to: pasteboard, clearing: true),
        ))
        #expect(pasteboard.string(forType: .string) == "prepared log")
    }

    @Test
    func `a failed row log copy leaves no stale clipboard contents`() async {
        let model = makeModel()
        model.fetchCheckLog = { _, _ in throw URLError(.notConnectedToInternet) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("stale", forType: .string)
        #expect(await model.copyCheckLog(
            PullRequestCheck(
                name: "build",
                status: "COMPLETED",
                conclusion: "FAILURE",
                requirement: .required,
                link: "https://github.com/o/r/actions/runs/1/job/2",
            ),
            for: summary(1, head: "feature"),
            to: ClipboardCopy(to: pasteboard, clearing: true),
        ) == false)
        #expect(pasteboard.string(forType: .string) == nil)
        #expect(ErrorLog.shared.entries.last?.message.contains("Could not copy build's log") == true)
    }

    @Test
    func `copying checks reads only finished failing jobs in a running workflow`() async throws {
        let completed = PullRequestCheck(
            name: "build",
            status: "COMPLETED",
            conclusion: "FAILURE",
            requirement: .required,
            link: "https://github.com/o/r/actions/runs/1/job/2",
        )
        let running = PullRequestCheck(
            name: "tests",
            status: "IN_PROGRESS",
            conclusion: "FAILURE",
            requirement: .required,
            link: "https://github.com/o/r/actions/runs/1/job/3",
        )
        let optional = PullRequestCheck(
            name: "optional",
            status: "COMPLETED",
            conclusion: "FAILURE",
            requirement: .optional,
            link: "https://github.com/o/r/actions/runs/1/job/4",
        )
        let summary = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "https://github.com/o/r/pull/1",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "FAILURE",
            failingCheckLinks: [completed.link, running.link],
            checkDetails: [completed, running, optional],
        )
        let model = makeModel()
        model.fetchFailedRunLog = { _ in "UNRELATED OPTIONAL FAILURE" }
        model.fetchCheckLog = { check, failedStepsOnly in
            #expect(failedStepsOnly)
            #expect(check == completed)
            return CheckLogDocument("2026-11-10T13:40:24Z required failure")
        }
        #expect(PullRequestsModel.copyableFailingChecks(in: summary) == [completed])
        #expect(try await model.failingLogs(for: summary) == "## build\nrequired failure")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("stale", forType: .string)
        model.fetchCheckLog = { _, _ in
            #expect(pasteboard.string(forType: .string) == nil)
            return CheckLogDocument("required failure")
        }
        #expect(await model.copyFailingLogs(summary, to: ClipboardCopy(to: pasteboard, clearing: true)))
        #expect(pasteboard.string(forType: .string) == "## build\nrequired failure\n\n" + BuiltInPrompt.guidance.text())
    }

    @Test
    func `copied logs name the PR layer even when another branch is checked out`() async {
        let model = makeModel()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let selected = summary(2, head: "feature", failingCheckLinks: ["https://github.com/o/r/actions/runs/13"])
        model.fetchFailedRunLog = { _ in "required failure" }
        model.stacking.stack = BranchStack(base: "main", branches: ["feature", "upper"], checkedOut: "upper")
        #expect(await model.copyFailingLogs(selected, to: ClipboardCopy(to: pasteboard, clearing: true)))
        #expect(pasteboard.string(forType: .string) == """
        Feedback for feature (stack: main → feature → upper)

        ## Run 13
        required failure

        \(BuiltInPrompt.guidance.text())
        """)
    }

    @Test(arguments: [1, 2])
    func `unfinished failing checks report their count and live log links`(count: Int) async throws {
        let checks = (1 ... count).map { job in
            PullRequestCheck(
                name: "Job " + String(job),
                status: "IN_PROGRESS",
                conclusion: "FAILURE",
                requirement: .required,
                link: "https://github.com/o/r/actions/runs/1/job/" + String(job),
            )
        }
        let summary = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "https://github.com/o/r/pull/1",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "FAILURE",
            failingCheckLinks: checks.map(\.link),
            checkDetails: checks,
        )
        let model = makeModel()
        model.fetchCheckLog = { _, _ in
            Issue.record("An unfinished job has no downloadable log")
            return CheckLogDocument("")
        }
        #expect(PullRequestsModel.copyableFailingChecks(in: summary).isEmpty)
        let error = try #require(await #expect(throws: GitHubClient.RunLogsUnavailable.self) {
            try await model.failingLogs(for: summary)
        })
        #expect(error.failedJobs == count)
        #expect(error.links == checks.map(\.link))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("stale", forType: .string)
        #expect(await model.copyFailingLogs(summary, to: ClipboardCopy(to: pasteboard, clearing: true)) == false)
        #expect(pasteboard.string(forType: .string) == nil)
        let message = ErrorLog.shared.entries.last?.message ?? ""
        #expect(message.contains("only once the job has finished"))
        #expect(message.contains("no job in this run has failed yet") == false)
        #expect(checks.allSatisfy { message.contains($0.link) })
    }

    @Test
    func `optional copy scope persists per PR and cancellation without logs is normal`() async throws {
        let cancelled = PullRequestCheck(
            name: "cancelled",
            status: "COMPLETED",
            conclusion: "CANCELLED",
            requirement: .required,
            link: "https://github.com/o/r/actions/runs/1/job/2",
            startedAt: .now,
        )
        let optional = PullRequestCheck(
            name: "optional",
            status: "COMPLETED",
            conclusion: "FAILURE",
            requirement: .optional,
            link: "https://github.com/o/r/actions/runs/1/job/3",
        )
        let summary = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "https://github.com/o/r/pull/1",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "FAILURE",
            failingCheckLinks: [cancelled.link],
            checkDetails: [cancelled, optional],
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let metadata = root + "/state.json"
        let model = makeModel(metadataFile: metadata)
        model.fetchCheckLog = { check, failedStepsOnly in
            #expect(failedStepsOnly)
            if check == cancelled {
                throw GitHubClient.JobLogUnavailable()
            }
            return CheckLogDocument("optional failure")
        }
        #expect(try await model.failingLogs(for: summary) == "Cancelled or skipped checks produced no logs.")
        model.setIncludesOptionalLogs(true, for: summary)
        #expect(model.includesOptionalLogs(for: summary))
        #expect(model.includesOptionalLogs(for: self.summary(2, head: "another")) == false)
        #expect(try await model.failingLogs(for: summary) == "## optional\noptional failure")
        #expect(makeModel(metadataFile: metadata).includesOptionalLogs(for: summary))
        model.setIncludesOptionalLogs(false, for: summary)
        model.fetchCheckLog = { _, _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await model.failingLogs(for: summary) }
    }
}
