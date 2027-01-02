import Foundation
import SanductorDomain

public extension GitHubClient {
    /// The branches GitHub lists in the pull request's registered stack, bottom first.
    func registeredStack(
        containing pullRequest: Int, number: Int?, repositoryPath: String,
    ) async throws -> BranchStack? {
        let stacks = try await stacks(containing: pullRequest, in: repositoryPath)
        guard let stack = stacks.first(where: { stack in
            stack.open && (number == nil || number == stack.number)
                && stack.pullRequests.contains { $0.number == pullRequest }
        }) else {
            return nil
        }

        let branches = stack.pullRequests.compactMap { $0.head?.ref }
        guard branches.count == stack.pullRequests.count,
              let head = stack.pullRequests.first(where: { $0.number == pullRequest })?.head?.ref
        else {
            return nil
        }

        return BranchStack(base: stack.base?.ref, branches: branches, checkedOut: head)
    }

    internal struct StackReview: Decodable {
        let state: String
        let headRefName: String
        let headRefOid: String?
    }

    /// Reads dependent PRs, known heads and official stack members even after GitHub retargets them.
    internal func stackReviews(
        repositoryPath: String, branches: [String], registered: PullRequestSummary?,
    ) async throws -> [StackReview] {
        let fields = "{ state headRefName headRefOid }"
        var numbered = ""
        if let registered {
            let stacks = try await stacks(containing: registered.number, in: repositoryPath)
            let stackNumber = registered.stackStanding?.number
            let members = stacks.filter { stackNumber == nil || $0.number == stackNumber }
                .flatMap { $0.pullRequests.map(\.number) }
            numbered = Set(members)
                .sorted()
                .map { number in
                    "pr" + String(number) + ": pullRequest(number: " + String(number) + ") " + fields
                }
                .joined(separator: " ")
        }
        let data = try await queryStackBranches(
            repositoryPath: repositoryPath, branches: branches, extra: numbered,
        ) { variable in
            let open = ": $" + variable + ", states: OPEN, first: 100) { nodes " + fields + " } "
            return variable + "Heads: pullRequests(headRefName" + open
                + variable + "Bases: pullRequests(baseRefName" + open
                + variable + "Merged: pullRequests(headRefName: $" + variable + ", states: MERGED, first: 1, "
                + "orderBy: { field: CREATED_AT, direction: DESC }) { nodes " + fields + " }"
        } result: { _ in "[.[] | select(. != null) | if has(\"nodes\") then .nodes[] else . end]" }
        return try JSONDecoder().decode([StackReview].self, from: data)
    }

    private func queryStackBranches(
        repositoryPath: String,
        branches: [String],
        extra: String = "",
        field: (String) -> String,
        result: ([String]) -> String,
    ) async throws -> Data {
        let variables = branches.indices.map { "branch" + String($0) }
        let definition = variables.lazy.map { "$" + $0 + ": String!" }.joined(separator: ", ")
        let query = "query($owner: String!, $repo: String!, " + definition + ") { "
            + "repository(owner: $owner, name: $repo) { "
            + variables.map(field).joined(separator: " ") + " " + extra + " } }"
        let response = try await gh(
            ["api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-f", "query=" + query]
                + zip(variables, branches).flatMap { ["-f", $0 + "=" + $1] }
                + ["--jq", ".data.repository | " + result(variables)],
            in: repositoryPath,
        )
        return Data(response.standardOutput.utf8)
    }

    /// One branch-filtered query covers the whole stack, including PRs just opened.
    internal func linkStack(repositoryPath: String, stack: BranchStack, including branch: String) async throws -> Bool {
        guard stack.isStacked, let base = stack.base else {
            return false
        }

        let (layers, merged) = try await openLayers(repositoryPath: repositoryPath, stack: stack, including: branch)
        guard layers.count > 1 else {
            return false
        }

        let bases = [base] + layers.dropLast().map(\.headRefName)
        let existing = try StackLayer.registration(for: layers, bases: bases, merged: merged)
        let linked = existing?.prefix ?? 0
        guard linked < layers.count else {
            return false
        }
        guard layers.dropFirst(linked).contains(where: \.isInMergeQueue) == false else {
            throw SessionServiceError("Cannot relink queued pull requests.")
        }

        let path = "repos/{owner}/{repo}/stacks"
        var destination = path
        if let existing {
            let registered = path + "/" + String(existing.number)
            if linked > 0 {
                destination = registered + "/add"
            } else {
                let result = try await gh(
                    ["api", "--method", "POST"] + Self.stackHeaders + [registered + "/unstack"], in: repositoryPath,
                )
                if result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                   try GitHubStack.decode(result).unmerged.isEmpty == false
                {
                    throw SessionServiceError("GitHub could not remove every pull request from the stack.")
                }
            }
        }

        for (layer, target) in zip(layers, bases) where layer.baseRefName != target {
            try await gh(
                [
                    "api", "--method", "PATCH", "repos/{owner}/{repo}/pulls/" + String(layer.number),
                    "-f", "base=" + target,
                ],
                in: repositoryPath,
            )
        }
        let result = try await gh(
            ["api", "--method", "POST"] + Self.stackHeaders + [destination]
                + layers.dropFirst(linked).flatMap { ["--field", "pull_requests[]=" + String($0.number)] },
            in: repositoryPath,
        )
        try Self.verifyStack(result, layers: layers, bases: bases)
        return true
    }

    private static func verifyStack(_ result: ProcessResult, layers: [StackLayer], bases: [String]) throws {
        let linkedStack = try GitHubStack.decode(result)
        let unmerged = linkedStack.unmerged
        guard linkedStack.open, linkedStack.base?.ref == bases.first,
              unmerged.map(\.number) == layers.map(\.number),
              unmerged.compactMap(\.head?.ref) == layers.map(\.headRefName),
              unmerged.compactMap(\.base?.ref) == bases
        else {
            throw SessionServiceError("GitHub returned a different stack after linking the pull requests.")
        }
    }

    private func openLayers(
        repositoryPath: String, stack: BranchStack, including branch: String, retry: Bool = true,
    ) async throws -> (layers: [StackLayer], merged: Int) {
        let data = try await queryStackBranches(repositoryPath: repositoryPath, branches: stack.branches) { variable in
            variable + ": pullRequests(headRefName: $" + variable + ", states: OPEN, first: 2) { nodes { "
                + "number headRefName baseRefName isCrossRepository isInMergeQueue "
                + "stackEntry { position stack { number size baseRefName } } } }"
        } result: { variables in
            "[" + variables.lazy.map { "." + $0 + ".nodes" }.joined(separator: ", ") + "]"
        }
        let rows = try JSONDecoder().decode([[StackLayer]].self, from: data)
        guard rows.count == stack.branches.count, let index = stack.branches.firstIndex(of: branch) else {
            throw SessionServiceError("Missing branch in the GitHub stack response.")
        }

        // A newly opened PR can take a moment to appear in the branch listing.
        if retry, rows[index].isEmpty {
            try await Task.sleep(for: .seconds(1))
            return try await openLayers(repositoryPath: repositoryPath, stack: stack, including: branch, retry: false)
        }

        let layers = rows.flatMap(\.self)
        let skipped = rows.prefix(while: \.isEmpty).count
        guard rows[index].isEmpty == false, rows.allSatisfy({ $0.count <= 1 }),
              layers.allSatisfy({ $0.isCrossRepository == false }),
              Set(layers.map(\.number)).count == layers.count,
              stack.branches.dropFirst(skipped).starts(with: layers.map(\.headRefName))
        else {
            throw SessionServiceError("Cannot match the open pull requests to the local stack.")
        }

        let merged = try await mergedLayers(below: layers, in: repositoryPath)
        let retained = stack.branches.prefix(skipped)
        let recorded = min(skipped, merged.count)
        guard merged.suffix(recorded).compactMap(\.head?.ref).elementsEqual(retained.suffix(recorded)) else {
            throw SessionServiceError("Cannot confirm the lower stack branches have merged.")
        }

        if skipped > recorded {
            try await verifyMergedBranches(Array(retained.dropLast(recorded)), in: repositoryPath)
        }

        return (layers, merged.count)
    }

    /// Rebuilding leaves merged PRs in the old stack. A reused branch may have a newer, unmerged PR.
    private func verifyMergedBranches(_ branches: [String], in path: String) async throws {
        let data = try await queryStackBranches(repositoryPath: path, branches: branches) { variable in
            variable + ": pullRequests(headRefName: $" + variable + ", first: 1, "
                + "orderBy: { field: CREATED_AT, direction: DESC }) { nodes { state headRefName isCrossRepository } }"
        } result: { variables in
            "[" + variables.lazy.map { "." + $0 + ".nodes[]" }.joined(separator: ", ") + "]"
                + #" | map(select(.state == "MERGED" and .isCrossRepository == false) | .headRefName)"#
        }
        guard try JSONDecoder().decode([String].self, from: data) == branches else {
            throw SessionServiceError("Cannot confirm the lower stack branches have merged.")
        }
    }

    /// GitHub keeps merged PRs in the stack's size and positions after their branches disappear.
    private func mergedLayers(
        below layers: [StackLayer], in path: String,
    ) async throws -> ArraySlice<GitHubStack.PullRequest> {
        let registered = layers.filter { $0.stackEntry != nil }
        guard let first = registered.first, let existing = first.stackEntry?.stack,
              existing.size > registered.count
        else {
            return []
        }

        let stacks = try await stacks(containing: first.number, in: path)
        guard let stack = stacks.first(where: { $0.open && $0.number == existing.number }),
              stack.pullRequests.count == existing.size,
              stack.unmerged.count == registered.count,
              registered.allSatisfy({ layer in
                  let position = layer.stackEntry?.position ?? 0
                  return (1 ... existing.size).contains(position)
                      && stack.pullRequests[position - 1].number == layer.number
              })
        else {
            throw SessionServiceError("Cannot confirm the missing GitHub stack members have merged.")
        }

        return stack.pullRequests.prefix { $0.mergedAt != nil }
    }

    private static let stackHeaders = [
        "--header", "Accept: application/vnd.github+json",
        "--header", "X-GitHub-Api-Version: 2026-03-10",
    ]

    private func stacks(containing number: Int, in path: String) async throws -> [GitHubStack] {
        let result = try await gh(
            ["api", "repos/{owner}/{repo}/stacks?pull_request=" + String(number)] + Self.stackHeaders, in: path,
        )
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([GitHubStack].self, from: Data(result.standardOutput.utf8))
    }
}

// MARK: - GitHubStack

private struct GitHubStack: Decodable {
    struct Ref: Decodable {
        let ref: String
    }

    struct PullRequest: Decodable {
        let head: Ref?
        let base: Ref?
        let number: Int
        let mergedAt: String?
    }

    let number: Int
    let open: Bool
    let base: Ref?
    let pullRequests: [PullRequest]

    var unmerged: ArraySlice<PullRequest> {
        pullRequests.drop { $0.mergedAt != nil }
    }

    static func decode(_ result: ProcessResult) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Self.self, from: Data(result.standardOutput.utf8))
    }
}

// MARK: - StackLayer

private struct StackLayer: Decodable {
    struct Stack: Decodable, Equatable {
        let number: Int
        let size: Int
        let baseRefName: String
    }

    struct Entry: Decodable {
        let position: Int
        let stack: Stack
    }

    let number: Int
    let headRefName: String
    let baseRefName: String
    let isCrossRepository: Bool
    let isInMergeQueue: Bool
    let stackEntry: Entry?

    /// A complete, correctly based prefix can be extended in place.
    static func registration(for layers: [Self], bases: [String], merged: Int) throws -> (number: Int, prefix: Int)? {
        let entries = layers.compactMap(\.stackEntry)
        guard let existing = entries.first?.stack else {
            return nil
        }
        guard merged + entries.count == existing.size, entries.allSatisfy({ $0.stack == existing }),
              Set(entries.map(\.position)) == Set((merged + 1) ... existing.size)
        else {
            throw SessionServiceError("These pull requests do not cover a single complete GitHub stack.")
        }

        let ordered = layers.prefix(entries.count).enumerated().allSatisfy { index, layer in
            layer.stackEntry?.position == merged + index + 1 && layer.baseRefName == bases[index]
        }
        return (existing.number, ordered && existing.baseRefName == bases.first ? entries.count : 0)
    }
}
