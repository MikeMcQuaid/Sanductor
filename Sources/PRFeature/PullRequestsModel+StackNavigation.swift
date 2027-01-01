import SanductorDomain
import TerminalUI

extension PullRequestsModel {
    /// Branches available to browse, including PRs whose local histories have diverged.
    var navigationStack: BranchStack {
        stacking.navigation ?? stack
    }

    var isBrowsingRemoteBranch: Bool {
        guard let listed = stacking.selected else {
            return false
        }

        return stack.branches.isEmpty == false && stack.branches.contains(listed) == false
    }

    func updateStackNavigation() {
        let remote: BranchStack? =
            if let registered = stacking.registered, registered.request == registeredStackRequest {
                registered.stack
            } else {
                checkedOutPullRequest.map { own in
                    listedStack(containing: own, among: pullRequests.cachedOpenPullRequests(in: repository.path))
                }
            }

        var navigation: BranchStack?
        // A stale GitHub registration can add missing branches, but cannot reorder a complete local stack.
        if let remote, remote.isStacked, Set(remote.branches).isSubset(of: stack.branches) == false {
            var branches = remote.branches
            for (index, branch) in stack.branches.enumerated() where branches.contains(branch) == false {
                let next = stack.branches.dropFirst(index + 1).first { branches.contains($0) }
                branches.insert(branch, at: next.flatMap { branches.firstIndex(of: $0) } ?? branches.endIndex)
            }
            navigation = BranchStack(base: remote.base ?? stack.base, branches: branches, checkedOut: stack.checkedOut)
        }
        if navigation != stacking.navigation {
            stacking.navigation = navigation
        }
    }

    private var checkedOutPullRequest: PullRequestSummary? {
        let branch = stack.checkedOut
        if let listed = pullRequests.cachedListing(repositoryPath: repository.path, scope: .branch(branch)) {
            return listed.first { $0.state == "OPEN" }
        }
        let polled = pullRequests.branchSummary(repositoryPath: repository.path, branch: branch)
        return polled?.state == "OPEN" ? polled : nil
    }

    var registeredStackRequest: StackWork.Registration? {
        guard let own = checkedOutPullRequest, let standing = own.stackStanding, standing.isStacked else {
            return nil
        }

        return StackWork.Registration(model: ObjectIdentifier(self), pullRequest: own.number, standing: standing)
    }

    func loadRegisteredStack() async {
        stacking.registrationGeneration += 1
        let generation = stacking.registrationGeneration
        guard let request = registeredStackRequest else {
            return
        }

        func isCurrent() -> Bool {
            Task.isCancelled == false && generation == stacking.registrationGeneration
                && registeredStackRequest == request
        }

        let activity = "Reading the PR stack for " + repository.name
        do {
            let registered = try await github.registeredStack(
                containing: request.pullRequest, number: request.standing.number, repositoryPath: repository.path,
            )
            guard isCurrent() else {
                return
            }

            stacking.registered = registered.map { (request, $0) }
            updateStackNavigation()
            ServiceStatus.shared.recordSuccess(doing: activity)
        } catch where isCurrent() {
            ServiceStatus.shared.record(failure: error, doing: activity)
        } catch {
            // A different worktree or stack now owns the read.
        }
    }
}
