import Foundation
import SanductorDomain

// MARK: - CachedConversation

/// One pull request's cached body and feedback timeline.
public struct CachedConversation: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    /// Creates a cached conversation stamped now by default.
    public init(
        body: String = "",
        events: [ReviewComment] = [],
        queueRemovals: [MergeQueueRemoval] = [],
        savedAt: Date = Date(),
    ) {
        self.body = body
        self.events = events
        self.queueRemovals = queueRemovals
        self.savedAt = savedAt
    }

    /// Decodes tolerantly: entries cached before the stamp existed
    /// count as oldest rather than failing the whole metadata load.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        events = try container.decodeIfPresent([ReviewComment].self, forKey: .events) ?? []
        queueRemovals = try container.decodeIfPresent([MergeQueueRemoval].self, forKey: .queueRemovals) ?? []
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
    }

    // MARK: Public

    /// The pull request's description.
    public var body: String

    /// The reviews and comments, in fetched order.
    public var events: [ReviewComment]

    public private(set) var queueRemovals: [MergeQueueRemoval]

    /// When the conversation was cached, for eviction.
    public var savedAt: Date

    // MARK: Internal

    mutating func includeQueueRemovals(_ removals: [MergeQueueRemoval]) {
        queueRemovals = MergeQueueRemoval.history(queueRemovals + removals)
    }
}

// MARK: - CachedSummary

/// One enriched pull request header, stamped so the cap can evict
/// the oldest.
public struct CachedSummary: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    /// Creates a cached header stamped now by default.
    public init(summary: PullRequestSummary, savedAt: Date = Date(), requiresHeadRefresh: Bool = false) {
        self.summary = summary
        self.savedAt = savedAt
        self.requiresHeadRefresh = requiresHeadRefresh
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decode(PullRequestSummary.self, forKey: .summary)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        requiresHeadRefresh = try container.decodeIfPresent(Bool.self, forKey: .requiresHeadRefresh) ?? false
    }

    // MARK: Public

    /// The enriched summary.
    public let summary: PullRequestSummary

    /// A reopened listing cannot establish the head for a new resolution mark.
    public let requiresHeadRefresh: Bool

    /// When the header was cached.
    public let savedAt: Date
}

// MARK: - CachedThreads

/// One conversation's review threads, stamped so the cap can evict
/// the oldest.
public struct CachedThreads: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    /// Creates cached threads stamped now by default.
    public init(threads: [ReviewThread], savedAt: Date = Date()) {
        self.threads = threads
        self.savedAt = savedAt
    }

    // MARK: Public

    /// The conversation threads.
    public let threads: [ReviewThread]

    /// When the threads were cached.
    public let savedAt: Date

    // MARK: Internal

    /// A conversation read can finish after GitHub has confirmed a resolution.
    func applyingResolutions(since previous: Self?, to incoming: [ReviewThread]) -> [ReviewThread] {
        let alreadyResolved = Set(previous?.threads.filter(\.isResolved).map(\.resolveID) ?? [])
        let changed = Set(threads.filter(\.isResolved).map(\.resolveID)).subtracting(alreadyResolved)
        var merged = incoming
        for index in merged.indices where changed.contains(merged[index].resolveID) {
            merged[index].isResolved = true
        }
        return merged
    }
}

// MARK: - CachedPullRequestList

/// One repository scope's cached pull request listing, stamped so
/// the cap can evict the oldest.
public struct CachedPullRequestList: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    /// Creates a cached listing stamped now by default.
    public init(summaries: [PullRequestSummary], savedAt: Date = Date()) {
        self.summaries = summaries
        self.savedAt = savedAt
    }

    // MARK: Public

    /// The listing as fetched.
    public var summaries: [PullRequestSummary]

    /// When the listing was cached, for eviction.
    public var savedAt: Date
}
