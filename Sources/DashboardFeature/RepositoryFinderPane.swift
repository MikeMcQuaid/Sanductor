import SanductorDomain
import SwiftUI
import TerminalUI

// MARK: - RepositoryFinderPane

/// Browse an owner, search familiar repositories or type any GitHub
/// owner/name. Picking a cloned repository jumps to it. Other picks
/// clone into the workspace first.
public struct RepositoryFinderPane: View {
    // MARK: Lifecycle

    /// Creates the finder.
    public init(model: DashboardModel) {
        self.model = model
    }

    // MARK: Public

    /// A search field over the current step's fuzzy-ranked list, or
    /// a pane-filling progress state while a pick clones and opens.
    public var body: some View {
        if isOpening {
            ProgressView(model.status ?? "Opening repository…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            finder
        }
    }

    // MARK: Private

    private static let spacing: CGFloat = 10
    private static let rowPadding: CGFloat = 4
    private static let listHeight: CGFloat = 300
    private static let topPadding: CGFloat = 3
    private static let maximumWidth: CGFloat = 640

    @State private var query = ""

    /// The field takes focus the moment the pane opens: the
    /// shortcut's whole point is typing straight away.
    @FocusState private var fieldFocused: Bool

    /// Fills the pane with progress the moment a pick starts:
    /// cloning takes seconds and the list must not stay interactive.
    @State private var isOpening = false

    @State private var suggestions: [String] = []
    @State private var owners: [String] = []
    @State private var repositories: [String] = []
    @State private var selection: RepositoryFinderSelection = .init()
    @State private var isLoadingOwners = true
    @State private var isLoadingSuggestions = true
    @State private var loadedOwner: String?

    private let model: DashboardModel

    private var search: RepositorySearch {
        RepositorySearch(
            query,
            hiddenOrganisations: model.hiddenOrganisations,
            hiddenRepositories: model.hiddenRepositories,
        )
    }

    private var finder: some View {
        let owner = search.owner
        let results = selection.visible(search.results(
            owners: owners,
            suggestions: suggestions,
            repositories: repositories,
        ))
        return VStack(alignment: .leading, spacing: Self.spacing) {
            header
            TextField("GitHub user, organisation, repository or owner/repo", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit {
                    if results.isEmpty == false {
                        pick(results[selection[results]])
                    }
                }
                .highlightNavigation($selection[results], count: results.count)
            if let failure = model.screenError {
                Text(failure)
                    .interfaceFont(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if results.isEmpty, isLoadingSuggestions || (owner == nil ? isLoadingOwners : loadedOwner != owner) {
                LaunchProgressView(spinner: "Listing repositories…")
                    .frame(maxWidth: .infinity, minHeight: Self.listHeight)
            } else if results.isEmpty {
                Text(owner == nil
                    ? "Type a GitHub user, organisation or owner/repository."
                    : "No repositories found.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Self.listHeight)
            } else {
                resultsList(results)
            }
        }
        .padding([.horizontal, .bottom])
        .padding(.top, Self.topPadding)
        .frame(maxWidth: Self.maximumWidth, maxHeight: .infinity, alignment: .top)
        .onChange(of: query) {
            selection = RepositoryFinderSelection()
            model.screenError = nil
        }
        // Escape closes the page, the way it cancels anywhere else.
        .onExitCommand { model.showsRepositoryFinder = false }
        // Cached listings paint instantly; the fetches refresh.
        .task {
            fieldFocused = true
            owners = model.cachedOrganisations()
            owners = await model.organisations()
            isLoadingOwners = false
        }
        .task {
            suggestions = model.store.load().suggestedRepositories
            suggestions = await model.suggestedRepositories()
            isLoadingSuggestions = false
        }
        .task(id: owner) {
            loadedOwner = nil
            guard let owner else {
                return
            }

            repositories = model.cachedRepositories(owner: owner)
            let fresh = await model.repositories(owner: owner)
            // A slow answer for a previously picked owner must not
            // overwrite the currently shown owner's list.
            guard Task.isCancelled == false, owner == search.owner else {
                return
            }

            repositories = fresh
            loadedOwner = owner
        }
    }

    private var header: some View {
        HStack(spacing: Self.spacing) {
            if let owner = search.owner {
                Button("Back to owners", systemImage: "chevron.backward") {
                    query = ""
                    fieldFocused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .hoverHelp("Back to users and organisations")
                Text("Open repository in \(owner)").interfaceFont(.subheadline, weight: .semibold)
            } else {
                // No cancel button: any other middle-pane action,
                // like selecting a worktree, replaces this page.
                Text("Open repository").interfaceFont(.subheadline, weight: .semibold)
            }
        }
    }

    private func resultsList(_ results: [String]) -> some View {
        HighlightedResultsList(
            results,
            id: \.self,
            highlighted: selection[results],
            help: "Arrows move the highlight; return or a click picks",
            onPick: { pick($0) },
            row: { row($0) },
        )
        .frame(minHeight: Self.listHeight, maxHeight: Self.listHeight)
    }

    @ViewBuilder
    private func row(_ result: String) -> some View {
        if result.contains("/") == false {
            listRow(owners.contains(result) ? result : "Browse \(result)", systemImage: "building.2")
                .hoverHelp("List this owner's repositories")
        } else if model.groups.contains(where: { $0.repository.isNamed(result) }) {
            listRow(result, systemImage: "internaldrive")
                .hoverHelp("Open the existing checkout")
        } else if repositories.contains(result) || suggestions.contains(result) {
            listRow(result, systemImage: "icloud.and.arrow.down")
                .hoverHelp("Clone into the workspace and open")
        } else {
            listRow("Open \(result)", systemImage: "arrow.right.circle")
                .hoverHelp("Try this exact name even though it isn't listed")
        }
    }

    private func listRow(_ title: String, systemImage: String) -> some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.spacing)
        .padding(.vertical, Self.rowPadding)
    }

    private func pick(_ result: String) {
        guard result.contains("/") else {
            query = result + "/"
            fieldFocused = true
            return
        }

        isOpening = true
        Task {
            await model.openRepository(fullName: result)
            // On success the finder closes itself. A failure leaves it open for another try.
            isOpening = false
        }
    }
}

// MARK: - RepositoryFinderSelection

/// Arrow keys select a name. The shared list and Return both use its current index.
struct RepositoryFinderSelection {
    // MARK: Internal

    subscript(results: [String]) -> Int {
        get {
            guard let name else {
                return 0
            }

            return results.firstIndex { $0.lowercased() == name } ?? 0
        }
        set { name = results[newValue].lowercased() }
    }

    func visible(_ matches: [String]) -> [String] {
        var rows = Array(matches.prefix(Self.resultLimit))
        let selected = self[matches]
        if selected >= Self.resultLimit {
            rows[Self.resultLimit - 1] = matches[selected]
        }
        return rows
    }

    // MARK: Private

    private static let resultLimit = 15

    private var name: String?
}
