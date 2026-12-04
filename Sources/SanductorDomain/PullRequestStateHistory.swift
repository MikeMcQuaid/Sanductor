import Foundation

// MARK: - PullRequestStateHistory

/// Lifecycle and queue events can advance independently on the same pull request.
public struct PullRequestStateHistory: Codable, Hashable, Sendable {
    // MARK: Lifecycle

    public init(changedAt: Date, queueRemoval: MergeQueueRemoval?) {
        self.changedAt = changedAt
        self.queueRemoval = queueRemoval
    }

    // MARK: Public

    public let changedAt: Date
    public let queueRemoval: MergeQueueRemoval?
}

// MARK: - MergeQueueRemoval

public struct MergeQueueRemoval: Codable, Hashable, Identifiable, Sendable {
    // MARK: Lifecycle

    public init(id: String, createdAt: Date, reason: String?) {
        self.id = id
        self.createdAt = createdAt
        self.reason = reason
    }

    // MARK: Public

    public struct FailedChecks: Codable, Hashable, Sendable {
        // MARK: Lifecycle

        public init(head: String, commit: String, jobs: [AutofixCheck]) {
            self.head = head
            self.commit = commit
            self.jobs = jobs
        }

        // MARK: Public

        public let head: String
        public let commit: String
        public let jobs: [AutofixCheck]
    }

    public var failedChecks: FailedChecks?
    public let id: String
    public let createdAt: Date
    public let reason: String?

    public var endedInMerge: Bool {
        reason == "merged"
    }

    public var description: String {
        guard let reason, reason.isEmpty == false else {
            return "GitHub provided no reason."
        }

        return reason.replacing("_", with: " ")
    }

    /// The same removal can arrive from the timeline, a cached page or the live summary.
    public static func history(_ removals: [Self]) -> [Self] {
        var seen = Set<String>()
        return removals.filter { seen.insert($0.id).inserted }.sorted { $0.createdAt > $1.createdAt }
    }
}
