@testable import PRFeature
import SanductorData
import SanductorDomain
import Testing

/// Editing an open pull request's title and body in the form.
extension PullRequestsModelTests {
    @Test(arguments: ["## Testing\n## Checklist", "", nil])
    func `a cached selection waits for the published head and the loaded template before pinning`(
        template: String?,
    ) async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        let cached = summary(9, head: "feature", headCommit: "old")
        let current = summary(9, head: "feature", body: "Custom body", headCommit: "published")
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [cached])
        model.pullRequests.rememberSummary(repositoryPath: "/repo", summary: cached)
        model.pinDescriptionsByDefault = true
        model.fetchList = { _, _ in [cached] }
        model.fetchSummary = { _ in Issue.record("Redundant summary read before pinning"); return nil }
        model.fetchPinSummary = { _ in current }
        model.fetchPinTemplate = { _, _ in template }
        model.fetchTemplate = { _ in
            #expect(model.isResetPinned(cached) == false)
            return template
        }
        await model.reload()
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        let key = PullRequestAutomation.key(for: current.url)
        let pin = try #require(model.store.load().pullRequestAutomation[key]?.pinnedDescription)
        #expect(pin.head == "published")
        #expect(pin.template == template)
        #expect(model.selected?.body == "Custom body")
    }

    @Test
    func `default pins respect the PR's own choice across reloads and pushes`() async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 1)])
        let open = summary(9, head: "feature", headCommit: "published")
        model.fetchList = { _, _ in [open] }
        model.fetchPinTemplate = { _, _ in "## Testing" }
        await model.reload()
        #expect(model.isResetPinned(open) == false)
        model.pinDescriptionsByDefault = true
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(model.isResetPinned(open))
        let key = PullRequestAutomation.key(for: open.url)
        let pin = try #require(model.store.load().pullRequestAutomation[key]?.pinnedDescription)
        #expect(pin.head == "published")
        #expect(pin.template == "## Testing")
        #expect(await model.resetFromSingleCommit(number: 9, togglePin: true))
        await model.reload()
        #expect(model.isResetPinned(open) == false)
        #expect(await model.push())
        #expect(model.store.load().pullRequestAutomation[key]?.pinnedDescription == nil)
        #expect(await model.resetFromSingleCommit(number: 9, togglePin: true))
        model.pinDescriptionsByDefault = false
        #expect(model.isResetPinned(open))
    }

    @Test
    func `a new PR inherits the pin without resetting its submitted text`() async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.pinDescriptionsByDefault = true
        await model.reload()
        model.performCreate = { _, _, _, _, _ in "https://github.com/o/r/pull/42" }
        model.prTitle = "Keep this title"
        model.performEdit = { _, _, _ in Issue.record("Unexpected edit") }
        #expect(await model.createPullRequest())
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        let open = try #require(model.selected)
        #expect(model.isResetPinned(open))
        #expect(open.title == "Keep this title")
        model.pinDescriptionsByDefault = false
        #expect(model.isResetPinned(open) == false)
    }

    @Test
    func `one click saves the listed stack entry's sole commit and filled template`() async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.stacking.facts = { _ in
            StackFacts(stack: BranchStack(base: "main", branches: ["lower", "feature"], checkedOut: "feature"))
        }
        model.fetchList = { _, _ in [summary(9, head: "lower", body: "Old body\n\n## Checklist\n- [x] Tests")] }
        model.fetchTemplate = { _ in "## Checklist\n- [ ] Tests" }
        model.fetchCommitCount = { _, range in range == "origin/HEAD..lower" ? 1 : 2 }
        model.fetchCommitMessages = { _, range in
            range == "origin/HEAD..lower" ? ["New title\n\nNew body."] : ["Wrong commit"]
        }
        var edits = [String]()
        model.performEdit = { number, title, body in edits.append("\(number) \(title)\n\(body)") }

        await model.reload()
        let key = try #require(model.draftKey(editing: 9))
        model.store.update { metadata in
            metadata.pullRequestDrafts[key] = PullRequestFormDraft(title: "Old", body: "Draft", template: "")
        }
        #expect(model.canResetFromSingleCommit)
        #expect(await model.resetFromSingleCommit(number: 9))

        #expect(edits == ["9 New title\nNew body.\n\n## Checklist\n- [x] Tests"])
        #expect(model.selected?.title == "New title")
        #expect(model.summaries.first?.body == "New body.\n\n## Checklist\n- [x] Tests")
        #expect(model.store.load().pullRequestDrafts[key] == nil)
        #expect(model.isEditing == false)
    }

    @Test(arguments: ["tip", "published", nil] as [String?], [1, 2])
    func `command click pins only future pushes without reading or editing the local commit`(
        head: String?, count: Int,
    ) async throws {
        let model = makeModel(items: [item(branch: "feature", ahead: 1)])
        let summary = summary(9, head: "feature", body: "Original", headCommit: head)
        model.fetchList = { _, _ in [summary] }
        model.fetchPinTemplate = { _, _ in "## Testing" }
        model.fetchCommitCount = { _, _ in count }
        await model.reload()
        model.fetchTipCommit = { _ in Issue.record("Pinning read the local tip"); return nil }
        model.fetchCommitMessages = { _, _ in Issue.record("Pinning read the commit message"); return [] }
        model.performEdit = { _, _, _ in Issue.record("Pinning edited the PR") }

        #expect(await model.resetFromSingleCommit(number: 9, togglePin: true))
        let key = PullRequestAutomation.key(for: summary.url)
        let pin = try #require(model.store.load().pullRequestAutomation[key]?.pinnedDescription)
        #expect(pin.head == head)
        #expect(pin.template == (head == nil ? nil : "## Testing"))
        #expect(model.selected?.body == "Original")
        #expect(await model.resetFromSingleCommit(number: 9, togglePin: true))
        #expect(model.isResetPinned(summary) == false)
    }

    @Test(arguments: [false, true])
    func `pinning follows the published head once GitHub confirms a push`(confirmed: Bool) async {
        let model = makeModel(items: [item(branch: "feature", ahead: 1)])
        let stale = summary(9, head: "feature", checks: "SUCCESS", body: "Original", headCommit: "previous")
        model.fetchList = { _, _ in [stale] }
        model.fetchCommitCount = { _, _ in 1 }
        model.performEdit = { _, _, _ in Issue.record("Pinning edited the PR") }
        await model.reload()
        #expect(await model.push())
        #expect(model.pushDoneTitle == "Pushed")
        #expect(model.selected?.headCommit == "tip")
        model.pullRequests.rememberSummary(repositoryPath: model.repository.path, summary: stale)
        model.repaintFromCache()
        #expect(model.selected?.headCommit == "tip")
        #expect(model.selected?.checks == "PENDING")
        if confirmed {
            for head in ["tip", "collaborator"] {
                model.pullRequests.rememberSummary(
                    repositoryPath: model.repository.path,
                    summary: summary(9, head: "feature", headCommit: head),
                )
            }
            model.repaintFromCache()
            #expect(model.selected?.headCommit == "collaborator")
        }
        #expect(await model.resetFromSingleCommit(number: 9, togglePin: true))
        let key = PullRequestAutomation.key(for: stale.url)
        let pin = model.store.load().pullRequestAutomation[key]?.pinnedDescription
        #expect(pin?.head == (confirmed ? "collaborator" : "tip"))
    }

    @Test(arguments: ["- [x] Tested", "- [X] Tested", "Different checklist", "No template"])
    func `quick reset preserves a filled opening checkbox or leaves the PR intact`(opening: String) async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        let original = "Old description\n\n" + opening
        model.fetchList = { _, _ in [summary(9, head: "feature", body: original)] }
        model.fetchTemplate = { _ in opening == "No template" ? nil : "- [ ] Tested" }
        model.fetchCommitCount = { _, _ in 1 }
        model.fetchCommitMessages = { _, _ in ["New title\n\nNew description"] }
        var saved: String?
        model.performEdit = { _, _, body in saved = body }
        await model.reload()
        let succeeded = await model.resetFromSingleCommit(number: 9)

        if opening == "Different checklist" {
            #expect(succeeded == false)
            #expect(saved == nil)
            #expect(model.selected?.body == original)
        } else {
            #expect(succeeded)
            #expect(saved == (opening == "No template" ? "New description" : "New description\n\n" + opening))
        }
    }

    @Test(arguments: [0, 1, 2])
    func `quick reset requires one commit on the open PR's own branch`(count: Int) async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchCommitCount = { _, _ in count }
        model.fetchList = { _, _ in [summary(9, head: "feature")] }
        await model.reload()
        #expect(model.canResetFromSingleCommit == (count == 1))
        model.selected = summary(10, head: "another")
        #expect(model.canResetFromSingleCommit == false)
        model.selected = summary(9, head: "feature", state: "MERGED")
        #expect(model.canResetFromSingleCommit == false)
        model.scope = .open
        model.selected = summary(11, head: "feature")
        #expect(model.canResetFromSingleCommit == false)
    }

    @Test
    func `quick reset rechecks the count before saving`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        model.fetchCommitCount = { _, _ in 1 }
        model.fetchList = { _, _ in [summary(9, head: "feature")] }
        await model.reload()
        #expect(model.canResetFromSingleCommit)
        model.fetchCommitCount = { _, _ in 2 }
        model.fetchCommitMessages = { _, _ in ["A non-merge commit"] }
        model.performEdit = { _, _, _ in Issue.record("A second commit must prevent the edit") }
        #expect(await model.resetFromSingleCommit(number: 9))
        #expect(model.canResetFromSingleCommit == false)
        #expect(model.selected?.title == "Title 9")
    }

    @Test
    func `editing fills the form from the pull request and saves it back`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        await model.reload()
        let open = PullRequestSummary(
            number: 9,
            title: "Add the feature",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "",
            checks: "SUCCESS",
            baseBranch: "main",
            state: "OPEN",
            body: "What it did.",
        )
        model.summaries = [open]
        model.selected = open
        var saved = [(Int, String, String)]()
        model.performEdit = { number, title, body in saved.append((number, title, body)) }

        model.beginEditing()
        #expect(model.isEditing)
        #expect(model.prTitle == "Add the feature")
        #expect(model.prBody == "What it did.")

        // Bringing the description up to date with what was pushed.
        model.prTitle = "Add the feature and its tests"
        model.prBody = "What it did, and the tests that pin it."
        #expect(await model.saveEdits())
        #expect(saved.count == 1)
        #expect(saved.first?.1 == "Add the feature and its tests")
        #expect(saved.first?.2 == "What it did, and the tests that pin it.")
        // The pane and the row say the new words at once, and the
        // form is out of the way.
        #expect(model.selected?.title == "Add the feature and its tests")
        #expect(model.summaries.first?.body == "What it did, and the tests that pin it.")
        #expect(model.isEditing == false)
    }

    @Test
    func `a body opened with the template is edited in two fields and saved as one`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        await model.reload()
        model.hasTemplate = true
        model.originalTemplate = "## Checklist\n- [ ] Tests"
        model.selected = summary(9, head: "feature", body: "What it did.\n\n## Checklist\n- [x] Tests")
        var saved = [String]()
        model.performEdit = { _, _, body in saved.append(body) }

        // The template is found by its first line, boxes ticked and
        // all, and edited where it was filled in.
        model.beginEditing()
        #expect(model.editsTemplate)
        #expect(model.prBody == "What it did.")
        #expect(model.prTemplate == "## Checklist\n- [x] Tests")

        model.prBody = "What it did, in full."
        model.prTemplate = "## Checklist\n- [x] Tests\n- [x] Docs"
        #expect(await model.saveEdits())
        #expect(saved == ["What it did, in full.\n\n## Checklist\n- [x] Tests\n- [x] Docs"])

        // A description using the template's own heading keeps it:
        // the template was appended last, so the last such line is
        // where it starts.
        model.selected = summary(11, head: "feature", body: "## Checklist\nMine.\n\n## Checklist\n- [x] Tests")
        model.beginEditing()
        #expect(model.prBody == "## Checklist\nMine.")
        #expect(model.prTemplate == "## Checklist\n- [x] Tests")
        model.cancelEditing()

        // A body opened without the template is all body, and saves
        // as it reads.
        model.selected = summary(10, head: "feature", body: "Just words.")
        model.beginEditing()
        #expect(model.editsTemplate == false)
        #expect(model.prBody == "Just words.")
        #expect(model.prTemplate.isEmpty)
        #expect(await model.saveEdits())
        #expect(saved.last == "Just words.")
    }

    @Test(arguments: ["<!-- Only tick a checkbox once you've done it. -->", "- [ ] Tests", "* [ ] Tests"])
    func `a repeated template separator keeps the checklist and disclosure together`(opening: String) async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        await model.reload()
        model.hasTemplate = true
        model.originalTemplate = """
        -----

        \(opening)

        - [ ] Have you followed our Contributing guidelines?

        -----

        - [ ] I did not use AI/LLM to create this PR, or I disclosed the tool/model below.

        <!-- If AI was used, explain below how it was used and how you verified the changes. -->

        -----
        """
        let filled = model.originalTemplate.replacing("[ ]", with: "[x]")
        let description = "What it did.\n\n-----\n\nWhy it changed."
        let body = description + "\n\n" + filled
        model.selected = summary(9, head: "feature", body: body)
        var saved: String?
        model.performEdit = { _, _, body in saved = body }

        model.beginEditing()
        #expect(model.editsTemplate)
        #expect(model.prBody == description)
        #expect(model.prTemplate == filled)
        #expect(await model.saveEdits())
        #expect(saved == body)

        model.selected = summary(10, head: "feature", body: description)
        model.beginEditing()
        #expect(model.editsTemplate == false)
        #expect(model.prBody == description)
        #expect(model.prTemplate.isEmpty)
    }

    @Test
    func `a template opening must match a whole line`() {
        #expect(PullRequestFormDraft.splitTemplate(
            from: "Description.\n\n## Checklist notes\nMy own notes.",
            template: "## Checklist\n- [ ] Tests",
        ) == nil)
    }

    @Test(arguments: ["Verified the changes.", "Describe the changes."])
    func `an edited first section keeps the whole template apart`(verification: String) throws {
        let template = "-----\n\nDescribe the changes.\n\n-----\n\nDescribe the verification.\n\n-----"
        let filled = "-----\n\nUpdated the page copy.\n\n-----\n\n" + verification + "\n\n-----"
        let description = "What it did.\n\n-----\n\nWhy it changed."
        let body = description + "\n\n" + filled
        let split = try #require(PullRequestFormDraft.splitTemplate(from: body, template: template))

        #expect(split.body == description)
        #expect(split.template == filled)
        #expect(PullRequestFormDraft.joined(body: split.body, template: split.template) == body)
        #expect(PullRequestFormDraft.splitTemplate(from: description + "\n\n-----", template: template) == nil)
    }

    @Test
    func `cancelling an edit changes nothing, and a blank title cannot save`() async {
        let model = makeModel(items: [item(branch: "feature", ahead: 0)])
        await model.reload()
        let open = PullRequestSummary(
            number: 9,
            title: "Add the feature",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "",
            checks: "SUCCESS",
            baseBranch: "main",
            state: "OPEN",
            body: "What it did.",
        )
        model.selected = open
        var saves = 0
        model.performEdit = { _, _, _ in saves += 1 }

        model.beginEditing()
        model.prTitle = ""
        #expect(await model.saveEdits() == false)
        #expect(saves == 0)

        model.prTitle = "Something else"
        model.cancelEditing()
        #expect(model.isEditing == false)
        #expect(model.selected?.title == "Add the feature")
        #expect(saves == 0)
    }
}
