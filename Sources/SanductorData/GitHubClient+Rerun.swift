import Foundation
import SanductorDomain

extension GitHubClient {
    struct CheckJobUnavailable: LocalizedError {
        var errorDescription: String? {
            "GitHub could not identify this Actions job. Refresh its checks and try again."
        }
    }

    /// Reruns one failed job or all failures in its workflow, including dependent jobs.
    public func rerunCheck(repositoryPath: String, check: PullRequestCheck, failedOnly: Bool) async throws {
        guard check.canRerun, let runID = check.runID, let repository = GitHubRemote.fullName(ofURL: check.link) else {
            throw CheckJobUnavailable()
        }

        var arguments = ["run", "rerun", String(runID), "--repo", repository]
        if failedOnly {
            arguments += ["--failed"]
        } else {
            // swiftformat:disable:next acronyms
            try await arguments += ["--job", String(checkJob(repositoryPath: repositoryPath, check: check).databaseId)]
        }
        try await gh(arguments, in: repositoryPath)
    }

    /// Check links can carry check-run IDs rather than the job database IDs.
    func checkJob(repositoryPath: String, check: PullRequestCheck) async throws -> RunJob {
        guard let runID = check.runID, let repository = GitHubRemote.fullName(ofURL: check.link) else {
            throw CheckJobUnavailable()
        }

        let jobs = try await runJobReads.run(key: [repositoryPath, repository, String(runID)]) {
            let result = try await gh(
                ["run", "view", String(runID), "--repo", repository, "--json", "jobs", "--jq", ".jobs"],
                in: repositoryPath,
            )
            return try JSONDecoder().decode([RunJob].self, from: Data(result.standardOutput.utf8))
        }
        let linked = jobs.filter { job in
            guard let link = job.url, let jobRepository = GitHubRemote.fullName(ofURL: link),
                  jobRepository.caseInsensitiveCompare(repository) == .orderedSame
            else {
                return false
            }

            return URL(string: link)?.path.dropFirst(jobRepository.count + 1)
                == URL(string: check.link)?.path.dropFirst(repository.count + 1)
        }
        let matching = linked.isEmpty ? jobs.filter { $0.name == check.name } : linked
        guard matching.count == 1, let job = matching.first else {
            throw CheckJobUnavailable()
        }

        return job
    }
}
