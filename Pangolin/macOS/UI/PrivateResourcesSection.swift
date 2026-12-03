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
    /// Whether the menu is open. Each opening sizes the list afresh.
    let isMenuVisible: Bool
    /// Closes the menu after an action, e.g. copying an address.
    let dismissMenu: () -> Void

    /// Rows shown before the list scrolls.
    static let maxVisibleRows = 8

    @State private var isHeaderHovered = false
    /// The most rows the list has shown since the menu opened. The list keeps that height
    /// while searching, so the menu doesn't shrink and jump around as results narrow.
    @State private var reservedRows = 0

    var body: some View {
        // The header is always there, so it carries the resets.
        header
            .onChange(of: isMenuVisible) { _, visible in
                if visible { resetReservedRows() }
            }
            .onChange(of: isCollapsed) { _, _ in resetReservedRows() }
            // Another org or user, or logging out, starts the list over.
            .onChange(of: model.loadedQuery == nil) { _, cleared in
                if cleared { resetReservedRows() }
            }
        if !isCollapsed {
            PrivateResourcesSearchField(text: $model.query)
            content
                .onChange(of: shownRows, initial: true) { _, rows in
                    reservedRows = max(reservedRows, rows)
                }
        }
    }

    /// Rows the list shows right now, up to where it starts scrolling.
    private var shownRows: Int {
        min(model.resources.count + (model.isLoadingMore ? 1 : 0), Self.maxVisibleRows)
    }

    /// The list's height: never shorter than it has been since the menu opened.
    private var listHeight: CGFloat {
        CGFloat(max(reservedRows, shownRows)) * MenuMetrics.rowHeight
    }

    /// Starts the reserved height over from the rows shown now.
    private func resetReservedRows() {
        reservedRows = shownRows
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

    private var content: some View {
        Group {
            if model.resources.isEmpty {
                // Keeps the height the list had, with the message at the top.
                emptyState
                    .frame(minHeight: listHeight, alignment: .top)
            } else {
                list
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isLoading || model.loadedQuery == nil {
            MenuLabel(text: "Loading…")
        } else if let error = model.errorMessage {
            MenuLabel(text: error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
        } else if let query = model.loadedQuery, !query.isEmpty {
            MenuLabel(text: "No private resources match “\(query)”.")
        } else {
            MenuLabel(text: "No private resources")
        }
    }

    private var list: some View {
        ScrollView(.vertical) {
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
        .frame(height: listHeight, alignment: .top)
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

    var body: some View {
        let browserURL = resource.browserURL
        MenuSectionHeader(title: resource.name)
        MenuDetailRow(label: "Type", value: PrivateResourceMode.label(for: resource.mode))
        MenuDetailRow(label: "Address", value: resource.displayAddress ?? "—")
        if !resource.labels.isEmpty {
            MenuDetailRow(label: "Labels", value: resource.labels.map(\.name).joined(separator: ", "))
        }

        MenuSeparator()
        sitesSection

        if resource.isExitNode, resource.siteResourceId != nil {
            MenuSeparator()
            PrivateResourceExitNodeItem(resource: resource, tunnelManager: tunnelManager)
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
        let sites = resource.sitesForDisplay
        MenuSectionHeader(title: resource.sitesSummary)
        if sites.isEmpty {
            MenuLabel(text: "No sites")
        } else {
            ForEach(sites.prefix(Self.maxListedSites)) { site in
                PrivateResourceSiteRow(site: site)
            }
            if sites.count > Self.maxListedSites {
                MenuLabel(text: "and \(sites.count - Self.maxListedSites) more")
            }
        }
    }
}

/// Routes all traffic through an exit node resource, or stops if it's the one in use. Matches
/// the menu's exit node picker: unavailable while the server locks the choice or the tunnel
/// is starting.
private struct PrivateResourceExitNodeItem: View {
    let resource: LauncherResource
    @ObservedObject var tunnelManager: TunnelManager

    var body: some View {
        let isActive = tunnelManager.isActiveExitNode(resource)
        MenuItem(
            title: isActive ? "Stop Using as Exit Node" : "Use as Exit Node",
            showsCheckColumn: true,
            isChecked: isActive
        ) {
            Task { await tunnelManager.toggleExitNode(resource) }
        }
        .disabled(!tunnelManager.canChangeExitNode)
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
