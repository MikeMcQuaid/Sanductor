import Foundation
import SanductorDomain

public extension SessionService {
    /// Maintenance stays off the launch and sidebar refresh paths.
    @concurrent
    func maintainConversations() async {
        store.update { $0.discardUnusedCaches() }
        let sidebar = store.load().cachedSidebar
        let worktrees = Set(sidebar.flatMap(\.worktrees).map(\.path))
        await StackCache.shared.retain(worktrees: worktrees)
        await RepositoryFacts.shared.retain(sidebar: sidebar)
        ExternalEditSpool(directory: paths.editsDirectory).removeAbandonedReplies()
        do {
            try removeExpiredRepositoryTokens(nil, .now)
        } catch {
            PerformanceLog.recordMessage("Expiring repository tokens: " + error.localizedDescription, isError: true)
        }
        await expireConversations()
        await compressConversationBackups()
    }
}

extension SessionService {
    private static let retentionIndexBytes = 65_536

    @concurrent
    func expireConversations(now: Date = Date()) async {
        guard let state = await retentionState() else {
            return
        }

        let protected = state.openFiles.union(state.livePaths)
        let events = state.panes.filter { $0.isFinished == false }.map { pane in
            paths.eventsDirectory + "/" + pane.sessionName + ".jsonl"
        }
        PromptPayload.cleanTemporaryFiles(
            paths: paths, store: store, protectedPaths: protected.union(events), now: now,
        )
        var files = await backupRetentionFiles(now: now)
        for runner in runners {
            files += runner.conversationFiles(sandboxHome: paths.sandboxHome).compactMap { path, worktree in
                ConversationRetention.File(path: path, worktree: retentionWorktree(worktree))
            }
        }
        await removeExpiredFiles(files.filter { file in
            file.expired(now: now, livePaths: state.livePaths, openFiles: state.openFiles)
        })
        ConversationBackup(paths: paths).removeEmptyFolders(
            before: now.addingTimeInterval(-ConversationRetention.lifetime), protected: protected,
        )
    }

    @concurrent
    func cleanPromptFiles() async {
        let now = Date()
        guard store.load().temporaryPromptFiles.values.contains(where: { PromptPayload.hasExpired($0, now: now) }),
              let state = await retentionState()
        else {
            return
        }

        PromptPayload.clean(
            paths: paths,
            store: store,
            sessions: state.panes.map { pane in
                AgentSession(
                    name: pane.sessionName,
                    agent: nil,
                    status: pane.isFinished ? .finished : .running,
                    paneID: pane.paneID,
                    activity: pane.activity,
                )
            },
            protectedPaths: state.openFiles.union(state.livePaths),
            now: now,
        )
    }

    private func retentionState() async -> RetentionState? {
        guard let panes = try? await herdr.panes() else {
            return nil
        }

        let payload = "/usr/sbin/lsof -n -P -u " + launcher.sandboxUser.shellQuoted + " -Ffn"
        let command = NSUserName() == launcher.sandboxUser ? ["/bin/zsh", "-c", payload] : launcher.command(
            payload: payload,
            initialDirectory: paths.sandboxHome,
            sessionID: UUID().uuidString,
            sessionName: "sanductor-retention",
        )
        guard let opened = try? await processes.run(command, workingDirectory: "/", environment: [:]),
              opened.succeeded
        else {
            return nil
        }

        let lines = opened.standardOutput.split(separator: "\n").map(String.init)
        let openFiles = Set(lines.filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) })
        var livePaths = Set(panes.filter { $0.isFinished == false }.map(\.currentPath))
        for (previous, line) in zip(lines, lines.dropFirst()) where previous == "fcwd" && line.hasPrefix("n/") {
            livePaths.insert(String(line.dropFirst()))
        }
        return RetentionState(panes: panes, openFiles: openFiles, livePaths: livePaths)
    }

    private func removeExpiredFiles(_ files: [ConversationRetention.File]) async {
        var commands = [String]()
        for file in files {
            guard Task.isCancelled == false else {
                return
            }
            guard file.unchanged else {
                continue
            }

            if file.path.hasPrefix(paths.appDirectory + "/") || NSUserName() == launcher.sandboxUser {
                try? FileManager.default.removeItem(atPath: file.path)
            } else {
                // Originals belong to the sandbox account; batch the owner-side retry.
                guard file.path.hasPrefix(paths.sandboxHome + "/"), file.unchanged else {
                    continue
                }

                let path = file.path.shellQuoted
                let stamp = "\(Int(file.modified.timeIntervalSince1970)):\(file.size)".shellQuoted
                commands.append(
                    "if [ ! -L " + path + " ] && [ -f " + path + " ] && [ \"$(/usr/bin/stat -f '%m:%z' "
                        + path + ")\" = " + stamp + " ]; then /bin/rm -f -- " + path + "; fi",
                )
                if commands.count == 100 {
                    await removeExpiredOriginals(commands)
                    commands.removeAll()
                }
            }
        }
        if commands.isEmpty == false {
            await removeExpiredOriginals(commands)
        }
    }

    private func retentionWorktree(_ path: String?) -> String? {
        guard let path, path.hasPrefix(paths.sharedWorkspace + "/") else {
            return nil
        }

        return path
    }

    private func removeExpiredOriginals(_ commands: [String]) async {
        let command = launcher.command(
            payload: commands.joined(separator: "\n"),
            initialDirectory: paths.sandboxHome,
            sessionID: UUID().uuidString,
            sessionName: "sanductor-retention",
        )
        _ = try? await processes.run(command, workingDirectory: "/", environment: [:])
    }

    @concurrent
    func backupRetentionFiles(now: Date) async -> [ConversationRetention.File] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: paths.appDirectory)) ?? []
        var files = [ConversationRetention.File]()
        for name in names where name == "conversations" || name.hasPrefix(".agentide-backup-") {
            let root = paths.appDirectory + "/" + name
            guard (try? manager.attributesOfItem(atPath: root)[.type]) as? FileAttributeType == .typeDirectory else {
                continue
            }

            if name != "conversations" {
                let marker = root + "/.retention-start"
                guard let started = (try? manager.attributesOfItem(atPath: marker)[.modificationDate]) as? Date else {
                    try? Data().write(to: URL(filePath: marker), options: .withoutOverwriting)
                    continue
                }
                guard now.timeIntervalSince(started) > ConversationRetention.lifetime else {
                    continue
                }
            }
            let paths = ConversationRetention.files(under: root)
            var worktrees = [String: String]()
            for path in paths where path.hasSuffix("/conversation.json") || path.hasSuffix("/conversation.json.gz") {
                let data: Data?
                if path.hasSuffix(".gz") {
                    let result = try? await FoundationProcessRunner().run(
                        ["/usr/bin/gzip", "-cd", "--", path],
                        workingDirectory: "/",
                        environment: [:],
                        outputLimit: Self.retentionIndexBytes,
                    )
                    data = result?.succeeded == true ? result.map { Data($0.standardOutput.utf8) } : nil
                } else {
                    data = try? Data(contentsOf: URL(filePath: path))
                }
                if let data, let index = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
                    worktrees[URL(filePath: path).deletingLastPathComponent().path] = index["worktreePath"]
                }
            }
            files += paths.filter { $0.hasSuffix("/.retention-start") == false }.compactMap { path in
                ConversationRetention.File(
                    path: path,
                    worktree: retentionWorktree(worktrees[URL(filePath: path).deletingLastPathComponent().path]),
                )
            }
        }
        return files
    }
}

// MARK: - RetentionState

private struct RetentionState {
    let panes: [HerdrPane]
    let openFiles: Set<String>
    let livePaths: Set<String>
}
