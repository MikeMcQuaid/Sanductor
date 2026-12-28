import SanductorDomain

extension PullRequestStore {
    // Nil distinguishes a fresh cached listing from a fetched empty one.
    // swiftlint:disable:next discouraged_optional_collection
    static let listingReads: SharedReads<[PullRequestSummary]?, any Error> = .init()
    static let summaryReads: SharedReads<PullRequestSummary?, any Error> = .init()
    static let conversationReads: SharedReads<PullRequestConversation, any Error> = .init()
    static let capabilityReads: SharedReads<Bool, any Error> = .init()
    // Nil keeps an unreadable ruleset distinct from an empty one.
    // swiftlint:disable:next discouraged_optional_collection
    static let requiredChecksReads: SharedReads<Set<String>?, any Error> = .init()
    static let labelReads: SharedReads<[String], any Error> = .init()
    static let templateReads: SharedReads<String?, Never> = .init()
    static let queueReads: SharedReads<[String], any Error> = .init()
}
