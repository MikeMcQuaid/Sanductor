import Foundation
import SanductorDomain
import Synchronization

// MARK: - FileListingRequest

/// Both editor slots share a scan until the worktree or its completed turn changes.
public struct FileListingRequest: Hashable, Sendable {
    // MARK: Lifecycle

    public init(worktreePath: String, revision: String? = nil, session: AgentSession? = nil) {
        self.worktreePath = worktreePath
        self.revision = revision
        status = session?.status
        completedTurn = session?.activity == .done
        completionDate = completedTurn || status == .finished ? session?.lastActivityAt : nil
    }

    // MARK: Public

    public let worktreePath: String

    // MARK: Private

    // Periphery does not see the synthesised equality and hash reads.
    // periphery:ignore
    private let revision: String?
    private let status: SessionStatus?
    private let completedTurn: Bool
    // periphery:ignore
    private let completionDate: Date?
}

// MARK: - FileListings

/// The file listings in flight, one per request at a time, so two
/// editor panes mounting together share a single ripgrep run. A
/// finished listing leaves at once; a later ask reads afresh.
final class FileListings: Sendable {
    // MARK: Lifecycle

    deinit {
        // Nothing to clean up: tasks remove themselves.
    }

    // MARK: Internal

    let running: Mutex<[FileListingRequest: Task<[String], Never>]> = .init([:])
}
