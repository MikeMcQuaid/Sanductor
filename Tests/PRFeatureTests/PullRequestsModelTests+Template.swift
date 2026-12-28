import Foundation
@testable import PRFeature
import SanductorData
import Testing

extension PullRequestsModelTests {
    @Test
    func `filling the three sections puts the description under its heading exactly once`() async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchTemplate = { _ in Self.sectionTemplate }
        model.fetchCommitMessages = { _, _ in ["Fix search\n\nInclude hidden files."] }
        model.store.update { $0.sessionsByWorktree[worktreesPath + "/feature"] = "sanductor--repo--feature--codex" }
        model.launchChoices = { _ in LaunchChoices(models: ["gpt-test"], defaultEffort: "high") }
        var sent = ""
        model.performCreate = { _, _, body, _, _ in
            sent = body
            return "https://example.invalid/pull/1"
        }
        await model.reload()
        #expect(model.templateUnedited)
        model.tickTemplateBoxes()
        let filled = model.prTemplate
        model.tickTemplateBoxes()
        #expect(model.prTemplate == filled)
        #expect(model.templateUnedited == false)
        #expect(await model.createPullRequest())
        #expect(sent.hasPrefix("## What changed and why?\n\nInclude hidden files.\n\n## How did you test it?"))
        #expect(sent.contains("Local review and testing.\n\n## AI disclosure (required)"))
        #expect(sent.contains("- [x] I didn’t use AI for this PR"))
        #expect(sent.components(separatedBy: "Codex with GPT Test at High effort").count == 2)

        let opened = summary(1, head: "feature", body: sent)
        model.selected = opened
        model.beginEditing()
        #expect(model.prBody == "Include hidden files.")
        #expect(model.prTemplate == filled)
        let reset = try PullRequestFormDraft.resetText(
            message: "Fix search\n\nShow all files.", summary: opened, template: Self.sectionTemplate,
        )
        #expect(reset.body == sent.replacing("Include hidden files.", with: "Show all files."))
    }

    @Test
    func `generating from a subject alone keeps the recorded disclosure and the model's test details`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchTemplate = { _ in Self.sectionTemplate }
        model.fetchCommitMessages = { _, _ in ["Fix search"] }
        model.store.update { $0.sessionsByWorktree[worktreesPath + "/feature"] = "sanductor--repo--feature--claude" }
        model.launchChoices = { _ in LaunchChoices(models: ["fable"]) }
        model.fillTemplate = { _, template in
            #expect(template.contains("AI disclosure") == false)
            return "## How did you test it?\n\nRan the search tests."
        }
        await model.reload()
        #expect(await model.generateDescription(replacing: true))
        #expect(model.prBody == "Fix search")
        #expect(model.prTemplate.contains("Ran the search tests.\n\n## AI disclosure (required)"))
        #expect(model.prTemplate.contains("Claude with Fable"))
    }

    @Test
    func `an unknown agent leaves the disclosure for the author`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchTemplate = { _ in Self.sectionTemplate }
        await model.reload()
        model.tickTemplateBoxes()
        #expect(model.prTemplate.contains("Local review and testing."))
        #expect(model.prTemplate.contains("- [ ] I didn’t use AI for this PR"))
    }

    @Test
    func `filling keeps the author's testing and disclosure answers`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchTemplate = { _ in Self.sectionTemplate }
        model.store.update { $0.sessionsByWorktree[worktreesPath + "/feature"] = "sanductor--repo--feature--claude" }
        model.launchChoices = { _ in LaunchChoices() }
        await model.reload()
        model.prTemplate = model.prTemplate
            .replacing("<!-- Describe tests. -->", with: "Ran script/test.")
            .replacing("<!-- Name tools and models. -->", with: "I reviewed Claude's patch.")
        let written = model.prTemplate
        model.tickTemplateBoxes()
        #expect(model.prTemplate == written.replacing("[ ]", with: "[x]"))
    }

    private static let sectionTemplate = """
    ## What changed and why?

    <!-- Describe the problem. -->

    ## How did you test it?

    <!-- Describe tests. -->
    <!-- Include screenshots if relevant. -->

    ## AI disclosure (required)

    - [ ] I didn’t use AI for this PR or I’ve disclosed its use below.

    <!-- Name tools and models. -->
    """
}
