import Combine
import Foundation

/// The private resources the user can reach in the current organization, searched and paged
/// on the server through the launcher API. Orgs can hold thousands of resources, so only the
/// pages scrolled to are fetched, and search runs on the server rather than over loaded rows.
@MainActor
final class PrivateResourcesModel: ObservableObject {
    static let pageSize = 25
    /// How long typing has to pause before a search is sent.
    static let searchDebounce: Duration = .milliseconds(300)

    /// The search text. Changing it searches again once typing pauses.
    @Published var query = "" {
        didSet {
            guard query != oldValue, !isResetting else { return }
            scheduleSearch()
        }
    }
    @Published private(set) var resources: [LauncherResource] = []
    /// True while the first page for the current org and search is loading.
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorMessage: String?
    /// The server has no launcher API, so there's nothing to show.
    @Published private(set) var isUnsupported = false
    /// The search the shown results belong to, trimmed.
    @Published private(set) var loadedQuery: String?

    private let apiClient: APIClient
    /// Called when a load finds the session no longer accepted, to ask the user to log in again.
    private let onSessionExpired: () -> Void
    private var scope: Scope?
    private var nextPage = 1
    private var hasMore = false
    /// Bumped by every new load, so responses for an older org or search are dropped.
    private var generation = 0
    private var searchTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var isResetting = false
    /// The search the latest first-page load was started for, trimmed.
    private var requestedQuery: String?

    /// An org on a particular server, as seen by one user: org IDs are only unique per server,
    /// and each user sees their own resources.
    private struct Scope: Equatable {
        let server: String
        let userId: String?
        let orgId: String
    }

    init(apiClient: APIClient, onSessionExpired: @escaping () -> Void) {
        self.apiClient = apiClient
        self.onSessionExpired = onSessionExpired
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shows `orgId`'s resources for `userId`. A new org or user starts with an empty search;
    /// the same one reloads the current search, so reopening the menu shows fresh results.
    func load(orgId: String?, userId: String?) {
        guard let orgId else {
            reset()
            return
        }
        let newScope = Scope(server: apiClient.currentBaseURL, userId: userId, orgId: orgId)
        if newScope != scope {
            reset()
            scope = newScope
        }
        reload()
    }

    /// Clears everything, e.g. after logging out.
    func reset() {
        generation += 1
        searchTask?.cancel()
        loadTask?.cancel()
        loadTask = nil
        scope = nil
        // Clearing the search here mustn't start one: there's no org to search in yet.
        isResetting = true
        query = ""
        isResetting = false
        resources = []
        loadedQuery = nil
        requestedQuery = nil
        nextPage = 1
        hasMore = false
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        isUnsupported = false
    }

    /// Reloads from scratch, like the web launcher's refresh: the server's cached results
    /// (kept up to a minute) are dropped first so recent changes show.
    func refresh() {
        Task { await refreshAndWait() }
    }

    /// `refresh()` that returns once the first page is in, e.g. for pull to refresh.
    func refreshAndWait() async {
        guard let scope else { return }
        generation += 1
        let generation = generation
        searchTask?.cancel()
        loadTask?.cancel()
        loadTask = nil
        isLoading = true
        isLoadingMore = false

        // Older servers may lack the endpoint; reloading still helps once the cache expires.
        try? await apiClient.invalidateLauncherCache(orgId: scope.orgId)
        // A newer load (another org, search or refresh) has taken over.
        guard self.generation == generation else { return }
        reload()
        await loadTask?.value
    }

    /// Fetches the next page once the row at `resource` comes into view near the end.
    func loadMoreIfNeeded(after resource: LauncherResource) {
        guard hasMore, !isLoading, !isLoadingMore, loadTask == nil else { return }
        // Start a few rows early so scrolling rarely reaches the spinner.
        let threshold = max(0, resources.count - 5)
        guard let index = resources.firstIndex(where: { $0.id == resource.id }), index >= threshold
        else { return }
        fetch(page: nextPage, replacing: false)
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.searchDebounce)
            guard !Task.isCancelled, let self else { return }
            guard self.trimmedQuery != self.requestedQuery || self.errorMessage != nil else { return }
            self.reload()
        }
    }

    private func reload() {
        searchTask?.cancel()
        fetch(page: 1, replacing: true)
    }

    private func fetch(page: Int, replacing: Bool) {
        guard let scope else { return }
        generation += 1
        let generation = generation
        let query = trimmedQuery
        loadTask?.cancel()

        if replacing {
            requestedQuery = query
            isLoading = true
            isLoadingMore = false
        } else {
            isLoadingMore = true
        }

        loadTask = Task { [weak self, apiClient] in
            var page = page
            var collected: [LauncherResource] = []
            var more = false
            var failure: Error?

            // Older servers can't filter by type, so a page may hold only public resources and
            // come back empty here. Keep going until something shows, within reason.
            for _ in 0..<10 {
                do {
                    let result = try await apiClient.listLauncherPrivateResources(
                        orgId: scope.orgId, query: query, page: page, pageSize: Self.pageSize)
                    collected += result.resources
                    more = result.pagination.page * result.pagination.pageSize < result.pagination.total
                    page += 1
                } catch {
                    failure = error
                    break
                }
                if !collected.isEmpty || !more || Task.isCancelled { break }
            }

            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.finish(
                replacing: replacing, query: query, items: collected, nextPage: page, hasMore: more,
                failure: failure)
        }
    }

    private func finish(
        replacing: Bool, query: String, items: [LauncherResource], nextPage: Int, hasMore: Bool,
        failure: Error?
    ) {
        loadTask = nil
        isLoading = false
        isLoadingMore = false

        if let failure {
            // Logging in again is the fix, so ask for that rather than showing an error.
            // The scope then clears, which empties the list.
            if (failure as? APIError)?.requiresReauthentication == true {
                onSessionExpired()
                return
            }
            if case APIError.httpError(404, _) = failure {
                isUnsupported = true
                resources = []
            } else if replacing || resources.isEmpty {
                errorMessage = failure.localizedDescription
            }
            // A failed next page keeps what's loaded; scrolling back down retries.
            if !items.isEmpty {
                append(items, replacing: replacing)
                self.nextPage = nextPage
                self.hasMore = hasMore
            }
            if replacing { loadedQuery = query }
            return
        }

        errorMessage = nil
        isUnsupported = false
        append(items, replacing: replacing)
        loadedQuery = query
        self.nextPage = nextPage
        self.hasMore = hasMore
    }

    private func append(_ items: [LauncherResource], replacing: Bool) {
        if replacing {
            resources = items
            return
        }
        // Resources added or removed between page loads shift the pages, so skip repeats.
        let seen = Set(resources.map(\.id))
        resources += items.filter { !seen.contains($0.id) }
    }
}

/// Display names and symbols for private resource modes.
enum PrivateResourceMode {
    static func label(for mode: String) -> String {
        switch mode {
        case "host": return "Host"
        case "cidr": return "CIDR Range"
        case "http": return "HTTP"
        case "ssh": return "SSH"
        case "inference": return "AI Inference"
        case "gateway": return "Exit Node"
        default: return mode.isEmpty ? "—" : mode.capitalized
        }
    }

    static func symbol(for mode: String) -> String {
        switch mode {
        case "host": return "server.rack"
        case "cidr": return "network"
        case "http": return "globe"
        case "ssh": return "terminal"
        case "inference": return "sparkles"
        case "gateway": return "arrow.triangle.branch"
        default: return "cube"
        }
    }
}
