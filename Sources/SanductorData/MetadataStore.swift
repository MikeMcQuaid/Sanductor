import Foundation
import SanductorDomain
import Synchronization

// MARK: - MetadataStore

/// Loads and saves the metadata file. Everything else re-derives from
/// herdr, git, transcripts and GitHub, so losing this file loses only
/// prompts and orphaned worktree attribution.
/// One decoded copy stays in memory per file: nothing but this app
/// writes the file, so every load after the first is a dictionary
/// read. Views ask models per row, and each ask was a whole-file
/// read and JSON decode on the main thread.
public struct MetadataStore: Sendable {
    // MARK: Lifecycle

    /// Creates a store at a file path.
    @preconcurrency
    public init(
        file: String,
        reportFailure: @escaping @Sendable (String) -> Void = { message in
            PerformanceLog.recordMessage(message, isError: true, enabled: true)
        },
    ) {
        self.file = file
        self.reportFailure = reportFailure
    }

    // MARK: Public

    /// The metadata: the in-memory copy, read from disk only the
    /// first time; empty when absent or unreadable.
    public func load() -> AppMetadata {
        (try? loadChecked()) ?? AppMetadata()
    }

    /// Changes the metadata in one step: loads, changes and saves
    /// under a lock, so two writers cannot each save a copy loaded
    /// before the other wrote. Loading, changing and saving as
    /// three steps lost whichever change was written first, which
    /// is how a branch's cached pull requests, and the session
    /// recorded for a worktree, went missing while the app was busy.
    public func update(_ change: (inout AppMetadata) -> Void) {
        try? updatePersisting(change)
    }

    /// A launch claim must reach disk before its side effect starts.
    public func updatePersisting(_ change: (inout AppMetadata) -> Void) throws {
        try updatePersisting(keepingOnFailure: false, change)
    }

    // MARK: Internal

    let file: String

    /// A remote push has already happened. Keep its result for the next save even if the disk is unavailable.
    func updateAfterPush(_ change: (inout AppMetadata) -> Void) {
        do {
            try updatePersisting(keepingOnFailure: true, change)
        } catch {
            reportFailure("Git push succeeded. Could not save the push state. " + error.localizedDescription)
        }
    }

    /// Restores private state before migration and leaves unreadable files available for repair.
    func loadChecked() throws -> AppMetadata {
        try load(read: loadFromDisk)
    }

    func load(read: () throws -> AppMetadata) rethrows -> AppMetadata {
        if let remembered = Self.cached.withLock({ $0[file]?.metadata }) {
            return remembered
        }

        let loaded = try read()
        return Self.cached.withLock { cache in
            // Another first load may have landed while this one read
            // the file; the copy already there is at least as new.
            if let remembered = cache[file]?.metadata {
                return remembered
            }
            cache[file] = (loaded, false)
            return loaded
        }
    }

    // MARK: Private

    /// Serialises every write. The file is one app's, so a lock
    /// in the process is all the exclusion it needs.
    private static let lock: NSLock = .init()

    /// The decoded copy per file path, shared by every store on the
    /// same file.
    private static let cached: Mutex<[String: (metadata: AppMetadata, dirty: Bool)]> = .init([:])

    private let reportFailure: @Sendable (String) -> Void

    private func updatePersisting(keepingOnFailure: Bool, _ change: (inout AppMetadata) -> Void) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let previous = try loadChecked()
        var metadata = previous
        change(&metadata)
        for key in metadata.pullRequestAutomation.keys {
            metadata.pullRequestAutomation[key]?.recordActivity(comparedTo: previous.pullRequestAutomation[key])
        }
        do {
            try write(metadata)
        } catch where keepingOnFailure {
            do {
                try write(metadata)
            } catch {
                Self.cached.withLock { $0[file] = (metadata, true) }
                throw error
            }
        }
    }

    private func loadFromDisk() throws -> AppMetadata {
        do {
            let data = try Data(contentsOf: URL(filePath: file))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AppMetadata.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return AppMetadata()
        } catch {
            throw SessionServiceError("Cannot read " + file + ": " + error.localizedDescription)
        }
    }

    /// Caps, remembers and persists one metadata value, under the
    /// lock. Most poll ticks can skip the write. An unsaved push
    /// still needs to reach disk even when nothing else changed.
    private func write(_ metadata: AppMetadata) throws {
        var metadata = metadata
        metadata.enforceCacheCaps()
        let unchanged = Self.cached.withLock { $0[file]?.dirty == false && $0[file]?.metadata == metadata }
        guard unchanged == false else {
            return
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Sorted for stable diffs; not pretty-printed, which doubled
        // the bytes encoded and written on every save.
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(metadata)

        let url = URL(fileURLWithPath: file)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try data.write(to: url, options: .atomic)
        Self.cached.withLock { $0[file] = (metadata, false) }
    }
}
