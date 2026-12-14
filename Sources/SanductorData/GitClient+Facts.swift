import CryptoKit
import Foundation
import SanductorDomain

// MARK: - BranchFacts

/// What the sidebar shows about one branch: how far it stands from
/// the default branch and from its own upstream, and when it last
/// took a commit.
public struct BranchFacts: Sendable {
    // MARK: Public

    public let ahead: Int?
    public let behind: Int?

    /// Commits the upstream lacks, nil when there is no upstream or
    /// it has gone.
    public let aheadOfUpstream: Int?

    /// Commits the upstream has that this branch lacks, nil the
    /// same way: what says a branch is behind what was pushed.
    public let behindUpstream: Int?
    public let committedAt: Int
    public var revision: String?

    // MARK: Internal

    var isLocal = false
    var upstream: String?
    var tip: String?
}

/// The two facts a repository does not change while the app runs:
/// read once each and remembered: see `RepositoryFacts`. Split from
/// the client body for length.
public extension GitClient {
    /// Every branch of a repository, with the counts and the date
    /// the sidebar shows. One process for a repository rather than
    /// three per worktree: `rev-list` twice and `log -1` for each of
    /// twenty-five worktrees, every poll, was most of the git time
    /// the app spent, and git computes all of it here internally.
    /// Only a worktree on a detached head falls back to asking about
    /// itself.
    func branchFacts(repositoryPath: String, baseRef: String?) async -> [String: BranchFacts] {
        let counts = baseRef.map { base in
            "%(if:equals=refs/heads)%(refname:rstrip=-2)%(then)%(ahead-behind:" + base + ")%(end)"
        } ?? ""
        let format = [
            "%(refname:short)",
            "%(upstream)",
            "%(upstream:track,nobracket)",
            counts,
            "%(committerdate:unix)",
            "%(refname:rstrip=-2)",
            "%(objectname)",
        ].joined(separator: "\t")
        let result = try? await git(
            ["for-each-ref", "--format=" + format, "refs/heads/", "refs/remotes/"],
            in: repositoryPath,
            allowFailure: true,
        )
        guard let result, result.succeeded else {
            return [:]
        }

        return Self.branchFacts(fromForEachRef: result.standardOutput)
    }

    /// Reuses the sidebar's ref read, including Git's name order for equally recent branches.
    internal func recentBranches(in path: String, facts: [String: BranchFacts]) async -> [String] {
        guard facts.isEmpty == false else {
            return await branches(worktreePath: path, newestFirst: true)
        }

        return facts.filter(\.value.isLocal)
            .sorted { lhs, rhs in
                lhs.value.committedAt == rhs.value.committedAt ? lhs.key.utf8.lexicographicallyPrecedes(rhs.key.utf8)
                    : lhs.value.committedAt > rhs.value.committedAt
            }
            .map(\.key)
    }

    /// Every branch and remote-tracking ref with the commit it
    /// points at, as one string. Deriving a stack costs thirty
    /// processes; this costs one, and nothing a derivation reads can
    /// change without changing it. The remotes are in it because the
    /// default branch is what every fork point is measured against:
    /// a fetch that moves it changes what a stack is while every
    /// local branch stays exactly where it was.
    func refFingerprint(worktreePath: String) async -> String {
        let result = try? await git(
            [
                "for-each-ref",
                "--format=%(refname) %(objectname)",
                "refs/heads/",
                "refs/remotes/",
            ],
            in: worktreePath,
            allowFailure: true,
        )
        return result?.standardOutput ?? ""
    }

    /// Parses what `for-each-ref` printed; separated for tests.
    static func branchFacts(fromForEachRef output: String) -> [String: BranchFacts] {
        let fieldCount = 7
        let revision = output.split(separator: "\n")
            .compactMap { line -> String? in
                let fields = line.components(separatedBy: "\t")
                guard fields.count == fieldCount else {
                    return nil
                }

                return fields[0] + " " + (fields.last ?? "")
            }
            .joined(separator: "\n")
        let fingerprint = revision.isEmpty ? nil : Data(SHA256.hash(data: Data(revision.utf8))).base64EncodedString()
        var facts = [String: BranchFacts]()
        for line in output.split(separator: "\n") {
            var fields = line.components(separatedBy: "\t").makeIterator()
            guard let name = fields.next(), name.isEmpty == false,
                  let upstream = fields.next(), let track = fields.next(),
                  let counts = fields.next(), let committed = fields.next()
            else {
                continue
            }

            let distance = counts.split(separator: " ").compactMap { Int($0) }
            facts[name] = BranchFacts(
                ahead: distance.first,
                behind: distance.dropFirst().first,
                aheadOfUpstream: Self.upstreamCount("ahead", upstream: upstream, track: track),
                behindUpstream: Self.upstreamCount("behind", upstream: upstream, track: track),
                committedAt: Int(committed) ?? 0,
                revision: fingerprint,
                isLocal: fields.next() == "refs/heads",
                upstream: upstream.isEmpty ? nil : upstream,
                tip: fields.next(),
            )
        }
        return facts
    }

    /// One side of a branch's distance from its upstream, read from
    /// `upstream:track` (`ahead 2, behind 1`): empty means level
    /// with it, `gone` means it was deleted, and no upstream at all
    /// means there is nothing to count against.
    static func upstreamCount(_ side: String, upstream: String, track: String) -> Int? {
        guard upstream.isEmpty == false, track.contains("gone") == false else {
            return nil
        }
        guard let count = track
            .components(separatedBy: ", ")
            .first(where: { $0.hasPrefix(side + " ") })
        else {
            return 0
        }

        return Int(count.dropFirst(side.count + 1))
    }

    /// The repository's GitHub `owner/name`, parsed from the origin
    /// remote, nil for non-GitHub or remoteless repositories.
    func fullName(of repository: Repository) async -> String? {
        try? await readFullName(at: repository.path)
    }

    /// The base ref merges are judged against: the origin's default
    /// branch when known, otherwise a local main or master.
    func defaultBaseRef(of repository: Repository) async -> String? {
        if let known = await RepositoryFacts.shared.baseRef(of: repository.path) {
            return known.value
        }

        let ref = await readDefaultBaseRef(of: repository)
        await RepositoryFacts.shared.remember(baseRef: ref, of: repository.path)
        return ref
    }

    // MARK: Private

    /// When the repository's config was last written, which is what
    /// a remote's URL lives in; nil when there is no config to
    /// watch, and then nothing is remembered.
    internal static func configModified(at repositoryPath: String) -> Date? {
        try? FileManager.default
            .attributesOfItem(
                atPath: (owningCheckout(of: repositoryPath) ?? repositoryPath) + "/.git/config",
            )[.modificationDate] as? Date
    }

    /// A failed config check must reach the caller and must never become a cached missing remote.
    internal func readFullName(at path: String) async throws -> String? {
        let modified = Self.configModified(at: path)
        if let known = await RepositoryFacts.shared.name(of: path, at: modified) {
            return known.value
        }

        let result = try await git(["remote", "get-url", "origin"], in: path, allowFailure: true)
        // swiftlint:disable:next no_magic_numbers - Git remote returns 2 for an absent remote.
        guard result.succeeded || result.status == 2 else {
            throw CommandError(command: "git remote get-url origin", result: result)
        }

        let name = result.succeeded
            ? GitHubRemote.fullName(ofURL: result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines))
            : nil
        await RepositoryFacts.shared.remember(name: name, of: path, at: modified)
        return name
    }

    private func readDefaultBaseRef(of repository: Repository) async -> String? {
        let head = try? await git(
            ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
            in: repository.path,
            allowFailure: true,
        )
        if let head, head.succeeded {
            return head.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for candidate in ["main", "master"] where await branchExists(repository: repository, branch: candidate) {
            return candidate
        }
        return nil
    }

    /// Whether a ref's commit was ever this branch's own tip, read
    /// from the branch's reflog: how an amend's stale remote twin
    /// (once the tip here) is told from commits pushed elsewhere
    /// that this checkout has never seen.
    func refWasBranchTip(worktreePath: String, branch: String, ref: String) async -> Bool {
        guard
            let tip = try? await git(["rev-parse", ref], in: worktreePath)
                .standardOutput
                .trimmingCharacters(in: .whitespacesAndNewlines),
            let log = try? await git(["reflog", "show", "--format=%H", branch], in: worktreePath)
                .standardOutput
        else {
            return false
        }

        return log.split(separator: "\n").contains(Substring(tip))
    }

    /// The checkout that owns a linked worktree, read from its
    /// `.git` pointer (`gitdir: <owner>/.git/worktrees/<name>`);
    /// nil for a checkout of its own or an unreadable pointer.
    static func owningCheckout(of worktreePath: String) -> String? {
        let marker = "gitdir: "
        guard let pointer = try? String(contentsOfFile: worktreePath + "/.git", encoding: .utf8),
              pointer.hasPrefix(marker)
        else {
            return nil
        }

        let gitdir = pointer.dropFirst(marker.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = gitdir.range(of: "/.git/worktrees/") else {
            return nil
        }

        return String(gitdir[..<range.lowerBound])
    }

    /// The commit a ref names, nil when unreadable.
    func commitHash(of ref: String, worktreePath: String) async -> String? {
        try? await resolveCommit(ref, worktreePath: worktreePath)
    }

    /// Resolves a ref, preserving the reason a review cannot read it.
    func resolveCommit(_ ref: String, worktreePath: String) async throws -> String {
        try await git(["rev-parse", ref], in: worktreePath)
            .standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
