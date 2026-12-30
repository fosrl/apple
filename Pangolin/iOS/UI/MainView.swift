import SwiftUI

enum TabSelection: Int {
    case home = 0
    case status = 1
    case settings = 2
    case about = 3
    case resources = 4
}

struct MainView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var authManager: AuthManager
    @ObservedObject var accountManager: AccountManager
    @ObservedObject var tunnelManager: TunnelManager
    @ObservedObject var apiClient: APIClient
    @State private var showAccountPicker = false
    @State private var showOrganizationPicker = false
    @State private var showExitNodePicker = false
    @State private var showLoginView = false
    @State private var showDevicePosture = false
    @State private var startDeviceAuthImmediately = false
    @State private var selectedTab: TabSelection = .home
    @Environment(\.scenePhase) private var scenePhase
    /// Lives here rather than in the tab so its list and search survive switching tabs.
    @StateObject private var privateResources: PrivateResourcesModel
    /// Last OLM error already presented, so foregrounding does not alert again.
    @State private var presentedConnectionError: String?

    init(
        configManager: ConfigManager, authManager: AuthManager, accountManager: AccountManager,
        tunnelManager: TunnelManager, apiClient: APIClient
    ) {
        self.configManager = configManager
        self.authManager = authManager
        self.accountManager = accountManager
        self.tunnelManager = tunnelManager
        self.apiClient = apiClient
        _privateResources = StateObject(
            wrappedValue: PrivateResourcesModel(apiClient: apiClient) { [weak authManager] in
                authManager?.markSessionExpiredFromConnection()
            })
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            homeArrangement(showsSecondaryWhenFolded: false) { sideBySide in
                statusView(splitLeadingInset: sideBySide)
            }
            .tabItem {
                Label("Home", systemImage: "house.fill")
            }
            .tag(TabSelection.home)

            homeArrangement { sideBySide in
                ResourcesView(
                    model: privateResources,
                    tunnelManager: tunnelManager,
                    unavailableReason: resourcesUnavailableReason,
                    splitLeadingInset: sideBySide
                )
            }
            .tabItem {
                Label("Resources", systemImage: "square.stack.3d.up.fill")
            }
            .tag(TabSelection.resources)

            homeArrangement { sideBySide in
                statusView(splitLeadingInset: sideBySide)
            }
            .tabItem {
                Label("Status", systemImage: "app.connected.to.app.below.fill")
            }
            .tag(TabSelection.status)

            homeArrangement { sideBySide in
                SettingsView(
                    configManager: configManager,
                    tunnelManager: tunnelManager,
                    splitLeadingInset: sideBySide
                )
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape.fill")
            }
            .tag(TabSelection.settings)

            homeArrangement { sideBySide in
                AboutView(splitLeadingInset: sideBySide)
            }
            .tabItem {
                Label("About", systemImage: "info.circle")
            }
            .tag(TabSelection.about)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAccountPicker) {
            AccountManagementView(
                accountManager: accountManager,
                authManager: authManager,
                tunnelManager: tunnelManager,
                apiClient: apiClient,
                showLoginView: $showLoginView
            )
        }
        .sheet(isPresented: $showOrganizationPicker) {
            OrganizationPickerView(
                authManager: authManager,
                tunnelManager: tunnelManager
            )
        }
        .sheet(isPresented: $showExitNodePicker) {
            ExitNodePickerView(tunnelManager: tunnelManager)
        }
        .sheet(isPresented: $showDevicePosture) {
            DevicePostureView(tunnelManager: tunnelManager)
        }
        .task(id: "\(authManager.isAuthenticated)-\(authManager.currentOrg?.orgId ?? "")") {
            await tunnelManager.refreshExitNodes()
        }
        .onChange(of: tunnelManager.status) { _, newStatus in
            // Connecting applies the saved exit node, so pick up the current list
            if newStatus == .connected {
                Task { await tunnelManager.refreshExitNodes() }
            }
        }
        .sheet(isPresented: $showLoginView) {
            LoginView(
                authManager: authManager,
                accountManager: accountManager,
                configManager: configManager,
                apiClient: apiClient,
                startDeviceAuthImmediately: $startDeviceAuthImmediately
            )
        }
        .onAppear {
            presentConnectionErrorIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                presentConnectionErrorIfNeeded()
                if selectedTab == .resources { loadPrivateResources() }
            }
        }
        // A new account or org clears the list; it loads when the tab is showing.
        .onChange(of: resourcesScope) { _, _ in
            if selectedTab == .resources {
                loadPrivateResources()
            } else {
                privateResources.reset()
            }
        }
        // Opening the tab shows fresh results.
        .onChange(of: selectedTab) { _, tab in
            if tab == .resources { loadPrivateResources() }
        }
        .onChange(of: tunnelManager.connectionErrorMessage) { _, message in
            if message == nil {
                presentedConnectionError = nil
            }
            presentConnectionErrorIfNeeded()
        }
    }

    // MARK: - Resources

    /// The user and org whose private resources are listed, or nil when none can be.
    private var resourcesScope: [String]? {
        guard authManager.isAuthenticated, !authManager.sessionExpired,
            let orgId = authManager.currentOrg?.orgId
        else { return nil }
        return [accountManager.activeAccount?.userId ?? "", orgId]
    }

    private var resourcesUnavailableReason: ResourcesUnavailableReason? {
        if !authManager.isAuthenticated || authManager.sessionExpired { return .notLoggedIn }
        if authManager.currentOrg == nil { return .noOrganization }
        if authManager.isServerDown { return .serverDown }
        return nil
    }

    private func loadPrivateResources() {
        guard let scope = resourcesScope else {
            privateResources.reset()
            return
        }
        privateResources.load(orgId: scope[1], userId: scope[0])
    }

    private func statusView(splitLeadingInset: Bool) -> StatusView {
        StatusView(
            olmStatusManager: tunnelManager.olmStatusManager,
            exitNodes: tunnelManager.availableExitNodes,
            splitLeadingInset: splitLeadingInset
        )
    }

    /// Every tab keeps Home in the leading half when unfolded and shows its own
    /// content in the trailing half. Folded, non-Home tabs show their content alone.
    private func homeArrangement<Secondary: View>(
        showsSecondaryWhenFolded: Bool = true,
        @ViewBuilder secondary: @escaping (_ sideBySide: Bool) -> Secondary
    ) -> some View {
        HomeArrangementView(
            configManager: configManager,
            authManager: authManager,
            accountManager: accountManager,
            tunnelManager: tunnelManager,
            showAccountPicker: $showAccountPicker,
            showOrganizationPicker: $showOrganizationPicker,
            showExitNodePicker: $showExitNodePicker,
            showLoginView: $showLoginView,
            startDeviceAuthImmediately: $startDeviceAuthImmediately,
            selectedTab: $selectedTab,
            showsSecondaryWhenFolded: showsSecondaryWhenFolded,
            secondary: secondary
        )
    }

    private func presentConnectionErrorIfNeeded() {
        guard scenePhase == .active else { return }
        guard let message = tunnelManager.connectionErrorMessage, !message.isEmpty else { return }
        guard presentedConnectionError != message else { return }
        presentedConnectionError = message
        guard tunnelManager.failedPostureChecks.isEmpty else {
            showDevicePosture = true
            return
        }
        AlertManager.shared.showAlertDialog(title: "Connection Error", message: message)
    }
}

/// True when ArrangementView's horizontal split is active: regular width and
/// wider than tall (matches `.split.axes(.horizontal)`). Folded compact stays false.
private func isHomeStatusSideBySide(
    horizontalSizeClass: UserInterfaceSizeClass?,
    size: CGSize
) -> Bool {
    horizontalSizeClass == .regular && size.width > size.height
}

/// Tab root: ArrangementView with Home in the leading half and the tab's content in
/// the trailing half (horizontal-only split, iOS 27.1+). When not side by side, shows
/// Home (Home tab) or the tab's content alone.
/// Home omits its own NavigationStack so the primary half does not reserve an empty
/// trailing column that looks like a sidebar gutter.
struct HomeArrangementView<Secondary: View>: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var authManager: AuthManager
    @ObservedObject var accountManager: AccountManager
    @ObservedObject var tunnelManager: TunnelManager
    @Binding var showAccountPicker: Bool
    @Binding var showOrganizationPicker: Bool
    @Binding var showExitNodePicker: Bool
    @Binding var showLoginView: Bool
    @Binding var startDeviceAuthImmediately: Bool
    @Binding var selectedTab: TabSelection
    /// True for non-Home tabs: when folded, show the tab's content instead of Home.
    let showsSecondaryWhenFolded: Bool
    /// Trailing-half content; the argument is true while shown beside Home.
    let secondary: (_ sideBySide: Bool) -> Secondary
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if #available(iOS 27.1, *) {
            // Measure the full arrangement (not a single pane): half-width Home
            // can be taller than wide even while the secondary is beside it.
            GeometryReader { geo in
                let sideBySide = isHomeStatusSideBySide(
                    horizontalSizeClass: horizontalSizeClass,
                    size: geo.size
                )
                if showsSecondaryWhenFolded && !sideBySide {
                    secondary(false)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    // No NavigationStack around Home: a stack in the primary half
                    // reserves an empty trailing column that reads as a sidebar gutter.
                    ArrangementView {
                        homeTab(
                            embedsNavigationStack: false,
                            // Hide only when Status is already the trailing pane.
                            showsStatusDetailsLink: !sideBySide
                                || (selectedTab != .home && selectedTab != .status)
                        )
                    } secondary: {
                        secondary(true)
                    }
                    .arrangementViewStyle(.split.axes(.horizontal))
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        } else if showsSecondaryWhenFolded {
            secondary(false)
        } else {
            homeTab(embedsNavigationStack: true, showsStatusDetailsLink: true)
        }
    }

    @ViewBuilder
    private func homeTab(
        embedsNavigationStack: Bool,
        showsStatusDetailsLink: Bool
    ) -> some View {
        HomeTabView(
            configManager: configManager,
            authManager: authManager,
            accountManager: accountManager,
            tunnelManager: tunnelManager,
            showAccountPicker: $showAccountPicker,
            showOrganizationPicker: $showOrganizationPicker,
            showExitNodePicker: $showExitNodePicker,
            showLoginView: $showLoginView,
            startDeviceAuthImmediately: $startDeviceAuthImmediately,
            selectedTab: $selectedTab,
            embedsNavigationStack: embedsNavigationStack,
            showsStatusDetailsLink: showsStatusDetailsLink
        )
    }
}

// MARK: - Home Tab View

struct HomeTabView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var authManager: AuthManager
    @ObservedObject var accountManager: AccountManager
    @ObservedObject var tunnelManager: TunnelManager
    @Binding var showAccountPicker: Bool
    @Binding var showOrganizationPicker: Bool
    @Binding var showExitNodePicker: Bool
    @Binding var showLoginView: Bool
    @Binding var startDeviceAuthImmediately: Bool
    @Binding var selectedTab: TabSelection
    /// When false, content is hosted inside an outer NavigationStack (Duo arrangement).
    var embedsNavigationStack: Bool = true
    /// When false, another tab's content is beside Home (Duo unfolded landscape).
    var showsStatusDetailsLink: Bool = true

    private var tunnelStatus: TunnelStatus {
        tunnelManager.status
    }

    /// WireGuard: switch is on when activating/active OR on-demand is engaged.
    private var isToggleOn: Bool {
        switch tunnelStatus {
        case .starting, .registering, .connected:
            return true
        case .disconnected:
            return tunnelManager.isOnDemandEnabled
        }
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { isToggleOn },
            set: { newValue in
                guard !authManager.sessionExpired else { return }
                // WireGuard: with on-demand rules the switch stays interactive in all states.
                if tunnelStatus == .starting && !tunnelManager.hasOnDemandRules { return }
                Task {
                    if newValue {
                        await tunnelManager.connect()
                    } else {
                        await tunnelManager.disconnect()
                    }
                }
            }
        )
    }

    
    /// Display text for the exit node row: the selected node's name, "…" while an
    /// active selection's name hasn't loaded yet (e.g. right after launch, before
    /// availableExitNodes is populated), or "None" when nothing is selected.
    private var activeExitNodeDisplayText: String {
        guard let activeId = tunnelManager.activeExitNodeId else { return "None" }
        return tunnelManager.availableExitNodes.first(where: { $0.siteResourceId == activeId })?.name ?? "…"
    }
    
    private var isInIntermediateState: Bool {
        // Used for showing loading animation - include both starting and registering
        switch tunnelStatus {
        case .starting, .registering:
            return true
        default:
            return false
        }
    }

    /// Yellow when on-demand engaged but not connected; green otherwise when on.
    private var toggleTint: Color {
        if tunnelManager.isOnDemandEnabled && !isInIntermediateState && tunnelStatus != .connected {
            return Color(uiColor: .systemYellow)
        }
        return Color(uiColor: .systemGreen)
    }

    private var statusColor: Color {
        switch tunnelStatus {
        case .connected:
            return .green
        case .starting, .registering:
            return .orange
        case .disconnected:
            return tunnelManager.isOnDemandEnabled ? Color(uiColor: .systemYellow) : .gray
        }
    }

    private var statusLabel: String {
        tunnelStatus.displayText
    }

    /// Shown on the same line as status when on-demand rules are configured.
    private var onDemandCaption: String? {
        guard tunnelManager.hasOnDemandRules else { return nil }
        return tunnelManager.isOnDemandEnabled ? "On-Demand Enabled" : "On-Demand Disabled"
    }
    
    var body: some View {
        Group {
            if embedsNavigationStack {
                NavigationStack { homeScrollContent }
            } else {
                homeScrollContent
            }
        }
    }

    private var homeScrollContent: some View {
        ScrollView {
                VStack(spacing: 24) {
                    // Logo
                    Image("PangolinLogo")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 60)
                        .padding(.top, 20)
                        .padding(.bottom, 15)
                    
                    // Server down message
                    if authManager.isServerDown {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text("The server appears to be down.")
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color(.systemGray6))
                        .cornerRadius(24)
                    }
                    
                    // Error message (for non-server-down, non-session-expired errors)
                    if let errorMessage = authManager.errorMessage, !authManager.isServerDown, !authManager.sessionExpired {
                        HStack {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundColor(.red)
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color(.systemGray6))
                        .cornerRadius(24)
                    }
                    
                    // Tunnel Status Card
                    VStack(spacing: 0) {
                        if authManager.sessionExpired {
                            HStack(spacing: 12) {
                                Image(systemName: "lock.fill")
                                Text("Account Locked")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Spacer()
                                Button("Log In") {
                                    startDeviceAuthImmediately = true
                                    showLoginView = true
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(authManager.isDeviceAuthInProgress)
                            }
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.systemGray6))
                            .cornerRadius(24)
                        } else {
                            Button(action: {
                                // WireGuard: with on-demand rules the control stays interactive while activating.
                                if tunnelStatus == .starting && !tunnelManager.hasOnDemandRules { return }
                                Task {
                                    if isToggleOn {
                                        await tunnelManager.disconnect()
                                    } else {
                                        await tunnelManager.connect()
                                    }
                                }
                            }) {
                                VStack(spacing: 8) {
                                    HStack(spacing: 12) {
                                        Circle()
                                            .fill(statusColor)
                                            .frame(width: 12, height: 12)

                                        Text(statusLabel)
                                            .font(.headline)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)

                                        if isInIntermediateState {
                                            ProgressView()
                                                .scaleEffect(0.8)
                                                .id("loading-progress")
                                        }

                                        Spacer(minLength: 8)

                                        Toggle("", isOn: toggleBinding)
                                            .tint(toggleTint)
                                            .allowsHitTesting(false)
                                    }

                                    if let onDemandCaption {
                                        Text(onDemandCaption)
                                            .font(.system(size: 13))
                                            .foregroundColor(.secondary)
                                            .multilineTextAlignment(.center)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                .padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .disabled(tunnelStatus == .starting && !tunnelManager.hasOnDemandRules)
                            .buttonStyle(.plain)
                            .background(Color(.systemGray6))
                            .cornerRadius(24)
                        }
                        
                        // Status page dropdown button (only when connected and not session expired;
                        // hidden when Status is already shown beside Home)
                        if showsStatusDetailsLink,
                           !authManager.sessionExpired,
                           tunnelStatus == .connected {
                            Button(action: {
                                selectedTab = .status
                            }) {
                                HStack {
                                    Text("View Status Details")
                                    
                                    Spacer()
                                    
                                    Image(systemName: "chevron.right")
                                        .foregroundColor(.secondary)
                                        .font(.caption)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(Color(.systemGray6))
                                .cornerRadius(24)
                                .padding(.top, 8)
                            }
                            .buttonStyle(.plain)
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.95)),
                                removal: .opacity.combined(with: .move(edge: .top))
                            ))
                        }
                    }
                    .animation(.easeInOut(duration: 0.3), value: tunnelStatus == .connected)
                    
                    // Account and Organization Section
                    if authManager.isAuthenticated {
                        VStack(alignment: .leading, spacing: 16) {
                            // Account section
                            VStack(alignment: .leading, spacing: 12) {
                                // Account section header
                                Text("Account")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                
                                // Account button
                                Button(action: {
                                    showAccountPicker = true
                                }) {
                                    HStack {
                                        Image(systemName: "person.circle.fill")
                                            .foregroundColor(.accentColor)
                                        
                                        VStack(alignment: .leading, spacing: 4) {
                                            if let user = authManager.currentUser {
                                                Text(user.displayName)
                                                    .font(.headline)
                                            } else if let account = accountManager.activeAccount {
                                                Text(account.displayName)
                                                    .font(.headline)
                                            } else {
                                                Text("Account")
                                                    .font(.headline)
                                            }
                                        }
                                        
                                        Spacer()
                                        
                                        Image(systemName: "chevron.right")
                                            .foregroundColor(.secondary)
                                            .font(.caption)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            
                            if let org = authManager.currentOrg {
                                VStack(alignment: .leading, spacing: 12) {
                                    // Organization section header
                                    Text("Organization")
                                        .font(.system(size: 13))
                                        .foregroundColor(.secondary)
                                    
                                    // Organization button
                                    Button(action: {
                                        showOrganizationPicker = true
                                    }) {
                                        HStack {
                                            Image(systemName: "building.2.fill")
                                                .foregroundColor(.accentColor)
                                            
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(org.name)
                                                    .font(.headline)
                                            }
                                            
                                            Spacer()
                                            
                                            Image(systemName: "chevron.right")
                                                .foregroundColor(.secondary)
                                                .font(.caption)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            
                            // Exit node section (hidden when session expired or the org has none;
                            // shown even if the name list hasn't loaded yet as long as there's an
                            // active selection to display, so it doesn't flash away and back)
                            if !authManager.sessionExpired,
                                !tunnelManager.availableExitNodes.isEmpty || tunnelManager.activeExitNodeId != nil {
                                VStack(alignment: .leading, spacing: 12) {
                                    // Exit node section header
                                    Text("Exit Node")
                                        .font(.system(size: 13))
                                        .foregroundColor(.secondary)
                                    
                                    // Exit node button
                                    Button(action: {
                                        showExitNodePicker = true
                                    }) {
                                        HStack {
                                            Image(systemName: "globe")
                                                .foregroundColor(.accentColor)
                                            
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(activeExitNodeDisplayText)
                                                    .font(.headline)
                                            }
                                            
                                            Spacer()
                                            
                                            Image(systemName: "chevron.right")
                                                .foregroundColor(.secondary)
                                                .font(.caption)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            
                            // Personal license notice (hidden when session expired)
                            if !authManager.sessionExpired,
                               let serverInfo = authManager.serverInfo,
                               serverInfo.build == "enterprise",
                               let licenseType = serverInfo.enterpriseLicenseType,
                               licenseType.lowercased() == "personal" {
                                Text("Licensed for personal use only.")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                            
                            // Unlicensed enterprise notice (hidden when session expired)
                            if !authManager.sessionExpired,
                               let serverInfo = authManager.serverInfo,
                               serverInfo.build == "enterprise",
                               !serverInfo.enterpriseLicenseValid {
                                Text("This server is unlicensed.")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                            
                            // OSS community edition notice (hidden when session expired)
                            if !authManager.sessionExpired,
                               let serverInfo = authManager.serverInfo,
                               serverInfo.build == "oss",
                               !serverInfo.supporterStatusValid {
                                Text("Community Edition. Consider supporting.")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding()
                        .background(Color(.systemGray6))
                        .cornerRadius(24)
                    }
                    
                    // Links Section
                    VStack(alignment: .leading, spacing: 12) {
                        // Links section header
                        Text("Links")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        
                        // Visit Dashboard button
                        if let hostname = accountManager.activeAccount?.hostname,
                           let dashboardURL = URL(string: hostname) {
                            Link(destination: dashboardURL) {
                                HStack {
                                    Text("Visit Dashboard")
                                        .foregroundColor(.primary)
                                    
                                    Spacer()
                                    
                                    Image(systemName: "arrow.up.forward")
                                        .foregroundColor(.secondary)
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        
                        if let docsURL = URL(string: "https://docs.pangolin.net/about/how-pangolin-works") {
                            Link(destination: docsURL) {
                                HStack {
                                    Text("How Pangolin Works")
                                        .foregroundColor(.primary)
                                    
                                    Spacer()
                                    
                                    Image(systemName: "arrow.up.forward")
                                        .foregroundColor(.secondary)
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        
                        if let docsURL = URL(string: "https://docs.pangolin.net") {
                            Link(destination: docsURL) {
                                HStack {
                                    Text("Documentation")
                                        .foregroundColor(.primary)
                                    
                                    Spacer()
                                    
                                    Image(systemName: "arrow.up.forward")
                                        .foregroundColor(.secondary)
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                    .background(Color(.systemGray6))
                    .cornerRadius(24)
                }
                .padding()
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Loading Overlay

struct LoadingOverlay: View {
    let isLoading: Bool
    let successMessage: String?
    
    var body: some View {
        if isLoading || successMessage != nil {
            ZStack {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                
                VStack(spacing: 12) {
                    if isLoading {
                        ProgressView()
                            .scaleEffect(1.2)
                    } else if let message = successMessage {
                        Image(systemName: "checkmark")
                            .font(.system(size: 24))
                        
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.primary)
                    }
                }
                .padding(18)
                .background {
                    RoundedRectangle(cornerRadius: 24)
                        .fill(Color(.systemBackground))
                }
            }
        }
    }
}

// MARK: - Account Management

struct AccountManagementView: View {
    @ObservedObject var accountManager: AccountManager
    @ObservedObject var authManager: AuthManager
    @ObservedObject var tunnelManager: TunnelManager
    @ObservedObject var apiClient: APIClient
    @Binding var showLoginView: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isSwitchingAccount = false
    @State private var isDeletingAccount = false
    @State private var showSuccessMessage: String? = nil
    
    private var accounts: [Account] {
        return Array(accountManager.accounts.values)
    }
    
    private var emailCounts: [String: Int] {
        Dictionary(grouping: accounts, by: { $0.email }).mapValues { $0.count }
    }
    
    private var currentAccountUserId: String? {
        accountManager.activeAccount?.userId
    }
    
    private func formatAccountLabel(account: Account) -> String {
        let displayName = account.displayName
        let count = emailCounts[account.email, default: 0]
        
        // If multiple accounts share the same email, show hostname to differentiate
        let text =
            count > 1
            ? "\(displayName) (\(account.hostname))"
            : displayName
        
        return text
    }
    
    private var shouldDisableAccountButton: Bool {
        if !tunnelManager.isNEConnected && tunnelManager.status != .starting {
            return false
        }
        switch tunnelManager.status {
        case .starting, .registering:
            return true
        default:
            return false
        }
    }

    private var deleteAccountFromServerURL: URL? {
        guard let hostname = accountManager.activeAccount?.hostname else { return nil }
        let base = hostname.hasSuffix("/") ? String(hostname.dropLast()) : hostname
        return URL(string: "\(base)?internal_redirect=/auth/delete-account")
    }

    var body: some View {
        NavigationStack {
            List {
                if !accounts.isEmpty {
                    Section {
                        ForEach(accounts, id: \.userId) { account in
                            let accountLabelText = formatAccountLabel(account: account)
                            
                            Button(action: {
                                Task {
                                    isSwitchingAccount = true
                                    await authManager.switchAccount(userId: account.userId)
                                    isSwitchingAccount = false
                                    showSuccessMessage = "Switched Account"
                                    
                                    // Wait a moment to show success message, then dismiss
                                    try? await Task.sleep(nanoseconds: 250_000_000)
                                    dismiss()
                                }
                            }) {
                                HStack {
                                    Text(accountLabelText)
                                        .foregroundColor(.primary)
                                    
                                    Spacer()
                                    
                                    if currentAccountUserId == account.userId {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                            .disabled(shouldDisableAccountButton || currentAccountUserId == account.userId)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task {
                                        isDeletingAccount = true
                                        await authManager.deleteAccount(userId: account.userId)
                                        isDeletingAccount = false
                                        
                                        // If we deleted the active account and there are no more accounts, dismiss
                                        if accountManager.activeAccount == nil {
                                            dismiss()
                                        }
                                    }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text("Available Accounts")
                    }
                }
                
                Section {
                    Button(action: {
                        dismiss()
                        showLoginView = true
                    }) {
                        HStack {
                            Text("Add Account")
                        }
                    }
                }

                if accountManager.activeAccount != nil {
                    Section {
                        Button(role: .destructive, action: {
                            Task {
                                await authManager.logout()
                                dismiss()
                            }
                        }) {
                            HStack {
                                Text("Logout")
                            }
                        }

                        if let deleteURL = deleteAccountFromServerURL {
                            Link(destination: deleteURL) {
                                HStack {
                                    Text("Delete Account from Server")
                                }
                            }
                            .id(accountManager.activeAccount?.hostname ?? "")
                        }
                    } header: {
                        Text("Current Account")
                    } footer: {
                        Text("These actions affect the account you are currently signed into.")
                    }
                }
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .overlay {
                LoadingOverlay(isLoading: isSwitchingAccount || isDeletingAccount, successMessage: showSuccessMessage)
            }
        }
    }
}

// MARK: - Exit Node Picker

struct ExitNodePickerView: View {
    @ObservedObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    
    private var shouldDisableButtons: Bool {
        if tunnelManager.isExitNodeLocked {
            return true
        }
        switch tunnelManager.status {
        case .starting, .registering:
            return true
        default:
            return false
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button(action: {
                        Task {
                            isApplying = true
                            await tunnelManager.disableExitNode()
                            isApplying = false
                            dismiss()
                        }
                    }) {
                        HStack {
                            Text("None")
                                .foregroundColor(.primary)
                            
                            Spacer()
                            
                            if tunnelManager.activeExitNodeId == nil {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                    .disabled(shouldDisableButtons || tunnelManager.activeExitNodeId == nil)
                    
                    ForEach(tunnelManager.availableExitNodes) { node in
                        Button(action: {
                            Task {
                                isApplying = true
                                await tunnelManager.selectExitNode(node)
                                isApplying = false
                                dismiss()
                            }
                        }) {
                            HStack {
                                Text(node.name)
                                    .foregroundColor(.primary)
                                
                                Spacer()
                                
                                if tunnelManager.activeExitNodeId == node.siteResourceId {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .disabled(shouldDisableButtons || tunnelManager.activeExitNodeId == node.siteResourceId)
                    }
                } header: {
                    Text("Route All Traffic Through")
                }
            }
            .navigationTitle("Exit Node")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .overlay {
                LoadingOverlay(isLoading: isApplying, successMessage: nil)
            }
            // Match macOS menu open: refetch so newly created exit nodes appear.
            .task {
                await tunnelManager.refreshExitNodes()
            }
        }
    }
}

// MARK: - Organization Picker

struct OrganizationPickerView: View {
    @ObservedObject var authManager: AuthManager
    @ObservedObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss
    @State private var isSwitchingOrg = false
    @State private var showSuccessMessage: String? = nil
    
    private var organizations: [Organization] {
        authManager.organizations
    }
    
    private var currentOrgId: String? {
        authManager.currentOrg?.orgId
    }
    
    private var shouldDisableOrgButtons: Bool {
        if !tunnelManager.isNEConnected && tunnelManager.status != .starting {
            return false
        }
        switch tunnelManager.status {
        case .starting, .registering:
            return true
        default:
            return false
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(organizations, id: \.orgId) { org in
                        Button(action: {
                            Task {
                                isSwitchingOrg = true
                                await authManager.selectOrganization(org)
                                isSwitchingOrg = false
                                showSuccessMessage = "Switched Organization"
                                
                                // Wait a moment to show success message, then dismiss
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                dismiss()
                            }
                        }) {
                            HStack {
                                Text(org.name)
                                    .foregroundColor(.primary)
                                
                                Spacer()
                                
                                if currentOrgId == org.orgId {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .disabled(shouldDisableOrgButtons || currentOrgId == org.orgId)
                    }
                } header: {
                    Text(organizations.count == 1 ? "1 Organization" : "\(organizations.count) Organizations")
                }
            }
            .navigationTitle("Organizations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .overlay {
                LoadingOverlay(isLoading: isSwitchingOrg, successMessage: showSuccessMessage)
            }
            // Match macOS menu open: refetch so newly created orgs appear.
            .task {
                await authManager.refreshOrganizations()
            }
        }
    }
}
