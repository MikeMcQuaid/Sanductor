import Foundation
import SanductorData
import SanductorDomain
import TerminalUI

/// Copies complete job diagnostics through the shared paste-size limit.
extension PullRequestsModel {
    typealias LogProgress = @MainActor @Sendable (Int, Int) -> Void

    func copyCheckLog(
        _ check: PullRequestCheck, for summary: PullRequestSummary, to clipboard: ClipboardCopy,
    ) async -> Bool {
        do {
            let document = try await fetchCheckLog(check, false)
            return await copy(document, showTimestamps: false, for: summary, to: clipboard)
        } catch {
            report("Could not copy " + check.displayName + "'s log: " + error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func copy(
        _ document: CheckLogDocument,
        showTimestamps: Bool,
        for summary: PullRequestSummary,
        to clipboard: ClipboardCopy,
    ) async -> Bool {
        let prefix = feedbackPrefix(for: summary)
        return await clipboard.writeText { [preparePrompt] in
            try preparePrompt(prefix + document.plainText(showTimestamps: showTimestamps))
        }
    }

    func includesOptionalLogs(for summary: PullRequestSummary) -> Bool {
        _ = checkCopyGeneration
        return store.load().includeOptionalCheckLogs[AppMetadata.threadsKey(
            repositoryPath: repository.path, number: summary.number,
        )] ?? false
    }

    func setIncludesOptionalLogs(_ include: Bool, for summary: PullRequestSummary) {
        store.update { metadata in
            metadata.includeOptionalCheckLogs[AppMetadata.threadsKey(
                repositoryPath: repository.path, number: summary.number,
            )] = include
        }
        checkCopyGeneration += 1
    }

    /// The Actions run ids among a pull request's failing checks,
    /// each once, in order; checks from elsewhere have no log here.
    nonisolated static func runIDs(in links: [String]) -> [Int] {
        var seen = Set<Int>()
        return links.compactMap { link in
            guard let range = link.firstRange(of: "/actions/runs/") else {
                return nil
            }

            let digits = link[range.upperBound...].prefix(while: \.isNumber)
            return Int(digits)
        }
        .filter { seen.insert($0).inserted }
    }

    nonisolated static func copyableFailingChecks(
        in summary: PullRequestSummary, includeOptional: Bool = false,
    ) -> [PullRequestCheck] {
        let required = Set(summary.failingCheckLinks)
        return (summary.checkDetails ?? []).filter { check in
            (includeOptional
                ? ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED"]
                .contains(check.conclusion)
                : required.contains(check.link)) && check.canReadLog
        }
    }

    /// Every selected failing job's diagnostics under its heading.
    @concurrent
    func failingLogs(
        for summary: PullRequestSummary,
        failedStepsOnly: Bool = true,
        progress: LogProgress? = nil,
    ) async throws -> String {
        if summary.checkDetails != nil {
            let includeOptional = await includesOptionalLogs(for: summary)
            let checks = Self.copyableFailingChecks(in: summary, includeOptional: includeOptional)
            let logs = try await Self.readLogs(checks, progress: progress) { check in
                let document: CheckLogDocument?
                do {
                    document = try await self.fetchCheckLog(check, failedStepsOnly)
                } catch is GitHubClient.JobLogUnavailable where check.conclusion == "CANCELLED" {
                    document = nil
                }
                return document.map { "## " + check.name + "\n" + $0.plainText(showTimestamps: false) }
            }
            if logs.isEmpty == false {
                return logs.joined(separator: "\n\n")
            }
            let selected = (summary.checkDetails ?? []).filter { check in
                includeOptional || summary.failingCheckLinks.contains(check.link)
            }
            if selected.isEmpty == false,
               selected.allSatisfy({ check in
                   check.isComplete && ["CANCELLED", "SKIPPED", "SUCCESS", "NEUTRAL"].contains(check.conclusion)
               }),
               selected.contains(where: { ["CANCELLED", "SKIPPED"].contains($0.conclusion) })
            {
                return "Cancelled or skipped checks produced no logs."
            }
            throw GitHubClient.RunLogsUnavailable(
                failedJobs: summary.failingCheckLinks.count, links: summary.failingCheckLinks,
            )
        }
        let runs = try await Self.readLogs(Self.runIDs(in: summary.failingCheckLinks), progress: progress) { runID in
            try await "## Run " + String(runID) + "\n" + self.fetchFailedRunLog(runID)
        }
        guard runs.isEmpty == false else {
            throw GitHubClient.RunLogsUnavailable(failedJobs: 0)
        }

        return runs.joined(separator: "\n\n")
    }

    /// Limit simultaneous downloads while keeping paste order independent of completion order.
    @concurrent
    private static func readLogs<Item: Sendable>(
        _ items: [Item],
        progress: LogProgress?,
        read: @escaping @Sendable (Item) async throws -> String?,
    ) async throws -> [String] {
        typealias LogResult = (index: Int, result: Result<String?, any Error>)
        let readAt: @Sendable (Int) async -> LogResult = { index in
            do {
                return try await (index, .success(read(items[index])))
            } catch {
                return (index, .failure(error))
            }
        }
        let limit = 4
        await progress?(0, items.count)
        let results = await withTaskGroup(of: LogResult.self) { group in
            for index in 0 ..< min(limit, items.count) {
                group.addTask { await readAt(index) }
            }
            var results = [LogResult]()
            for await result in group {
                results.append(result)
                await progress?(results.count, items.count)
                let next = limit + results.count - 1
                if next < items.count {
                    group.addTask { await readAt(next) }
                }
            }
            return results.sorted { $0.index < $1.index }
        }
        let logs = results.compactMap { try? $0.result.get() }
        if logs.isEmpty {
            for result in results {
                _ = try result.result.get()
            }
        }
        return logs
    }

    /// Copies the failing logs to the clipboard; false opens the
    /// errors surface, and a pull request whose failing checks are
    /// not Actions runs has nothing to copy.
    func copyFailingLogs(_ summary: PullRequestSummary, to clipboard: ClipboardCopy, failedStepsOnly: Bool = true)
        async -> Bool
    {
        guard logCopyProgress == nil else {
            return false
        }

        let links = includesOptionalLogs(for: summary)
            ? (summary.checkDetails ?? []).map(\.link) : summary.failingCheckLinks
        let runs = Self.runIDs(in: links)
        guard runs.isEmpty == false else {
            report("None of #" + String(summary.number) + "'s failing checks is an Actions run; open them instead.")
            return false
        }

        logCopyProgress = "Copying"
        defer { logCopyProgress = nil }
        do {
            let text = try await failingLogs(for: summary, failedStepsOnly: failedStepsOnly) { completed, total in
                self.logCopyProgress = "Copying " + String(completed) + "/" + String(total)
            }
            let prefix = feedbackPrefix(for: summary)
            guard await clipboard.writeText({ [preparePrompt] in
                try preparePrompt(prefix + text)
            }) else {
                return false
            }

            note("Copied the available failing check logs from #" + String(summary.number) + ".")
            return true
        } catch let error as GitHubClient.RunLogsUnavailable {
            // Only a run GitHub has yet to publish is a "yet".
            report("Nothing to copy from #" + String(summary.number) + " yet: " + error.localizedDescription)
            return false
        } catch {
            // Anything else (no network, no `gh` credentials) is said
            // as what it is: waiting will not cure it.
            report("Could not read #" + String(summary.number) + "'s failing logs: " + error.localizedDescription)
            return false
        }
    }
}
