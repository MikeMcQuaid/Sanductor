import AppKit
@testable import DashboardFeature
import PDFKit
import SanductorDomain
import SwiftUI
import Testing

/// Renders real views to PNGs under `.build/shots` so the UI is
/// reviewable without a display.
@MainActor
struct SnapshotTests {
    // MARK: Internal

    @Test(arguments: [false, true])
    func `only a worktree being removed replaces its error with cleanup progress`(placeholder: Bool) throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let error = "Git could not read the worktree"
        let item = WorktreeItem(
            worktree: Worktree(
                repositoryName: fixture.repository.name,
                repositoryPath: fixture.repository.path,
                branch: "merged",
                path: fixture.root + (placeholder ? "/.pending/merged" : "/merged"),
            ),
            session: nil,
            isDirty: true,
            aheadOfUpstream: nil,
            configurationError: error,
        )
        let dashboard = DashboardView(model: fixture.model)
        func renderedText() throws -> String {
            let data = NSMutableData()
            let consumer = try #require(CGDataConsumer(data: data))
            let context = try #require(unsafe CGContext(consumer: consumer, mediaBox: nil, nil))
            context.beginPDFPage(nil)
            ImageRenderer(content: dashboard.rowLabel(for: item)).render { _, draw in draw(context) }
            context.endPDFPage()
            context.closePDF()
            return try #require(PDFDocument(data: data as Data)?.string)
        }

        #expect(try renderedText().contains(error))
        fixture.model.deletingPaths.insert(item.id)
        let busy = try renderedText()
        #expect(busy.contains("Cleaning up…") == (placeholder == false))
        #expect(busy.contains(error) == placeholder)
        fixture.model.deletingPaths.remove(item.id)
        #expect(try renderedText().contains(error))
    }

    @Test
    func `renders the worktree row to an inspectable image`() throws {
        let item = WorktreeItem(
            worktree: Worktree(
                repositoryName: "Sanductor",
                repositoryPath: "/tmp/Sanductor",
                branch: "agent/fix-crash",
                path: "/tmp/worktrees/1234/agent-fix-crash",
            ),
            session: AgentSession(
                name: "sanductor--sanductor--agent-fix-crash--claude",
                agent: .claudeCode,
                status: .running,
            ),
            isDirty: true,
            aheadOfUpstream: 2,
            aheadOfDefault: 3,
            behindDefault: 1,
        )
        let pullRequest = PullRequestSummary(
            number: 12,
            title: "Fix crash",
            url: "https://github.com/MikeMcQuaid/Sanductor/pull/12",
            headBranch: "agent/fix-crash",
            mergeable: "MERGEABLE",
            reviewDecision: "",
            checks: "SUCCESS",
        )
        let width: CGFloat = 320
        let view = WorktreeRowView(
            item: item,
            status: .needsPush,
            pullRequest: pullRequest,
            standing: StackStanding(position: 1, height: 1),
            load: nil,
            feedbackStatus: "Running · Waiting for required CI",
            failure: nil,
        )
        .frame(width: width)
        .padding()

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width > 0)

        try Self.write(image, name: "worktree-row")
    }

    // MARK: Private

    private static func write(_ image: CGImage, name: String) throws {
        let directory = FileManager.default.currentDirectoryPath + "/.build/shots"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let representation = NSBitmapImageRep(cgImage: image)
        let png = try #require(representation.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory + "/" + name + ".png"))
    }
}
