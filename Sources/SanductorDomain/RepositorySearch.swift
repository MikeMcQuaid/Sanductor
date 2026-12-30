import Foundation

/// The repository finder accepts a login, a fuzzy search or an exact owner/name.
public struct RepositorySearch {
    // MARK: Lifecycle

    /// Apply the current Work hours exclusions to suggestions and typed names.
    public init(_ query: String, hiddenOrganisations: Set<String> = [], hiddenRepositories: Set<String> = []) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hiddenOrganisations = hiddenOrganisations
        self.hiddenRepositories = hiddenRepositories
    }

    // MARK: Public

    /// A slash commits the owner, so typing the name never starts another listing.
    public var owner: String? {
        guard let slash = query.firstIndex(of: "/"), slash == query.lastIndex(of: "/") else {
            return nil
        }

        let login = String(query[..<slash])
        return GitHubRemote.isOwner(login) && hiddenOrganisations.contains(login.lowercased()) == false ? login : nil
    }

    /// Keep the typed name available even when another result also matches.
    public func results(owners: [String] = [], suggestions: [String] = [], repositories: [String] = []) -> [String] {
        let scopedOwner = owner?.lowercased()
        let typed = query.lowercased()
        var seen = Set<String>()

        func visible(_ name: String) -> Bool {
            let key = name.lowercased()
            let login = String(key.prefix { $0 != "/" })
            return (scopedOwner == nil || scopedOwner == login)
                && hiddenOrganisations.contains(login) == false && hiddenRepositories.contains(key) == false
                && seen.insert(key).inserted
        }

        if scopedOwner == nil {
            guard query.contains("/") == false else {
                return []
            }

            var matches = FuzzyMatcher.rank((owners + suggestions).filter(visible), query: query)
            if GitHubRemote.isOwner(query), visible(query) {
                matches.insert(query, at: 0)
            }
            return matches
        }

        let filter = query.last == "/" ? "" : query
        var matches = FuzzyMatcher.rank(suggestions.filter(visible), query: filter)
        matches += FuzzyMatcher.rank(repositories.filter(visible), query: filter)
        if let exact = matches.firstIndex(where: { $0.lowercased() == typed }) {
            matches.insert(matches.remove(at: exact), at: 0)
        } else if GitHubRemote.repositoryName(in: query) != nil, visible(query) {
            // A suggestion must not take Return from a pasted name while the listing loads.
            matches.insert(query, at: repositories.isEmpty ? 0 : min(1, matches.count))
        }
        return matches
    }

    // MARK: Private

    private let query: String
    private let hiddenOrganisations: Set<String>
    private let hiddenRepositories: Set<String>
}
