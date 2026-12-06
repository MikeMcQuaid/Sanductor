import Foundation

/// Sanductor's editable instructions. The original four briefs retain their preference keys.
public struct BuiltInPrompt: Hashable, Sendable {
    // MARK: Public

    public enum Group: String, CaseIterable, Sendable {
        case github = "GitHub sessions"
        case drafting = "On-device drafting"
        case review = "Reviews"
        case feedback = "Feedback"
        case autofix = "Autofix"

        // MARK: Public

        public var prompts: [BuiltInPrompt] {
            switch self {
            case .github:
                [.issue, .pullRequest, .discussion, .advisory]

            case .drafting:
                [.branchName, .commitMessage, .pullRequestDescription, .filledTemplate]

            case .review:
                [.localReview, .reviewInput, .codeRabbit]

            case .feedback:
                [.guidance, .localFindings, .copyLocal, .copyRemote, .fileHandoff, .stack, .remoteStack]

            case .autofix:
                [
                    .localFix, .remoteFix, .commit, .fixOpening, .commitOpening, .rebase, .result,
                    .existingWork, .failedCI, .queueCI, .findingIDs,
                ]
            }
        }
    }

    public let title: String
    public let usage: String
    public let model: PromptModelSource
    public let defaultText: String

    public var key: String {
        "feedbackPrompt." + title
    }

    public var placeholders: [String] {
        Set(defaultText.matches(of: Self.fieldPattern).map { String($0.0) }).sorted()
    }

    /// Attach the shared response guidance when copying raw conversations and check logs.
    public static func copiedFeedback(_ text: String) -> String {
        if text.isEmpty {
            ""
        } else {
            text + "\n\n" + guidance.text()
        }
    }

    public func displayTitle(for text: String) -> String {
        if text == defaultText {
            title + " (default)"
        } else {
            title
        }
    }

    /// Fields this particular template can substitute, including repeated references.
    public func fieldRanges(in text: String) -> [Range<String.Index>] {
        let allowed = placeholders
        return text.matches(of: Self.fieldPattern).compactMap { match in
            allowed.contains(String(match.0)) ? match.range : nil
        }
    }

    public func text(defaults: UserDefaults = .standard) -> String {
        text(overriding: defaults.string(forKey: key))
    }

    /// Previews and deliveries both fall back to the built-in text for an empty override.
    public func text(overriding stored: String?) -> String {
        guard let stored,
              stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else {
            return defaultText
        }

        return stored
    }

    /// Substitute only original placeholders. Omit a paragraph when all its fields are empty.
    public func render(_ values: [String: String], defaults: UserDefaults = .standard) -> String {
        text(defaults: defaults)
            .components(separatedBy: "\n\n")
            .compactMap { paragraph -> String? in
                let fields = paragraph.matches(of: Self.fieldPattern)
                guard fields.isEmpty || fields.contains(where: { values[String($0.1)]?.isEmpty != true }) else {
                    return nil
                }

                return paragraph.replacing(Self.fieldPattern) { values[String($0.1)] ?? String($0.0) }
            }
            .joined(separator: "\n\n")
    }

    // MARK: Private

    private static var fieldPattern: Regex<(Substring, Substring)> {
        /\{\{(\w+)\}\}/
    }
}
