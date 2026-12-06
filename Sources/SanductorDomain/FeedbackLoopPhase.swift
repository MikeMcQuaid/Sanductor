public enum FeedbackLoopPhase: String, Codable, Sendable {
    case off = "Autofix off"
    case watching = "Watching for feedback"
    case preparing = "Preparing feedback for the agent"
    case fixing = "Agent working on feedback"

    // MARK: Public

    public var symbol: String {
        switch self {
        case .off,
             .watching:
            "arrow.triangle.2.circlepath"

        case .preparing:
            "paperplane.fill"

        case .fixing:
            "wrench.and.screwdriver.fill"
        }
    }
}
