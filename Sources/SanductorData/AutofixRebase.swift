import SanductorDomain

// MARK: - AutofixRebase

/// The fetched target of an authorised local conflict rebase.
public struct AutofixRebase: Codable, Equatable, Sendable {
    let baseBranch: String
    let baseHead: String

    var remoteRef: String {
        "origin/" + baseBranch
    }

    func prompt(branch: String, head: String) -> String {
        BuiltInPrompt.rebase.render([
            "branch": branch, "head": head, "remote_ref": remoteRef, "base_head": baseHead,
            "quoted_branch": branch.shellQuoted, "quoted_ref": remoteRef.shellQuoted,
        ])
    }
}

// MARK: - PullRequestAutomation

extension PullRequestAutomation {
    func acceptsFeedback(from head: String, contains: (String) async -> Bool) async -> Bool {
        if await contains(head) {
            return true
        }
        guard let rebased = rebasedHeads[head] else {
            return false
        }

        return await contains(rebased)
    }
}
