import Foundation
import SanductorDomain

/// Indexes the flat Codex session tree by each session's embedded
/// working directory, so worktrees list and resume Codex
/// conversations even though nothing on disk is keyed by cwd, unlike
/// the other agent's per-directory transcripts. Heads parse once per
/// file change and cache, keeping the refresh poll cheap.
actor CodexTranscriptIndex {
    // MARK: Lifecycle

    init(
        root: String,
        enumerate: @escaping @Sendable (String) -> FileManager.DirectoryEnumerator? = { path in
            FileManager.default.enumerator(atPath: path)
        },
    ) {
        self.root = root
        self.enumerate = enumerate
    }

    // MARK: Internal

    /// Decodes a fixed-size head read, dropping the final bytes when
    /// the cut landed inside a multi-byte character; the partial
    /// trailing line is skipped by the parse anyway.
    static func decodeHead(_ head: Data) -> String? {
        var bytes = head
        for _ in 0 ..< utf8CharacterBytes {
            if let text = String(bytes: bytes, encoding: .utf8) {
                return text
            }

            bytes = bytes.dropLast()
        }
        return nil
    }

    /// Serves every worktree from the same completed scan of this sandbox.
    func sessions(
        workingDirectory: String, resuming resumeID: String? = nil, resumedAt: Date? = nil,
    ) -> [TranscriptSession] {
        if ContinuousClock.now >= nextScan {
            let started = Date()
            refresh()
            nextScan = .now + Self.listingLifetime
            PerformanceLog.record(
                .cacheMiss, "codex-transcripts", seconds: Date().timeIntervalSince(started), context: root,
            )
        }

        // Resuming in a different worktree leaves the original cwd in the rollout header.
        let sessions = byDirectory[workingDirectory] ?? []
        guard let resumeID, let resumed = byResumeID[resumeID], resumed.id != sessions.first?.id else {
            return sessions
        }

        // An explicit resume may pick an older conversation. A subsequent /new takes over.
        var ordered = sessions.filter { $0.id != resumed.id }
        let latest = ordered.first.flatMap { entries[$0.path]?.modifiedAt } ?? .distantPast
        let lastWrite = entries[resumed.path]?.modifiedAt ?? .distantPast
        ordered.insert(resumed, at: latest > max(resumedAt ?? .distantPast, lastWrite) ? 1 : 0)
        return ordered
    }

    // MARK: Private

    /// One parsed session head, keyed by file path in the cache.
    private struct Entry {
        let modifiedAt: Date
        let workingDirectory: String
        let sessionID: String
        let title: String
    }

    private struct Line: Decodable {
        let type: String?
        let payload: Payload?
    }

    private struct Payload: Decodable {
        // MARK: Internal

        // Absent from the JSON when a payload carries no content.
        // swiftlint:disable:next discouraged_optional_collection
        let content: [Content]?
        let type: String?
        let role: String?
        let cwd: String?
        let id: String?
        let sessionID: String?
        let message: String?
        let threadSource: String?

        // MARK: Private

        // The decoder stays default-keyed for speed; only the snake
        // case fields need mapping and SwiftFormat strips raw values
        // that equal the case name.
        // swiftlint:disable explicit_enum_raw_value nesting
        private enum CodingKeys: String, CodingKey {
            case content
            case type
            case role
            case cwd
            case id
            case sessionID = "session_id"
            case message
            case threadSource = "thread_source"
        }

        // swiftlint:enable explicit_enum_raw_value nesting
    }

    private struct Content: Decodable {
        let text: String?
    }

    /// Heads are enough for the metadata and the first typed user
    /// message, which sits after Codex's large injected instruction
    /// and world-state lines; whole rollout files are larger still.
    private static let headBytes = 262_144

    /// A UTF-8 character spans at most this many bytes.
    private static let utf8CharacterBytes = 4

    /// The most sessions kept indexed, newest first.
    private static let entryCap = 2_000

    private static let listingLifetime: Duration = .seconds(1)

    private let root: String
    private let enumerate: @Sendable (String) -> FileManager.DirectoryEnumerator?
    private var nextScan: ContinuousClock.Instant = .now
    private var entries: [String: Entry] = [:]
    private var byDirectory: [String: [TranscriptSession]] = [:]
    private var byResumeID: [String: TranscriptSession] = [:]

    /// Reads the file head: the metadata line names the session and
    /// its working directory, and the first user message titles it.
    private static func parseHead(path: String, modifiedAt: Date) -> Entry? {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }

        defer { try? handle.close() }
        guard var head = try? handle.read(upToCount: headBytes) else {
            return nil
        }

        let decoder = JSONDecoder()
        var workingDirectory: String?
        var sessionID: String?
        var title = ""
        let newline = Data("\n".utf8)
        let user = Data("user".utf8)
        while head.isEmpty == false {
            let end = head.range(of: newline)?.lowerBound ?? head.endIndex
            let raw = head[..<end]
            head = head[end...].dropFirst()
            // Skip large tool definitions and instructions before the first user message.
            guard sessionID == nil || raw.range(of: user, options: []) != nil,
                  let line = try? decoder.decode(Line.self, from: raw)
            else {
                continue
            }

            if line.type == "session_meta", let payload = line.payload {
                // Subagent rollouts are a turn's internal fan-out,
                // not conversations of their own; the parent thread
                // already tells the story.
                guard payload.threadSource != "subagent" else {
                    return nil
                }

                workingDirectory = payload.cwd
                sessionID = payload.id ?? payload.sessionID
            }
            if let typed = Self.typedUserMessage(line.payload) {
                title = typed
                    .split(separator: "\n")
                    .first
                    .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                break
            }
        }
        guard let workingDirectory, let sessionID else {
            return nil
        }

        return Entry(
            modifiedAt: modifiedAt,
            workingDirectory: workingDirectory,
            sessionID: sessionID,
            title: title,
        )
    }

    /// The text the user actually typed, from either rollout
    /// generation: current `message` payloads with a user role and
    /// content array, or the older flat `user_message`; Codex's
    /// injected instruction preambles do not count.
    private static func typedUserMessage(_ payload: Payload?) -> String? {
        guard let payload else {
            return nil
        }

        if payload.type == "user_message", let message = payload.message {
            return message
        }
        guard payload.type == "message", payload.role == "user" else {
            return nil
        }

        let text = (payload.content ?? []).compactMap(\.text).joined(separator: "\n")
        guard text.isEmpty == false, TranscriptParser.isInjectedCodexContext(text) == false else {
            return nil
        }

        return text
    }

    private func refresh() {
        var files = [(path: String, modifiedAt: Date)]()
        let enumerator = enumerate(root)
        while let name = enumerator?.nextObject() as? String {
            guard name.hasSuffix(".jsonl") else {
                continue
            }

            let path = root + "/" + name
            guard let attributes = try? LocalTemporaryFileReader().attributes(path, relativeTo: AT_FDCWD) else {
                continue
            }

            let modifiedAt = Date(timeIntervalSince1970: Double(attributes.st_mtimespec.tv_sec)
                + Double(attributes.st_mtimespec.tv_nsec) / Double(NSEC_PER_SEC))
            files.append((path, modifiedAt))
        }
        // Cap before parsing so evicted files are not read again on every refresh.
        if files.count > Self.entryCap {
            files.sort { $0.modifiedAt > $1.modifiedAt }
        }
        var results = [String: Entry]()
        for (path, modifiedAt) in files.prefix(Self.entryCap) {
            if let cached = entries[path], cached.modifiedAt == modifiedAt {
                results[path] = cached
            } else {
                // Unparseable heads cache as an empty sentinel, so
                // a bad file is not re-read on every poll; the empty
                // working directory can never match a worktree.
                results[path] = Self.parseHead(path: path, modifiedAt: modifiedAt)
                    ?? Entry(modifiedAt: modifiedAt, workingDirectory: "", sessionID: "", title: "")
            }
        }
        entries = results
        byDirectory = [:]
        byResumeID = [:]
        for (path, entry) in results where entry.workingDirectory.isEmpty == false {
            // Subagent rollouts can share the parent's session ID. The file stem is unique.
            let session = TranscriptSession(
                id: URL(filePath: path, directoryHint: .notDirectory).deletingPathExtension().lastPathComponent,
                path: path,
                agent: .codexCLI,
                modifiedAt: Int(entry.modifiedAt.timeIntervalSince1970),
                title: entry.title,
                resumeID: entry.sessionID,
            )
            byDirectory[entry.workingDirectory, default: []].append(session)
            byResumeID[entry.sessionID] = session
        }
        for directory in byDirectory.keys {
            byDirectory[directory]?.sort { lhs, rhs in
                let left = results[lhs.path]?.modifiedAt ?? .distantPast
                let right = results[rhs.path]?.modifiedAt ?? .distantPast
                return left == right ? lhs.path < rhs.path : left > right
            }
        }
    }
}
