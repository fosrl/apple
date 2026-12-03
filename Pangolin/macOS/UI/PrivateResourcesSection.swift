import AppKit
import SwiftUI

/// Stored choices about the menu's Resources section.
enum PrivateResourcesPreferences {
    /// Whether the section appears in the menu at all. Set in Settings.
    static let showInMenuKey = "net.pangolin.Pangolin.showResourcesInMenu"
    /// Whether the section is folded down to its header. Set from the menu.
    static let collapsedKey = "net.pangolin.Pangolin.resourcesCollapsed"
}

/// The menu's "Resources" section: a search field and a scrolling list of the private resources
/// the user can reach in the current org. Hovering a resource opens its details beside the menu.
///
/// The field lives in the menu itself rather than a submenu because submenu panels can never
/// become key (see `MenuSubmenuController`), so they can't take typing.
struct PrivateResourcesSection: View {
    @ObservedObject var model: PrivateResourcesModel
    /// Folds the section to its header, which then fetches nothing.
    @Binding var isCollapsed: Bool
    /// Applies exit node choices made from a resource's details.
    let tunnelManager: TunnelManager
    let controller: MenuSubmenuController
    /// Closes the menu after an action, e.g. copying an address.
    let dismissMenu: () -> Void

    /// Rows shown before the list scrolls.
    static let maxVisibleRows = 8

    @State private var isHeaderHovered = false

    var body: some View {
        header
        if !isCollapsed {
            PrivateResourcesSearchField(text: $model.query)
            content
        }
    }

    /// Clicking anywhere on the header folds or unfolds the section.
    /// Clicking the header (outside the refresh button) folds or unfolds the section.
    private var header: some View {
        HStack(spacing: 8) {
            Text("Resources")
                .font(MenuMetrics.headerFont)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if !isCollapsed {
                refreshButton
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isHeaderHovered ? .primary : .secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
        }
        .padding(.horizontal, MenuMetrics.rowHorizontalPadding)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, minHeight: MenuMetrics.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            controller.close()
            isCollapsed.toggle()
        }
        .help(isCollapsed ? "Show Resources" : "Hide Resources")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Resources")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isButton)
        .onHover { hovering in
            isHeaderHovered = hovering
            if hovering { controller.pointerEnteredOtherRow() }
        }
    }

    /// Drops the server's cached results and reloads; a spinner stands in while loading.
    @ViewBuilder
    private var refreshButton: some View {
        if model.isLoading {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
        } else {
            Button {
                controller.close()
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHeaderHovered ? .primary : .secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh Resources")
            .accessibilityLabel("Refresh Resources")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.resources.isEmpty {
            if model.isLoading || model.loadedQuery == nil {
                MenuLabel(text: "Loading…")
            } else if let error = model.errorMessage {
                MenuLabel(text: error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
            } else if let query = model.loadedQuery, !query.isEmpty {
                MenuLabel(text: "No private resources match “\(query)”.")
            } else {
                MenuLabel(text: "No private resources")
            }
        } else {
            list
        }
    }

    private var list: some View {
        let rowCount = model.resources.count + (model.isLoadingMore ? 1 : 0)
        let height = CGFloat(min(rowCount, Self.maxVisibleRows)) * MenuMetrics.rowHeight
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.resources) { resource in
                    PrivateResourceRow(
                        resource: resource, tunnelManager: tunnelManager, controller: controller,
                        dismissMenu: dismissMenu)
                        .onAppear { model.loadMoreIfNeeded(after: resource) }
                }
                if model.isLoadingMore {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: MenuMetrics.rowHeight)
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: height)
        .closesSubmenuWhileScrolling(controller)
        .opacity(model.isLoading ? 0.5 : 1)
        .animation(.easeInOut(duration: 0.15), value: model.isLoading)
    }
}

private extension View {
    /// A submenu opened from a row would stay put while its row scrolls away, so scrolling
    /// closes it. Scroll phases need macOS 15; earlier, the next row hovered replaces it.
    @ViewBuilder
    func closesSubmenuWhileScrolling(_ controller: MenuSubmenuController) -> some View {
        if #available(macOS 15.0, *) {
            onScrollPhaseChange { _, phase in
                if phase != .idle { controller.close() }
            }
        } else {
            self
        }
    }
}

/// A rounded search field styled to sit among menu rows.
private struct PrivateResourcesSearchField: View {
    @Binding var text: String
    @Environment(\.submenuController) private var submenuController

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search resources", text: $text)
                .textFieldStyle(.plain)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
            }
        }
        .font(MenuMetrics.font)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: MenuMetrics.highlightRadius, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onHover { if $0 { submenuController?.pointerEnteredOtherRow() } }
    }
}

private struct PrivateResourceRow: View {
    let resource: LauncherResource
    let tunnelManager: TunnelManager
    let controller: MenuSubmenuController
    let dismissMenu: () -> Void

    var body: some View {
        MenuSubmenuItem(id: "resource:\(resource.id)", controller: controller) {
            PrivateResourceDetailSubmenu(
                resource: resource, tunnelManager: tunnelManager, dismissMenu: dismissMenu)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: PrivateResourceMode.symbol(for: resource.mode))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text(resource.name)
                    .truncationMode(.tail)
            }
        }
    }
}

/// Details for one private resource: its type, address, labels, and the sites that serve it.
struct PrivateResourceDetailSubmenu: View {
    let resource: LauncherResource
    @ObservedObject var tunnelManager: TunnelManager
    let dismissMenu: () -> Void

    /// A resource can sit on a network with thousands of sites; only this many are listed.
    static let maxListedSites = 10

    private var sortedSites: [LauncherSiteInfo] {
        resource.sites.sorted { a, b in
            let aOnline = a.online == true
            let bOnline = b.online == true
            if aOnline != bOnline { return aOnline }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private var onlineCount: Int {
        resource.sites.filter { $0.online == true }.count
    }

    /// Only web links are opened; anything else is copied instead.
    private var browserURL: URL? {
        guard let value = resource.accessUrl, let url = URL(string: value),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    var body: some View {
        MenuSectionHeader(title: resource.name)
        MenuDetailRow(label: "Type", value: PrivateResourceMode.label(for: resource.mode))
        if resource.mode == "gateway" {
            MenuDetailRow(label: "Address", value: "Routes all traffic")
        } else {
            MenuDetailRow(label: "Address", value: resource.accessDisplay.isEmpty ? "—" : resource.accessDisplay)
        }
        if !resource.labels.isEmpty {
            MenuDetailRow(label: "Labels", value: resource.labels.map(\.name).joined(separator: ", "))
        }

        MenuSeparator()
        sitesSection

        if resource.mode == "gateway", let siteResourceId = resource.siteResourceId {
            MenuSeparator()
            PrivateResourceExitNodeItem(
                resource: resource, siteResourceId: siteResourceId, tunnelManager: tunnelManager)
        }

        if browserURL != nil || !resource.accessCopyValue.isEmpty || resource.sshCommand != nil {
            MenuSeparator()
            if let browserURL {
                MenuItem(title: "Open in Browser") {
                    dismissMenu()
                    NSWorkspace.shared.open(browserURL)
                }
            }
            if let sshCommand = resource.sshCommand {
                MenuItem(title: "Copy SSH Command") { copy(sshCommand) }
                    .help(sshCommand)
            }
            if !resource.accessCopyValue.isEmpty {
                MenuItem(title: "Copy Address") { copy(resource.accessCopyValue) }
            }
        }
    }

    private func copy(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        dismissMenu()
    }

    @ViewBuilder
    private var sitesSection: some View {
        let sites = sortedSites
        if sites.isEmpty {
            MenuSectionHeader(title: "Sites")
            MenuLabel(text: "No sites")
        } else {
            MenuSectionHeader(title: sitesTitle(count: sites.count))
            ForEach(sites.prefix(Self.maxListedSites)) { site in
                PrivateResourceSiteRow(site: site)
            }
            if sites.count > Self.maxListedSites {
                MenuLabel(text: "and \(sites.count - Self.maxListedSites) more")
            }
        }
    }

    private func sitesTitle(count: Int) -> String {
        let noun = count == 1 ? "1 Site" : "\(count) Sites"
        return "\(noun) · \(onlineCount) Online"
    }
}

/// Routes all traffic through an exit node resource, or stops if it's the one in use. Matches
/// the menu's exit node picker: unavailable while the server locks the choice or the tunnel
/// is starting.
private struct PrivateResourceExitNodeItem: View {
    let resource: LauncherResource
    let siteResourceId: Int
    @ObservedObject var tunnelManager: TunnelManager

    private var isActive: Bool {
        tunnelManager.activeExitNodeId == siteResourceId
    }

    private var isDisabled: Bool {
        if tunnelManager.isExitNodeLocked { return true }
        switch tunnelManager.status {
        case .starting, .registering: return true
        default: return false
        }
    }

    /// The org's exit node list is what the picker connects with; the launcher's copy of the
    /// resource stands in only until that list has loaded.
    private var node: SiteResource {
        tunnelManager.availableExitNodes.first(where: { $0.siteResourceId == siteResourceId })
            ?? SiteResource(
                siteResourceId: siteResourceId, niceId: resource.niceId, name: resource.name,
                mode: resource.mode, enabled: resource.enabled,
                siteIds: resource.sites.map(\.siteId))
    }

    var body: some View {
        MenuItem(
            title: isActive ? "Stop Using as Exit Node" : "Use as Exit Node",
            showsCheckColumn: true,
            isChecked: isActive
        ) {
            let node = node
            let isActive = isActive
            Task {
                if isActive {
                    await tunnelManager.disableExitNode()
                } else {
                    await tunnelManager.selectExitNode(node)
                }
            }
        }
        .disabled(isDisabled)
    }
}

private struct PrivateResourceSiteRow: View {
    let site: LauncherSiteInfo
    @Environment(\.submenuController) private var submenuController

    var body: some View {
        HStack(spacing: 8) {
            MenuStatusDot(color: site.online == true ? .green : Color.secondary.opacity(0.5))
            Text(site.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(MenuMetrics.font)
        .padding(.horizontal, MenuMetrics.rowHorizontalPadding)
        .frame(maxWidth: .infinity, minHeight: MenuMetrics.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { if $0 { submenuController?.pointerEnteredOtherRow() } }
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
