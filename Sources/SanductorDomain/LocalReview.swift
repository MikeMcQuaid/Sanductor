import Foundation

/// The latest local review and the user's response to its findings.
public struct LocalReview: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    public init(reviewer: AgentKind, snapshot: String, revision: String, threads: [ReviewThread]) {
        self.reviewer = reviewer
        self.snapshot = snapshot
        self.revision = revision
        self.threads = threads
    }

    /// Gives legacy reviews an identity that their next save preserves.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runID = try container.decodeIfPresent(String.self, forKey: .runID) ?? UUID().uuidString
        reviewer = try container.decode(AgentKind.self, forKey: .reviewer)
        snapshot = try container.decode(String.self, forKey: .snapshot)
        revision = try container.decode(String.self, forKey: .revision)
        repositoryPath = try container.decodeIfPresent(String.self, forKey: .repositoryPath)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        pullRequestURL = try container.decodeIfPresent(String.self, forKey: .pullRequestURL)
        headRepository = try container.decodeIfPresent(String.self, forKey: .headRepository)
        threads = try container.decode([ReviewThread].self, forKey: .threads)
        feedback = try container.decode([String: ReviewFeedback].self, forKey: .feedback)
        commentary = try container.decode(String.self, forKey: .commentary)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        input = try container.decodeIfPresent(String.self, forKey: .input)
        output = try container.decodeIfPresent(String.self, forKey: .output)
        diagnostics = try container.decodeIfPresent(String.self, forKey: .diagnostics)
        failure = try container.decodeIfPresent(String.self, forKey: .failure)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
    }

    // MARK: Public

    /// Identifies one review run, including repeated reviews of unchanged code.
    public var runID: String? = UUID().uuidString
    public let reviewer: AgentKind
    public let snapshot: String
    public let revision: String
    public var repositoryPath: String?
    public var branch: String?
    public var pullRequestURL: String?
    public var headRepository: String?
    public var threads: [ReviewThread]
    /// Earlier human feedback is retained in fix prompts.
    public var feedback: [String: ReviewFeedback] = [:]
    public var commentary = ""

    /// The editable instructions used for this review, without the captured diff.
    public var instructions: String?

    /// The supplied prompt and captured streams; absent in older saved reviews.
    public var input: String?
    public var output: String?
    public var diagnostics: String?
    public var failure: String?
    public var model: String?
    public var effort: String?

    public var remaining: Int {
        threads.count { $0.isResolved == false }
    }

    /// With no selection, a fix request includes every unresolved finding.
    public func prompt(for threadID: String? = nil, includesGuidance: Bool = true) -> String? {
        let findings = threads.filter { $0.isResolved == false && (threadID == nil || $0.id == threadID) }
        guard failure == nil, findings.isEmpty == false else {
            return nil
        }

        let notes = findings.compactMap { thread -> String? in
            guard let notes = feedback[thread.id]?.notes,
                  notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                return nil
            }

            return thread.path + (thread.line.map { ":" + String($0) } ?? "") + ": " + notes
        }
        .joined(separator: "\n\n")
        return BuiltInPrompt.localFindings.render([
            "notes": notes, "findings": ReviewThread.digest(of: findings),
            "commentary": commentary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : commentary,
            "guidance": includesGuidance ? BuiltInPrompt.guidance.text() : "",
        ])
    }
}
