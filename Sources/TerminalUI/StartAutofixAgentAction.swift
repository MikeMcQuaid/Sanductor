import SanductorData
import SwiftUI

/// Makes sure a loop's worktree has an agent before the loop starts,
/// answering what to tell the user when it could not.
public typealias StartAutofixAgentAction = @MainActor (
    _ state: PullRequestAutomation, _ headBranch: String?,
) async -> String?

public extension EnvironmentValues {
    /// The window launches agents; the feedback controls only ask.
    @Entry var startAutofixAgent: StartAutofixAgentAction?
}
