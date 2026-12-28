import AppKit
@testable import DashboardFeature
import SanductorDomain
import SwiftUI
import Testing

extension SessionNavigationTests {
    @Test
    func `a kept merged worktree moves to Done and can return to cleanup`() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = Fixture.item("feature", repository: fixture.repository).with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, paneID: "pane",
        ))
        model.groups[0].items.append(item)
        rememberMerge(7, for: item, in: model)
        model.cacheSidebar(model.groups)
        #expect(try donePixels(for: item, in: model).isEmpty)
        let completedTurn = AgentSession(
            name: "session", agent: .codexCLI, status: .running, activity: .done, lastActivityAt: .distantFuture,
        )
        let completed = item.with(session: completedTurn)
        #expect(try donePixels(for: completed, in: model).isEmpty)
        #expect(model.sidebarStatus(for: completed) == .merged)
        #expect(model.sidebarStatus(for: item) == .merged)
        model.setKeepAfterMerge(true, for: item, number: 7)
        #expect(model.sidebarStatus(for: item) == .done)
        let done = try donePixels(for: item, in: model)
        #expect(done.isEmpty == false)
        #expect(try donePixels(for: completed, in: model) == done)
        #expect(model.sidebarStatus(for: item.with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, activity: .working, lastActivityAt: .distantFuture,
        ))) == .working)
        #expect(model.publishedSidebar.first?.entries.first?.status == .done)
        #expect(model.batchItems(for: .cleanUp, in: [item]).isEmpty)
        #expect(await model.cleanUp(item: item) == .unverified)
        let relaunched = Fixture(root: fixture.root)
        defer { relaunched.close() }
        #expect(relaunched.model.sidebarStatus(for: item) == .done)
        #expect(model.keepUnfinishedStack(["upper"], for: item) == .unfinishedStack(["upper"]))
        #expect(model.sidebarStatus(for: item) == .partiallyMerged)
        model.derivedStacks[item.id] = nil
        model.setKeepAfterMerge(false, for: item, number: 7)
        #expect(model.sidebarStatus(for: item) == .merged)
        #expect(try donePixels(for: item, in: model).isEmpty)
        #expect(model.batchItems(for: .cleanUp, in: [item]) == [item])

        model.setKeepAfterMerge(true, for: item, number: 7)
        rememberMerge(nil, for: item, in: model)
        #expect(model.batchItems(for: .cleanUp, in: [item]).isEmpty)
        rememberMerge(8, for: item, in: model)
        #expect(model.sidebarStatus(for: item) == .merged)
        model.setKeepAfterMerge(true, for: item, number: 7)
        rememberMerge(nil, for: item, in: model)
        #expect(model.batchItems(for: .cleanUp, in: [item]) == [item])
    }

    @Test(arguments: [false, true])
    func `an idle kept worktree shows unfinished branches even after its merge ages out`(expired: Bool) {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = Fixture.item("lower", repository: fixture.repository)
        model.groups[0].items.append(item)
        rememberMerge(7, for: item, in: model)
        model.setKeepAfterMerge(true, for: item, number: 7)
        if expired {
            rememberMerge(7, for: item, in: model, closedAt: .distantPast)
        }
        #expect((model.pullRequest(for: item) == nil) == expired)
        let idle = item.with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, activity: .idle, lastActivityAt: .distantFuture,
        ))
        #expect(model.sidebarStatus(for: idle) == .done)
        #expect(model.keepUnfinishedStack(["upper"], for: idle) == .unfinishedStack(["upper"]))
        #expect(model.unfinishedMergeBranches(for: idle) == ["upper"])
        #expect(model.sidebarStatus(for: idle) == .partiallyMerged)
        #expect(model.sidebarStatus(for: item) == .partiallyMerged)
        #expect(model.sidebarStatus(for: item.with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, activity: .working, lastActivityAt: .distantFuture,
        ))) == .working)
        model.workBlocks = [WorkBlock(target: SidebarTarget(item.worktree), scope: .branch, dependency: .note("Wait"))]
        #expect(model.sidebarStatus(for: idle) == .blocked)
    }

    @Test(arguments: [("trunk", "trunk"), (nil, "trunk"), ("trunk", "release")])
    func `a fork PR from the default branch cannot put a standalone PR in a stack`(
        defaultBranch: String?, forkBase: String,
    ) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = try #require(model.groups.first?.items.first).renamed(branch: "feature")
        model.groups = [RepositoryGroup(repository: fixture.repository, items: [item], defaultBranch: defaultBranch)]
        func summary(_ number: Int, head: String, base: String) -> PullRequestSummary {
            PullRequestSummary(
                number: number,
                title: head,
                url: "",
                headBranch: head,
                mergeable: "",
                reviewDecision: "",
                checks: "",
                baseBranch: base,
            )
        }
        model.pullRequests.rememberListing(
            repositoryPath: fixture.repository.path,
            scope: .open,
            summaries: [summary(1, head: "trunk", base: forkBase), summary(2, head: "feature", base: "trunk")],
        )
        #expect(model.stackStanding(for: item) == StackStanding(position: 1, height: 1, base: "trunk"))
    }

    @Test
    func `a merged PR with unfinished stack branches keeps the row out of Merged`() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = try #require(model.groups.first?.items.first)
        let branch = item.worktree.branch
        rememberMerge(7, for: item, in: model)
        #expect(model.keepUnfinishedStack(["upper"], for: item) == .unfinishedStack(["upper"]))
        #expect(model.unfinishedMergeBranches(for: item) == ["upper"])
        #expect(model.sidebarStatus(for: item) == .partiallyMerged)
        model.derivedStacks[item.worktree.path] = BranchStack(base: "trunk", branches: [branch], checkedOut: branch)
        #expect(model.unfinishedMergeBranches(for: item).isEmpty)
        #expect(model.sidebarStatus(for: item) == .merged)
    }

    private func donePixels(for item: WorktreeItem, in model: DashboardModel) throws -> IndexSet {
        let minimumOpacity = 0.5
        let minimumGreenDifference = 0.2
        let row = DashboardView(model: model).rowLabel(for: item)
        let bitmap = try NSBitmapImageRep(cgImage: #require(ImageRenderer(content: row).cgImage))
        return IndexSet((0 ..< bitmap.pixelsWide * bitmap.pixelsHigh).filter { index in
            guard let pixel = bitmap.colorAt(x: index % bitmap.pixelsWide, y: index / bitmap.pixelsWide)?
                .usingColorSpace(.sRGB)
            else {
                return false
            }

            return pixel.alphaComponent > minimumOpacity
                && pixel.greenComponent > max(pixel.redComponent, pixel.blueComponent) + minimumGreenDifference
        })
    }

    private func rememberMerge(
        _ number: Int?, for item: WorktreeItem, in model: DashboardModel, closedAt: Date = .now,
    ) {
        let summary = number.map { value in
            PullRequestSummary(
                number: value,
                title: "Lower",
                url: "",
                headBranch: item.worktree.branch,
                mergeable: "",
                reviewDecision: "",
                checks: "",
                state: "MERGED",
                closedAt: closedAt,
            )
        }
        model.pullRequests.rememberBranchSummary(
            summary, repositoryPath: item.worktree.repositoryPath, branch: item.worktree.branch,
        )
    }

    @Test(arguments: [false, true])
    func `the sidebar uses GitHub positions and includes unpublished branches`(unpublished: Bool) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let item = try #require(fixture.model.groups.first?.items.first)
        if unpublished {
            fixture.model.derivedStacks[item.worktree.path] = BranchStack(
                base: "trunk", branches: ["bottom", "middle", "main", "upper", "unpushed"], checkedOut: "main",
            )
        }
        fixture.model.store.update { metadata in
            metadata.pullRequestCache[fixture.repository.path + "#main"] = PullRequestSummary(
                number: 7,
                title: "Work",
                url: "",
                headBranch: "main",
                mergeable: "",
                reviewDecision: "",
                checks: "",
                baseBranch: "middle",
                stackStanding: StackStanding(position: 3, height: 4, base: "middle"),
            )
        }
        #expect(fixture.model.stackStanding(for: item)
            == StackStanding(position: 3, height: unpublished ? 5 : 4, base: "middle"))
    }
}
