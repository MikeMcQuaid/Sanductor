import AppKit
@testable import PRFeature
import SanductorData
import SanductorDomain
import SwiftUI
import Testing

/// How the tab presents a pull request's checks.
extension PullRequestsModelTests {
    @Test
    func `scrolling completed checks mounts no idle progress indicators`() throws {
        var pullRequest = summary(7, head: "feature")
        pullRequest.checkDetails = (1 ... 160).map { job in
            PullRequestCheck(
                name: "Job " + String(job),
                status: "COMPLETED",
                conclusion: job.isMultiple(of: 4) ? "FAILURE" : "SUCCESS",
                requirement: .required,
                link: "https://github.com/o/r/actions/runs/1/job/" + String(job),
                startedAt: Date(timeIntervalSince1970: 100),
                completedAt: Date(timeIntervalSince1970: 200),
            )
        }
        let pane = PullRequestChecksView(model: makeModel(), summary: pullRequest, filter: .init())
        let host = NSHostingView(rootView: pane)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 360), styleMask: [], backing: .buffered, defer: false,
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        let scroll = try #require(descendants(host).compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        let views = descendants(host)
        #expect(views.contains { $0.toolTip == "Copy the log for Job 160" })
        #expect(views.count { $0 is NSProgressIndicator } == 0)
    }

    @Test
    func `a push paints the pull request's checks pending at once`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 1)])
        let green = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "APPROVED",
            checks: "FAILURE",
            failingCheckLinks: ["https://github.com/o/r/actions/runs/1"],
            baseBranch: "main",
            state: "OPEN",
            headCommit: "old",
        )
        model.pullRequests.rememberBranchSummary(green, repositoryPath: model.repository.path, branch: "feature")
        // GitHub takes a minute to see the commits, and a listing
        // fetched inside it still says what the old run did.
        model.fetchList = { _, _ in [green] }
        await model.reload()

        // The row and the pane say pending now, and go on saying it
        // through a stale reload.
        #expect(await model.push())
        #expect(model.selected?.checks == "PENDING")
        #expect(model.selected?.hasFailingChecks == false)
        #expect(model.summaries.first?.checks == "PENDING")

        await model.reload(keepingSelection: true)
        #expect(model.selected?.headCommit == "tip")
        #expect(model.selected?.checks == "PENDING")

        // GitHub has caught up with the exact commit sent.
        let caughtUp = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "APPROVED",
            checks: "SUCCESS",
            baseBranch: "main",
            state: "OPEN",
            headCommit: "tip",
        )
        model.fetchList = { _, _ in [caughtUp] }
        model.pullRequests.invalidateListings(repositoryPath: model.repository.path)
        await model.reload(keepingSelection: true)
        #expect(model.summaries.first?.checks == "SUCCESS")
    }
}
