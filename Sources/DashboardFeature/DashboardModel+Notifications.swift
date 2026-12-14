import AppKit
import Foundation
import SanductorCloud
import SanductorData
import SanductorDomain
import TerminalUI
import UserNotifications

/// Poll-to-poll change detection posting user notifications. One
/// notification per worktree per poll, the most decided state first:
/// a completed turn beats needing input. Settings decides which
/// events notify and what each sounds like; an exit posts nothing.
extension DashboardModel {
    func notifyChanges(from old: [RepositoryGroup], to new: [RepositoryGroup]) {
        // Uniquing, not trapping: duplicate ids would crash the poll.
        let oldItems = Dictionary(old.flatMap(\.items).map { ($0.id, $0) }) { first, _ in first }
        for item in new.flatMap(\.items) {
            guard let previous = oldItems[item.id] else {
                continue
            }

            if previous.worktree.branch == item.worktree.branch, (previous.aheadOfUpstream ?? 0) > 0,
               item.aheadOfUpstream == 0, pullRequests.pushedTip(for: item.worktree) == nil,
               let summary = pullRequest(for: item),
               let state = store.load().pullRequestAutomation[PullRequestAutomation.key(for: summary.url)],
               state.resolutions.isEmpty == false
            {
                PerformanceLog.recordMessage(
                    "Resolve on push " + summary.url + ": no unpushed commits remain on " + item.worktree.branch
                        + "; checking the published head",
                    isError: false,
                    enabled: true,
                )
                pullRequests.invalidate(repositoryPath: item.worktree.repositoryPath, number: summary.number)
            }
            guard let session = item.session else {
                continue
            }

            let body = "\(item.worktree.repositoryName): \(item.worktree.branch)"
            let completedTurn = previous.session?.activity == .working && session.activity == .done
            if completedTurn {
                if feedbackStatus(for: item) == nil {
                    post(.done, item.worktree, title: "Agent finished", body: body)
                }
                // The turn is assumed to have committed, so the
                // branch's pull request stamps are forgotten here,
                // just before this same reading's pull request pass:
                // it re-asks at once instead of waiting out the tier.
                pullRequests.invalidateBranch(
                    repositoryPath: item.worktree.repositoryPath,
                    branch: item.worktree.branch,
                )
            } else if previous.session?.activity != .blocked, session.activity == .blocked {
                post(.blocked, item.worktree, title: "Agent needs input", body: body)
            }
        }
        updateDockBadge(for: new)
    }

    func notifyFeedbackChanges() {
        let current = store.load().pullRequestAutomation
        defer { notifiedFeedback = current }
        for (key, state) in current {
            guard let notice = FeedbackNotice.change(from: notifiedFeedback[key], to: state) else {
                continue
            }

            let name = URL(fileURLWithPath: state.repositoryPath).lastPathComponent
                + (state.number > 0 ? " #" + String(state.number)
                    : ": " + URL(fileURLWithPath: state.localWorktreePath ?? state.repositoryPath).lastPathComponent)
            post(
                notice == .finished ? .done : .blocked,
                repositoryPath: state.repositoryPath,
                path: state.localWorktreePath ?? state.repositoryPath,
                title: notice == .finished ? "Autofix finished" : "Autofix needs attention",
                body: name + "\n" + (state.isLoopRunning
                    ? state.activityStatus : state.lastResult),
            )
        }
    }

    func updateDockBadge(for groups: [RepositoryGroup]) {
        let attention = groups.flatMap(\.items).count { item in
            item.session?.activity == .blocked && NotificationPreferences.badges
                && silencesWork(repositoryPath: item.worktree.repositoryPath) == false
        }
        NSApp?.dockTile.badgeLabel = attention > 0 ? String(attention) : nil
    }

    // MARK: Private

    private func silencesWork(repositoryPath: String) -> Bool {
        guard let repository = groups.first(where: { $0.repository.path == repositoryPath })?.repository else {
            return false
        }

        return AppSettings.workMode.silences(repository, at: Date())
    }

    private func post(_ event: NotificationPreferences.Event, _ worktree: Worktree, title: String, body: String) {
        post(event, repositoryPath: worktree.repositoryPath, path: worktree.path, title: title, body: body)
    }

    /// Posts on the Mac and, when chosen, sends to the iPhone; each
    /// has its own toggle.
    private func post(
        _ event: NotificationPreferences.Event, repositoryPath: String, path: String, title: String, body: String,
    ) {
        guard silencesWork(repositoryPath: repositoryPath) == false else {
            return
        }

        PhoneAlerts.send(event, title: title, body: body, path: path)
        guard NotificationPreferences.notifies(event) else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
            identifier: PhoneNotifications.recordName(event.phoneKind, path: path),
            content: content,
            trigger: nil,
        )
        UNUserNotificationCenter.current().add(request)
        // The event's chosen sound plays whether or not banners are
        // allowed to; silence is a choice.
        CompletionSound.play(path: NotificationPreferences.sound(for: event))
    }
}
