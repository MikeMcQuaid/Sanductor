import Foundation
import SanductorData
import SanductorDomain
import TerminalUI

/// The sidebar the last run left behind: written on every
/// reading and painted before the first one, so the window opens
/// on its own rows and its own selection rather than on an empty
/// frame. Only what herdr owns arrives late.
extension DashboardModel {
    /// The models and efforts an agent offers, and what to start on:
    /// models the CLI reported at startup when it answered, the
    /// cached catalogue while discovery is in flight.
    public func launchChoices(for agent: AgentKind) -> AgentChoices {
        let fallback = service.launchChoices(for: agent)
        let models = discoveredModels[agent] ?? fallback.models
        let defaults = service.launchDefaults(for: agent, models: models)
        return AgentChoices(
            models: models,
            efforts: fallback.efforts,
            defaultModel: defaults.model,
            defaultEffort: defaults.effort,
            modelEfforts: modelCatalogues[agent]?.efforts ?? [:],
            modelDefaultEfforts: modelCatalogues[agent]?.defaultEfforts ?? [:],
            names: modelNames[agent] ?? [:],
            version: installedVersions[agent],
            isAvailable: availableAgents.contains(agent),
        )
    }

    func discoverModels(retryingFailures: Bool = true) async {
        guard isDiscoveringModels == false else {
            return
        }

        let known = store.load()
        let changed = AgentKind.allCases
            .map { (agent: $0, stamp: service.installationStamp(for: $0)) }
            .filter { agent, stamp in
                modelInstallations[agent] != stamp || (retryingFailures
                    && (known.modelCatalogues[agent.rawValue] == nil || reportedModelDiscoveryFailures.contains(agent)))
            }
        guard changed.isEmpty == false else {
            return
        }

        isDiscoveringModels = true
        await withDiscardingTaskGroup { tasks in
            for (agent, stamp) in changed {
                modelInstallations[agent] = stamp
                tasks.addTask {
                    await self.refreshModels(for: agent, known: known)
                }
            }
        }
        isDiscoveringModels = false
        publishSessionChoices()
        // An upgrade can arrive while the previous listing is in flight.
        await discoverModels(retryingFailures: false)
    }

    /// Refreshes one catalogue. Uninstalled agents and failures already reported get one quiet try.
    private func refreshModels(for agent: AgentKind, known: AppMetadata) async {
        let stamp = await service.modelListingStamp(for: agent)
        // Kept empty: a failed probe leaves the stamp leading with "#".
        if let version = stamp?.split(separator: "#", omittingEmptySubsequences: false).first,
           version.isEmpty == false
        {
            installedVersions[agent] = String(version)
        }
        guard stamp == nil || stamp != known.discoveredModelsVersion[agent.rawValue]
            || known.modelCatalogues[agent.rawValue] == nil
        else {
            return
        }

        let discover = { try await self.service.discoverModels(for: agent) }
        let catalogue: AgentModelCatalogue?
        if availableAgents.contains(agent), reportedModelDiscoveryFailures.contains(agent) == false {
            catalogue = await ErrorLog.shared.attemptingTwice(agent.displayName + " model discovery", discover)
            if catalogue == nil {
                reportedModelDiscoveryFailures.insert(agent)
            }
        } else {
            catalogue = try? await discover()
        }
        guard let catalogue else {
            return
        }

        reportedModelDiscoveryFailures.remove(agent)
        discoveredModels[agent] = catalogue.models
        modelNames[agent] = catalogue.names
        modelCatalogues[agent] = catalogue
        store.update { metadata in
            metadata.discoveredModels[agent.rawValue] = catalogue.models
            metadata.discoveredModelsVersion[agent.rawValue] = stamp
            metadata.modelCatalogues[agent.rawValue] = catalogue
        }
    }

    func readModelNames() {
        for agent in AgentKind.allCases {
            modelNames[agent] = service.modelNames(for: agent)
        }
    }

    func restoreDiscoveredModels() {
        let metadata = store.load()
        for agent in AgentKind.allCases {
            modelCatalogues[agent] = metadata.modelCatalogues[agent.rawValue]
            discoveredModels[agent] = metadata.modelCatalogues[agent.rawValue]?.models
        }
    }

    /// Paints the remembered sidebar, selection included.
    func restoreCachedSidebar() {
        let cached = store.load().cachedSidebar
        groups = cached.map { cached in
            let repository = Repository(name: cached.name, path: cached.path, fullName: cached.fullName)
            let items = cached.worktrees.map { worktree in
                WorktreeItem(
                    worktree: Worktree(
                        repositoryName: cached.name,
                        repositoryPath: cached.path,
                        branch: worktree.branch,
                        path: worktree.path,
                        isHostDirectory: worktree.isHostDirectory,
                    ),
                    session: nil,
                    isDirty: worktree.isDirty,
                    aheadOfUpstream: worktree.aheadOfUpstream,
                    aheadOfDefault: worktree.aheadOfDefault,
                    behindDefault: worktree.behindDefault,
                    behindUpstream: worktree.behindUpstream,
                    lastActivityAt: worktree.lastActivityAt,
                    revision: worktree.revision,
                    onlyPublishedChanges: worktree.onlyPublishedChanges ?? false,
                    configurationError: worktree.configurationError,
                )
            }
            return RepositoryGroup(
                repository: repository,
                items: items,
                defaultBranch: cached.defaultBranch,
                localBranches: cached.localBranches ?? [],
            )
        }
        // The stacks the last run derived come back with the rows,
        // and count as fresh for one interval: the first reading
        // otherwise derived every one of them in its first second.
        for worktree in cached.flatMap(\.worktrees) where worktree.stackCheckedOut != nil {
            derivedStacks[worktree.path] = BranchStack(
                base: worktree.stackBase,
                branches: worktree.stackBranches,
                checkedOut: worktree.stackCheckedOut ?? worktree.branch,
            )
            nextStackDerivation[worktree.path] = Date().addingTimeInterval(Self.stackInterval)
        }
        awaitedSessions = Set(
            cached.flatMap(\.worktrees).filter(\.hasSession).map(\.path),
        )
        if groups.isEmpty == false {
            hasLoaded = true
            let stored = UserDefaults.standard.string(forKey: Self.selectedWorktreeKey)
            selection = groups.flatMap(\.items).first { $0.worktree.path == stored }
            hasRestoredSelection = selection != nil
        }
    }

    func cacheSidebar(_ groups: [RepositoryGroup]) {
        // Placeholders are what a creation looks like while it runs;
        // remembering one meant a failed creation came back on every
        // launch as a row nothing could delete.
        let real = groups.map { group in
            var kept = group
            kept.items = group.items.filter { $0.isPlaceholder == false }
            return kept
        }
        let cached = real.map { group in
            var cached = CachedRepository()
            cached.name = group.repository.name
            cached.fullName = group.repository.fullName
            cached.path = group.repository.path
            cached.defaultBranch = group.defaultBranch
            cached.localBranches = group.localBranches
            cached.worktrees = group.items.map { item in
                var worktree = CachedWorktree()
                worktree.branch = item.worktree.branch
                worktree.path = item.worktree.path
                worktree.isHostDirectory = item.worktree.isHostDirectory
                worktree.isDirty = item.isDirty
                worktree.configurationError = item.configurationError
                worktree.aheadOfUpstream = item.aheadOfUpstream
                worktree.aheadOfDefault = item.aheadOfDefault
                worktree.behindDefault = item.behindDefault
                worktree.behindUpstream = item.behindUpstream
                worktree.lastActivityAt = item.lastActivityAt
                worktree.revision = item.revision
                worktree.onlyPublishedChanges = item.onlyPublishedChanges
                worktree.hasSession = item.session != nil
                if let stack = derivedStacks[item.worktree.path] {
                    worktree.stackBase = stack.base
                    worktree.stackBranches = stack.branches
                    worktree.stackCheckedOut = stack.checkedOut
                }
                return worktree
            }
            return cached
        }
        store.update { $0.cachedSidebar = cached }
        publishSidebar(real)
    }

    /// Refreshes the Mac rows and iPhone snapshot from the shared PR and Autofix state.
    public func pullRequestCacheDidChange() {
        pullRequestCacheGeneration += 1
        // The first live listing supplies the pane IDs missing from the launch cache.
        if publishedSidebar.isEmpty == false {
            publishSidebar(groups)
        }
    }

    private func publishSidebar(_ groups: [RepositoryGroup]) {
        let sidebar = groups.map { group in
            let hidden = isWorkHidden(group.repository)
            let items = hidden ? [] : group.items.filter { item in
                item.isPlaceholder == false && item.worktree.isHostDirectory == false && item.session?.paneID != nil
            }
            return SidebarRepository(
                name: group.repository.name,
                owner: group.repository.owner,
                worktrees: items.map(\.worktree.path),
                entries: items.map(sidebarEntry),
                lastActivityAt: SessionService.repositoryActivity(of: group),
                fullName: group.repository.fullName,
                defaultBranch: group.defaultBranch,
                isHidden: hidden,
            )
        }
        if sidebar != publishedSidebar, service.publishSidebar(sidebar) {
            publishedSidebar = sidebar
        }
    }

    private func sidebarEntry(_ item: WorktreeItem) -> SidebarEntry {
        let feedback = feedbackLoop(for: item)
        let state = sidebarState(for: item)
        return SidebarEntry(
            target: SidebarTarget(item.worktree),
            status: state.status,
            activity: item.session?.activity,
            block: block(for: item),
            pullRequest: pullRequest(for: item).map(SidebarPullRequest.init),
            stackStanding: stackStanding(for: item),
            lastEventAt: state.date,
            hasUnpushedCommits: state.needsPush,
            feedbackPhase: feedback?.feedbackPhase,
            paneID: item.session?.paneID,
            transcriptPath: item.session?.transcriptPath,
        )
    }
}
