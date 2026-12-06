import SanductorDomain
import SwiftUI

/// Static glyphs keep a waiting loop distinguishable without continuous redraws.
public struct FeedbackLoopIcon: View {
    // MARK: Lifecycle

    public init(phase: FeedbackLoopPhase) {
        self.phase = phase
    }

    // MARK: Public

    public var body: some View {
        Image(systemName: phase.symbol)
            .foregroundStyle(StatusIconStyle(colour: phase == .off ? .secondary : .accentColor))
            .accessibilityLabel(phase.rawValue)
    }

    // MARK: Private

    private let phase: FeedbackLoopPhase
}
