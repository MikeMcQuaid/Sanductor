import Foundation

/// The host's current sidebar classification and optional manual blocker.
public struct SidebarEntry: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    public init(
        target: SidebarTarget,
        status: SidebarStatus,
        activity: AgentActivity?,
        block: WorkBlock?,
        pullRequest: SidebarPullRequest? = nil,
        stackStanding: StackStanding? = nil,
        lastEventAt: Date? = nil,
        // swiftlint:disable:next discouraged_optional_boolean - Older projections lack this Git reading.
        hasUnpushedCommits: Bool? = nil,
        isAutofixRunning: Bool = false,
        feedbackPhase: FeedbackLoopPhase? = nil,
        paneID: String? = nil,
        transcriptPath: String? = nil,
    ) {
        self.lastEventAt = lastEventAt
        self.hasUnpushedCommits = hasUnpushedCommits
        self.isAutofixRunning = (feedbackPhase.map { $0 != .off } ?? isAutofixRunning) ? true : nil
        publishedPhase = feedbackPhase?.rawValue
        self.paneID = paneID
        self.transcriptPath = transcriptPath
        self.target = target
        legacyStatus =
            switch status {
            case .needsPush:
                activity == .done ? .done : .worktree

            case .removedFromMergeQueue:
                .open

            default:
                status
            }
        workflowStatus = legacyStatus == status ? nil : status.rawValue
        self.activity = activity
        self.block = block
        self.pullRequest = pullRequest
        self.stackStanding = stackStanding.flatMap { standing in
            standing.isStacked ? StackStanding(position: standing.position, height: standing.height) : nil
        }
    }

    // MARK: Public

    // swiftlint:disable:next discouraged_optional_boolean - Older projections lack this Git reading.
    public let hasUnpushedCommits: Bool?
    // swiftlint:disable:next discouraged_optional_boolean - Older sidebar snapshots omit the indicator.
    public let isAutofixRunning: Bool?
    public let lastEventAt: Date?
    public let paneID: String?
    public let transcriptPath: String?
    public let target: SidebarTarget
    public let activity: AgentActivity?
    public let block: WorkBlock?
    public let pullRequest: SidebarPullRequest?
    /// Only position and height are published. Older snapshots omit them.
    public let stackStanding: StackStanding?

    /// Old hosts publish only the running flag. A newer phase can fall back to it too.
    public var feedbackPhase: FeedbackLoopPhase? {
        publishedPhase.flatMap(FeedbackLoopPhase.init(rawValue:)) ?? (isAutofixRunning == true ? .watching : nil)
    }

    public var status: SidebarStatus {
        workflowStatus.flatMap(SidebarStatus.init(rawValue:)) ?? legacyStatus
    }

    // MARK: Private

    // SwiftFormat strips raw values that match the coding key.
    // swiftlint:disable explicit_enum_raw_value
    private enum CodingKeys: String, CodingKey {
        case target
        case publishedPhase = "feedbackPhase"
        case isAutofixRunning
        case paneID
        case transcriptPath
        case hasUnpushedCommits
        case lastEventAt
        case activity
        case block
        case pullRequest
        case stackStanding
        case workflowStatus
        case legacyStatus = "status"
    }

    // swiftlint:enable explicit_enum_raw_value

    // Older phones decode every entry as a closed enum and reject an entire sidebar with an unfamiliar case.
    private let legacyStatus: SidebarStatus
    private let workflowStatus: String?
    private let publishedPhase: String?
}
