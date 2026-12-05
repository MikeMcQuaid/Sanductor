import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

@MainActor
struct BuiltInPromptTests {
    @Test
    func `each built-in prompt has a private editable setting and blank text uses the default`() throws {
        let suite = "feedback-prompts-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prompts = BuiltInPrompt.Group.allCases.flatMap(\.prompts)
        #expect(Set(prompts.map(\.key)).count == prompts.count)
        #expect([BuiltInPrompt.localReview, .localFix, .remoteFix, .commit].map(\.key) == [
            "feedbackPrompt.Local review", "feedbackPrompt.Local fix and commit",
            "feedbackPrompt.GitHub fix and commit", "feedbackPrompt.Commit unfinished fixes",
        ])
        for kind in prompts {
            #expect(PortableSettings.isPrivate(kind.key))
            #expect(kind.text(defaults: defaults) == kind.defaultText)
            #expect(kind.displayTitle(for: kind.text(defaults: defaults)) == kind.title + " (default)")
            defaults.set("Custom " + kind.title, forKey: kind.key)
        }
        for kind in prompts {
            #expect(kind.text(defaults: defaults) == "Custom " + kind.title)
            #expect(kind.displayTitle(for: kind.text(defaults: defaults)) == kind.title)
            defaults.set(" \n\t", forKey: kind.key)
            #expect(kind.text(defaults: defaults) == kind.defaultText)
        }
    }

    @Test
    func `library entries describe when they run and distinguish reviewers from sessions and copies`() {
        let prompts = BuiltInPrompt.Group.allCases.flatMap(\.prompts)
        #expect(prompts.allSatisfy { $0.usage.isEmpty == false && $0.usage.contains("\n") == false })
        #expect(BuiltInPrompt.Group.github.prompts.allSatisfy { $0.model == .launch })
        #expect(BuiltInPrompt.Group.drafting.prompts.allSatisfy { $0.model == .onDevice })
        #expect(BuiltInPrompt.Group.review.prompts == [.localReview, .reviewInput, .codeRabbit])
        #expect(BuiltInPrompt.reviewInput.model == .reviewer)
        #expect(BuiltInPrompt.codeRabbit.model == .codeRabbit)
        #expect(BuiltInPrompt.localFix.model == .session)
        #expect(BuiltInPrompt.copyRemote.model == .clipboard)
        #expect(BuiltInPrompt.fileHandoff.model == .sessionOrClipboard)
    }

    @Test
    func `edited launch templates preserve literal fields in GitHub text and omit empty context`() throws {
        let suite = "launch-prompt-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prompt = BuiltInPrompt.pullRequest
        defaults.set("PR {{number}}: {{title}}\n\n{{body}}\n\nUser notes: {{context}}", forKey: prompt.key)
        let body = "First line\n\n{{title}} and $KEY"
        #expect(prompt.render(["number": "9", "title": "{{body}}", "body": body, "context": ""], defaults: defaults)
            == "PR 9: {{body}}\n\n" + body)
    }
}
