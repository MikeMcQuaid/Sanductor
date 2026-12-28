import SanductorDomain

public extension PullRequestFormDraft {
    /// The form edits the answer to this question as its body.
    static let changesQuestion = "What changed and why?"
    /// The first heading in the remaining template field.
    static let testingHeading = "## How did you test it?"
    /// The section answered from the worktree's agent.
    static let disclosureHeading = "## AI disclosure (required)"

    /// In a three-section template the first answer is the form's Body field.
    static func sections(in text: String) -> (body: String, template: String)? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard let first = lines.first, first == "## " + changesQuestion,
              let testing = lines.last(where: { $0 == testingHeading }),
              lines.contains(where: { $0.startIndex > testing.startIndex && $0 == disclosureHeading })
        else {
            return nil
        }

        let body = text[first.endIndex ..< testing.startIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        return (body, String(text[testing.startIndex...]))
    }

    /// The body as it was opened, taken apart again: what was
    /// written, then the template after an empty line. The template
    /// is found by its first line, since ticking its boxes and
    /// filling its sections leaves the rest of it changed, at the
    /// last place that whole line matches: the template was appended
    /// after the words, so a description using the same heading
    /// itself keeps it. Repeated separators are counted back from
    /// the last match, keeping edited sections and the closing rule.
    static func splitTemplate(from body: String, template: String) -> (body: String, template: String)? {
        if sections(in: template) != nil {
            return sections(in: body)
        }

        func marker(_ line: Substring) -> String {
            String(line).replacing(/^([ \t]*(?:[-*+]|[0-9]+[.)])[ \t]+)\[[xX]\](?=[ \t]|$)/) { $0.1 + "[ ]" }
        }

        let lines = template.split(whereSeparator: \.isNewline).map(marker)
        guard let first = lines.first(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }),
              let start = body.split(whereSeparator: \.isNewline)
                  .filter({ marker($0) == first })
                  .dropLast(lines.count(where: { $0 == first }) - 1)
                  .last?
                  .startIndex
        else {
            return nil
        }

        let written = body[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
        return (written, String(body[start...]))
    }

    /// The body and the template as GitHub gets them: the template
    /// after an empty line, or the body alone when there is none.
    static func joined(body: String, template: String, originalTemplate: String = "") -> String {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = sections(in: originalTemplate) == nil ? "" : "## " + changesQuestion + "\n\n"
        return prefix + body + (trimmed.isEmpty ? "" : "\n\n" + trimmed)
    }

    /// Splits one commit message into the form's title and body.
    /// The body comes back unwrapped: commit messages are wrapped by
    /// hand to a narrow column, and a pull request reflows its own
    /// text, so the hand-wrapping reads as broken bullets there.
    static func description(splitFromMessage message: String, template: String = "") -> (title: String, body: String) {
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false)
        let title = lines.first.map(String.init) ?? ""
        let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, body.isEmpty && sections(in: template) != nil ? title : Wrapping.unwrapped(body))
    }

    /// Rebuilds the description from a commit, preserving the completed template.
    static func resetText(
        message: String, summary: PullRequestSummary, template: String?,
    ) throws -> (title: String, body: String) {
        let description = description(splitFromMessage: message, template: template ?? "")
        let filled = template.flatMap { splitTemplate(from: summary.body ?? "", template: $0)?.template }
        guard template?.isEmpty != false || filled != nil else {
            throw SessionServiceError("Could not locate the repository template in PR #" + String(summary.number) +
                ". Review it in Edit PR.")
        }

        let body = joined(body: description.body, template: filled ?? "", originalTemplate: template ?? "")
        return (description.title, body)
    }
}
