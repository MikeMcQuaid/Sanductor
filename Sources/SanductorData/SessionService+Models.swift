import Foundation
import SanductorDomain

/// What models an agent offers: its own listing where it has one,
/// and nothing to ask where it has none. Split from the sources for
/// length.
public extension SessionService {
    /// Asks the agent's CLI for its current models, throwing why
    /// when the command fails or yields nothing. The CLI runs inside
    /// the sandbox, where sessions run it anyway; running it as the
    /// host user made macOS prompt for broad disk access.
    func discoverModels(for agent: AgentKind) async throws -> AgentModelCatalogue {
        let runner = runner(for: agent)
        let argv = launcher.command(
            payload: runner.modelListingCommand.joined(separator: " "),
            initialDirectory: launcher.sharedWorkspace,
            sessionID: UUID().uuidString,
            sessionName: "sanductor-model-listing",
        )
        let result = try await processes.run(argv, workingDirectory: nil, environment: [:])
        guard result.succeeded else {
            let detail = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SessionServiceError(detail.isEmpty ? "exit status " + String(result.status) : detail)
        }
        guard let catalogue = runner.modelCatalogue(from: result.standardOutput), catalogue.models.isEmpty == false
        else {
            throw SessionServiceError("its answer listed no models")
        }

        return catalogue
    }

    /// Watches the directories where agent upgrades replace their executables.
    func makeModelWatcher() -> WorkspaceWatcher {
        WorkspaceWatcher(roots: Quarantine.homebrewBinaries + [
            paths.sandboxHome + "/.local",
            paths.userTemplateDirectory + "/.local",
            paths.userTemplateDirectory + "/bin",
        ])
    }

    /// Detects symlink upgrades, atomic replacements and in-place updates.
    func installationStamp(for agent: AgentKind) -> String {
        runner(for: agent)
            .binaryDirectories(in: paths)
            .map { directory in
                let path = URL(filePath: directory + "/" + agent.rawValue).resolvingSymlinksInPath().path
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                let inode = attributes?[.systemFileNumber] as? UInt64
                let permissions = attributes?[.posixPermissions] as? UInt16
                let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970
                return [path, inode?.description ?? "", permissions?.description ?? "", modified?.description ?? ""]
                    .joined(separator: "#")
            }
            .joined(separator: "\n")
    }

    /// What identifies the answer a listing would give: the CLI's
    /// own version, and where the list comes from a cache the server
    /// rewrites, that file's modification time as well. Keyed on the
    /// version alone, a model added server-side stayed missing from
    /// the picker until the CLI itself was upgraded.
    func modelListingStamp(for agent: AgentKind) async -> String? {
        // Invalidate catalogues from the earlier cache parser, including missing effort lists.
        let version = await probeVersion(of: agent).map { $0 + "#catalogue2" }
        guard let file = runner(for: agent).modelCacheFile else {
            return version
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: paths.sandboxHome + "/" + file)
        let modified = attributes?[.modificationDate] as? Date
        return (version ?? "") + "#" + (modified?.timeIntervalSince1970.description ?? "")
    }

    /// The fuller names an agent reports for its own models, by the
    /// name `--model` takes. Read from the file the agent keeps
    /// rather than written here, so a new version names itself the
    /// first time it is used.
    func modelNames(for agent: AgentKind) -> [String: String] {
        if let catalogue = store.load().modelCatalogues[agent.rawValue] {
            return catalogue.names
        }
        guard let file = runner(for: agent).modelNamesFile,
              let data = FileManager.default.contents(atPath: paths.sandboxHome + "/" + file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }

        return ClaudeModelNames.names(fromIdentifiers: Self.modelIdentifiers(inClaudeState: json))
    }

    /// Every model identifier Claude Code's state names: the options
    /// it was offered, and the usage it recorded per project.
    static func modelIdentifiers(inClaudeState json: [String: Any]) -> [String] {
        var identifiers = [String]()
        let offered = json["additionalModelOptionsCache"] as? [[String: Any]] ?? []
        identifiers += offered.compactMap { $0["value"] as? String }
        let projects = json["projects"] as? [String: Any] ?? [:]
        for project in projects.values {
            let usage = (project as? [String: Any])?["lastModelUsage"] as? [String: Any] ?? [:]
            identifiers += usage.keys
        }
        return identifiers
    }

    /// What a picker starts on for an agent: the first model it
    /// offers and the effort the CLI itself would use. A form that
    /// opens on nothing makes the first thing anyone does a choice
    /// between names they have to look up.
    func launchDefaults(for agent: AgentKind, models: [String]) -> (model: String, effort: String) {
        let model = models.first ?? ""
        let catalogue = store.load().modelCatalogues[agent.rawValue]
        let levels = catalogue?.efforts[model] ?? []
        let preferred = catalogue?.defaultEfforts[model] ?? runner(for: agent).defaultEffort ?? ""
        return (model, levels.contains(preferred) ? preferred : levels.first ?? "")
    }

    /// Rejects stale saved settings as well as combinations submitted
    /// outside the pickers, and returns the options to launch with:
    /// the CLI's own defaults while its models were never discovered,
    /// so a broken listing cannot stop an agent starting.
    @discardableResult
    internal func validate(_ options: AgentLaunchOptions, for agent: AgentKind) throws -> AgentLaunchOptions {
        guard let catalogue = store.load().modelCatalogues[agent.rawValue] else {
            return AgentLaunchOptions(repositoryTokenID: options.repositoryTokenID)
        }
        guard catalogue.supports(model: options.model, effort: options.effort) else {
            throw SessionServiceError("The selected " + agent.displayName
                + " model and effort are not supported together. Choose a current model and effort in Settings.")
        }

        return options
    }
}

// MARK: - AgentVersions

/// Session launches and model discovery can ask for the same binary concurrently.
actor AgentVersions {
    // MARK: Internal

    func version(of agent: AgentKind, in service: SessionService) async -> String? {
        let installation = service.installationStamp(for: agent)
        let result: Task<String?, Never>
        if let probe = probes[agent], probe.installation == installation {
            if let version = probe.version {
                return version
            }
            result = probe.result
        } else {
            result = Task {
                await service.readVersion(of: agent)
            }
            probes[agent] = Probe(installation: installation, result: result)
        }
        let version = await result.value
        if probes[agent]?.result == result {
            if let version {
                probes[agent]?.version = version
            } else {
                probes[agent] = nil
            }
        }
        return version
    }

    func cachedVersion(of agent: AgentKind, in service: SessionService) -> String? {
        guard let probe = probes[agent], probe.installation == service.installationStamp(for: agent) else {
            return nil
        }

        return probe.version
    }

    // MARK: Private

    private struct Probe {
        let installation: String
        let result: Task<String?, Never>
        var version: String?
    }

    private var probes: [AgentKind: Probe] = [:]
}
