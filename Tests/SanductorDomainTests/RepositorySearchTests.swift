import SanductorDomain
import Testing

struct RepositorySearchTests {
    @Test
    func `a typed login can be chosen even when it also matches an organisation`() {
        let search = RepositorySearch(" brew ")
        #expect(search.owner == nil)
        #expect(search.results(owners: ["Homebrew"]) == ["brew", "Homebrew"])
        #expect(search.results(owners: ["Brew"], suggestions: ["Other/brew"]) == ["Brew", "Other/brew"])
    }

    @Test
    func `a slash scopes results to an arbitrary owner and accepts unlisted repositories`() {
        let search = RepositorySearch(" Another-User/Project_2.0\n")
        #expect(search.owner == "Another-User")
        #expect(search.results() == ["Another-User/Project_2.0"])
        #expect(search.results(suggestions: ["Another-User/Project_2.0-dev"]).first == "Another-User/Project_2.0")
        #expect(search.results(repositories: ["Other/Project_2.0", "Another-User/Project_2.0-dev"])
            .contains("Another-User/Project_2.0"))
        #expect(RepositorySearch("other/").results(repositories: ["Other/Project", "Another-User/Test"])
            == ["Other/Project"])
        #expect(RepositorySearch("other//").results(repositories: ["Other/Project"]).isEmpty)
        #expect(RepositorySearch("org/.github").results() == ["org/.github"])
    }

    @Test
    func `familiar fuzzy matches precede other matches but never an exact name`() {
        let suggestions = ["Homebrew/homebrew-core", "homebrew/HOMEBREW-CORE", "Other/brew"]
        let repositories = ["Homebrew/brew", "Homebrew/brew-tools", "Homebrew/homebrew-core", "Homebrew/unrelated"]
        let search = RepositorySearch("homebrew/brew")
        #expect(search.results(suggestions: suggestions, repositories: repositories)
            == ["Homebrew/brew", "Homebrew/homebrew-core", "Homebrew/brew-tools"])
        #expect(RepositorySearch("homebrew/brw")
            .results(suggestions: suggestions, repositories: repositories)
            .first == "Homebrew/homebrew-core")
        #expect(RepositorySearch("hbc").results(suggestions: suggestions).contains("Homebrew/homebrew-core"))
    }

    @Test
    func `work hours hide exact names and suggestions at either step`() {
        for query in ["", "Work", "work/", "WORK/code", "other/Secret", "other/secret.git"] {
            let search = RepositorySearch(query, hiddenOrganisations: ["work"], hiddenRepositories: ["other/secret"])
            #expect(search.owner?.lowercased() != "work")
            #expect(search.results(owners: ["Work"], suggestions: ["Work/code", "Other/secret"]).isEmpty)
        }
    }

    @Test(arguments: ["--help", "/name", "../name", "user/..", "user/.", "user//name", "user/repo/more"])
    func `invalid names do not offer a direct open`(query: String) {
        #expect(RepositorySearch(query).results().isEmpty)
    }
}
