import SwiftUI
import UIKit

/// The Resources tab: the private resources the user can reach in the current org, searched
/// and paged on the server. Tapping one shows its details; long-pressing offers quick actions.
struct ResourcesView: View {
    @ObservedObject var model: PrivateResourcesModel
    @ObservedObject var tunnelManager: TunnelManager
    /// Why there's nothing to list, or nil when the list can load.
    let unavailableReason: ResourcesUnavailableReason?
    var splitLeadingInset: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if let reason = unavailableReason ?? (model.isUnsupported ? .unsupported : nil) {
                    reason.view
                } else {
                    list
                }
            }
            .navigationTitle("Resources")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var list: some View {
        List {
            ForEach(model.resources) { resource in
                NavigationLink {
                    ResourceDetailView(resource: resource, tunnelManager: tunnelManager)
                } label: {
                    ResourceRow(
                        resource: resource,
                        isActiveExitNode: tunnelManager.isActiveExitNode(resource))
                }
                .onAppear { model.loadMoreIfNeeded(after: resource) }
                .contextMenu { ResourceQuickActions(resource: resource) }
            }
            if model.isLoadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .overlay { emptyState }
        .searchable(text: $model.query, prompt: "Search resources")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .refreshable { await model.refreshAndWait() }
        .splitPaneLeadingInset(splitLeadingInset)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.resources.isEmpty {
            if model.isLoading || model.loadedQuery == nil {
                ProgressView()
            } else if let error = model.errorMessage {
                ContentUnavailableView {
                    Label("Couldn't Load Resources", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { model.refresh() }
                }
            } else if let query = model.loadedQuery, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ContentUnavailableView(
                    "No Resources", systemImage: "square.stack.3d.up",
                    description: Text(
                        "You don't have access to any private resources in this organization."))
            }
        }
    }
}

/// Why the Resources tab can't list anything.
enum ResourcesUnavailableReason {
    case notLoggedIn
    case noOrganization
    case serverDown
    case unsupported

    @ViewBuilder
    var view: some View {
        switch self {
        case .notLoggedIn:
            ContentUnavailableView(
                "Not Logged In", systemImage: "person.crop.circle.badge.questionmark",
                description: Text("Log in to see the resources you can access."))
        case .noOrganization:
            ContentUnavailableView(
                "No Organization", systemImage: "building.2",
                description: Text("Choose an organization to see its resources."))
        case .serverDown:
            ContentUnavailableView(
                "Server Unreachable", systemImage: "wifi.exclamationmark",
                description: Text("Resources will load once the server can be reached."))
        case .unsupported:
            ContentUnavailableView(
                "Resources Unavailable", systemImage: "square.stack.3d.up.slash",
                description: Text("This server can't list resources. Update Pangolin to use this."))
        }
    }
}

private struct ResourceRow: View {
    let resource: LauncherResource
    let isActiveExitNode: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: PrivateResourceMode.symbol(for: resource.mode))
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(resource.name)
                    .lineLimit(1)
                if let address = resource.displayAddress {
                    Text(address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if isActiveExitNode {
                Spacer(minLength: 8)
                Text("In Use")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The long-press menu on a resource row.
private struct ResourceQuickActions: View {
    let resource: LauncherResource
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = resource.browserURL {
            Button {
                openURL(url)
            } label: {
                Label("Open in Browser", systemImage: "safari")
            }
        }
        if let command = resource.sshCommand {
            Button {
                UIPasteboard.general.string = command
            } label: {
                Label("Copy SSH Command", systemImage: "terminal")
            }
        }
        if !resource.accessCopyValue.isEmpty {
            Button {
                UIPasteboard.general.string = resource.accessCopyValue
            } label: {
                Label("Copy Address", systemImage: "doc.on.doc")
            }
        }
    }
}

// MARK: - Details

/// Everything about one private resource: what it is, how to reach it, and the sites that
/// serve it.
struct ResourceDetailView: View {
    let resource: LauncherResource
    @ObservedObject var tunnelManager: TunnelManager
    @Environment(\.openURL) private var openURL
    /// The value last copied, so its button can say "Copied" briefly.
    @State private var copiedValue: String?

    /// A resource can sit on thousands of sites; the rest are one tap away.
    static let maxListedSites = 10

    /// Reaching the resource needs the tunnel. Exit nodes don't: choosing one applies on the
    /// next connect.
    private var showsConnectNotice: Bool {
        !resource.isExitNode && tunnelManager.status == .disconnected
    }

    var body: some View {
        Form {
            if showsConnectNotice {
                Section {
                    Label("Connect to Pangolin to reach this resource.", systemImage: "bolt.horizontal.circle")
                        .foregroundStyle(.secondary)
                    Button("Connect") {
                        Task { await tunnelManager.connect() }
                    }
                }
            }

            Section {
                LabeledContent("Type", value: PrivateResourceMode.label(for: resource.mode))
                if let address = resource.displayAddress {
                    LabeledContent("Address") {
                        Text(address)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                }
                if !resource.labels.isEmpty {
                    LabeledContent("Labels", value: resource.labels.map(\.name).joined(separator: ", "))
                }
            }

            actions
            sites
        }
        .navigationTitle(resource.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var actions: some View {
        let hasActions =
            resource.browserURL != nil || resource.sshCommand != nil
            || !resource.accessCopyValue.isEmpty || resource.isExitNode
        if hasActions {
            Section {
                if resource.isExitNode, resource.siteResourceId != nil {
                    exitNodeButton
                }
                if let url = resource.browserURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                }
                if let command = resource.sshCommand {
                    copyButton(title: "Copy SSH Command", systemImage: "terminal", value: command)
                }
                if !resource.accessCopyValue.isEmpty {
                    copyButton(title: "Copy Address", systemImage: "doc.on.doc", value: resource.accessCopyValue)
                }
            } footer: {
                if resource.isExitNode && tunnelManager.isExitNodeLocked {
                    Text("Your organization chooses the exit node, so it can't be changed here.")
                }
            }
        }
    }

    private var exitNodeButton: some View {
        let isActive = tunnelManager.isActiveExitNode(resource)
        return Button {
            Task { await tunnelManager.toggleExitNode(resource) }
        } label: {
            HStack {
                Label(
                    isActive ? "Stop Using as Exit Node" : "Use as Exit Node",
                    systemImage: "arrow.triangle.branch")
                Spacer()
                if isActive {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .disabled(!tunnelManager.canChangeExitNode)
    }

    private func copyButton(title: String, systemImage: String, value: String) -> some View {
        let copied = copiedValue == value
        return Button {
            UIPasteboard.general.string = value
            copiedValue = value
            Task {
                try? await Task.sleep(for: .seconds(2))
                if copiedValue == value { copiedValue = nil }
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : systemImage)
        }
    }

    @ViewBuilder
    private var sites: some View {
        let sites = resource.sitesForDisplay
        Section(resource.sitesSummary) {
            if sites.isEmpty {
                Text("No sites")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sites.prefix(Self.maxListedSites)) { site in
                    ResourceSiteRow(site: site)
                }
                if sites.count > Self.maxListedSites {
                    NavigationLink("Show All \(sites.count) Sites") {
                        ResourceSitesView(sites: sites)
                    }
                }
            }
        }
    }
}

/// Every site serving a resource, searchable. They're all loaded already, so search runs
/// here rather than on the server.
private struct ResourceSitesView: View {
    let sites: [LauncherSiteInfo]
    @State private var query = ""

    private var filtered: [LauncherSiteInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sites }
        return sites.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.niceId.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        let filtered = filtered
        List(filtered) { site in
            ResourceSiteRow(site: site)
        }
        .overlay {
            if filtered.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search sites")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Sites")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ResourceSiteRow: View {
    let site: LauncherSiteInfo

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(site.online == true ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(site.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(site.online == true ? "Online" : "Offline")
    }
}
