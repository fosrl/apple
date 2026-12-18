import SwiftUI

/// Settings for how the tunnel connects. They can be saved for all organizations or only the
/// current one, unlike the app-wide ones in `GeneralSettingsView`.
struct ConnectionSettingsView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var tunnelManager: TunnelManager
    /// Where changes are saved: the current org's own settings if it has them, otherwise the
    /// ones for all organizations.
    private var scope: SettingsScope {
        configManager.activeScope
    }

    private var serverSettings: ClientSettings? {
        configManager.serverSettings
    }

    private var orgName: String {
        configManager.managingOrgName
    }

    private var dnsOverrideEnabled: Bool {
        configManager.getDNSOverrideEnabled()
    }

    private var dnsTunnelEnabled: Bool {
        configManager.getDNSTunnelEnabled()
    }

    private var exitNodeTakesPrecedence: Bool {
        configManager.getExitNodeTakesPrecedence()
    }

    private var primaryDNSServer: String {
        configManager.getPrimaryDNSServer()
    }

    private var secondaryDNSServer: String {
        configManager.getSecondaryDNSServer()
    }

    private var displaySecondaryDNS: String {
        secondaryDNSServer.isEmpty ? "Not set" : secondaryDNSServer
    }

    private var tunnelMTUDisplay: String {
        String(configManager.getTunnelMTU())
    }

    private static let docsConfigureClientURL = URL(string: "https://docs.pangolin.net/manage/clients/configure-client")!

    var body: some View {
        Form {
            OrgSettingsModeSection(configManager: configManager)

            Section(header: Text("DNS Settings")) {
                Toggle(isOn: Binding(
                    get: { dnsOverrideEnabled },
                    set: { newValue in
                        _ = configManager.setDNSOverrideEnabled(newValue, scope: scope)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enable Aliases (DNS Override)")
                            .font(.body)
                            .managedLock(serverSettings?.overrideDns != nil)
                        Text("When enabled, the client uses custom DNS servers to resolve internal resources and aliases. This overrides your system's default DNS settings. Queries that cannot be resolved as a Pangolin resource will be forwarded to your configured Upstream DNS Server.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .tint(.accentColor)
                .disabled(serverSettings?.overrideDns != nil)

                Toggle(isOn: Binding(
                    get: { dnsTunnelEnabled },
                    set: { newValue in
                        _ = configManager.setDNSTunnelEnabled(newValue, scope: scope)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DNS Over Tunnel")
                            .font(.body)
                            .managedLock(serverSettings?.tunnelDns != nil)
                        Text("When enabled, DNS queries are routed through the tunnel for remote resolution. To ensure queries are tunneled correctly, you must define the DNS server as a Pangolin resource and enter its address as an Upstream DNS Server.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .tint(.accentColor)
                .disabled(!dnsOverrideEnabled || serverSettings?.tunnelDns != nil)

                if dnsOverrideEnabled {
                    NavigationLink {
                        DNSServerModalView(
                            title: "Primary Upstream DNS Server",
                            initialValue: primaryDNSServer,
                            onSave: { newValue in
                                _ = configManager.setPrimaryDNSServer(newValue, scope: scope)
                            }
                        )
                    } label: {
                        HStack {
                            Text("Primary Upstream DNS Server")
                                .managedLock(serverSettings?.managesUpstreamDNS == true)
                            Spacer()
                            Text(primaryDNSServer)
                                .foregroundColor(.secondary)
                        }
                    }
                    .disabled(serverSettings?.managesUpstreamDNS == true)

                    NavigationLink {
                        DNSServerModalView(
                            title: "Secondary Upstream DNS Server",
                            initialValue: secondaryDNSServer,
                            onSave: { newValue in
                                _ = configManager.setSecondaryDNSServer(newValue, scope: scope)
                            }
                        )
                    } label: {
                        HStack {
                            Text("Secondary Upstream DNS Server")
                                .managedLock(serverSettings?.managesUpstreamDNS == true)
                            Spacer()
                            Text(displaySecondaryDNS)
                                .foregroundColor(.secondary)
                        }
                    }
                    .disabled(serverSettings?.managesUpstreamDNS == true)

                    NavigationLink {
                        MatchDomainsView(
                            initial: configManager.getMatchDomains(),
                            onSave: { configManager.setMatchDomains($0) }
                        )
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(MatchDomain.settingTitle)
                                    .font(.body)
                                    .managedLock(configManager.managesMatchDomains)
                                Text(MatchDomain.settingDescription)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(MatchDomain.summary(configManager.getMatchDomains()))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .disabled(configManager.managesMatchDomains)
                }
            }

            Section(header: Text("Advanced")) {
                Toggle(isOn: Binding(
                    get: { exitNodeTakesPrecedence },
                    set: { newValue in
                        _ = configManager.setExitNodeTakesPrecedence(newValue, scope: scope)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Exit Node Takes Precedence Over Resources")
                            .font(.body)
                            .managedLock(serverSettings?.exitNodeTakesPrecedence != nil)
                        Text("When enabled, routes for individual resources are not added to the system and their aliases are not resolved, so all traffic is sent through the exit node instead of directly to resources.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .tint(.accentColor)
                .disabled(serverSettings?.exitNodeTakesPrecedence != nil)

                NavigationLink {
                    MTUModalView(
                        title: "MTU",
                        initialValue: tunnelMTUDisplay,
                        onSave: { newValue in
                            _ = configManager.setTunnelMTUFromString(newValue, scope: scope)
                        }
                    )
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("MTU")
                                .font(.body)
                                .managedLock(serverSettings?.mtu != nil)
                            Text("Your sites must be configured to use the same MTU value.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(tunnelMTUDisplay)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(serverSettings?.mtu != nil)
            }

            Section(header: Text("Help")) {
                Link(destination: Self.docsConfigureClientURL) {
                    HStack {
                        Text("See docs for more info on these settings")
                        Spacer()
                        Image(systemName: "arrow.up.forward")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Connection")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await tunnelManager.pollClientSettings()
        }
    }
}

/// Edits the match domains (Match and Route Names): the names the DNS proxy resolves, each with
/// optional DNS servers of its own and whether to reach them through the tunnel. Other names go
/// to the system's DNS servers.
struct MatchDomainsView: View {
    /// Saves the list; false if it couldn't be saved.
    let onSave: ([MatchDomain]) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [MatchDomainDraft]
    @State private var errorMessage: String?

    init(initial: [MatchDomain], onSave: @escaping ([MatchDomain]) -> Bool) {
        self.onSave = onSave
        self._drafts = State(initialValue: initial.map { MatchDomainDraft($0) })
    }

    var body: some View {
        Form {
            Section {
                Text(MatchDomain.editorDescription)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if drafts.isEmpty {
                Section {
                    Text("All names")
                        .foregroundColor(.secondary)
                }
            }

            ForEach($drafts) { $draft in
                Section {
                    TextField("Name, e.g. *.corp.internal", text: $draft.domain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("DNS servers (upstream if empty)", text: $draft.servers)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.numbersAndPunctuation)
                    Toggle("Send Over Tunnel", isOn: $draft.sendOverTunnelShown)
                        .disabled(!draft.canSendOverTunnel)
                    Button("Remove Name", role: .destructive) {
                        let id = draft.id
                        drafts.removeAll { $0.id == id }
                    }
                }
            }

            Section {
                Button("Add Name") {
                    drafts.append(MatchDomainDraft())
                }
            } footer: {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            Section(MatchDomain.routingNotesTitle) {
                ForEach(MatchDomain.routingNotes, id: \.self) { note in
                    Text(LocalizedStringKey(note))
                        .font(.footnote)
                }
            }
        }
        .onChange(of: drafts) { _, _ in errorMessage = nil }
        .navigationTitle(MatchDomain.settingTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    save()
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func save() {
        switch MatchDomainDraft.matchDomains(from: drafts) {
        case .success(let entries):
            if onSave(entries) {
                dismiss()
            } else {
                errorMessage = "Failed to save settings. Please try again."
            }
        case .failure(let error):
            errorMessage = error.message
        }
    }
}

/// The Settings tab: app-wide settings and connection settings, each on its own page.
struct SettingsView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var tunnelManager: TunnelManager
    var splitLeadingInset: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        GeneralSettingsView(configManager: configManager, tunnelManager: tunnelManager)
                    } label: {
                        SettingsLinkLabel(
                            title: "General",
                            subtitle: "Live Activity and on-demand activation. Applies to every organization and account.",
                            systemImage: "gearshape.fill"
                        )
                    }

                    NavigationLink {
                        ConnectionSettingsView(configManager: configManager, tunnelManager: tunnelManager)
                    } label: {
                        SettingsLinkLabel(
                            title: "Connection",
                            subtitle: "DNS and advanced settings. Can be saved for all organizations or only one.",
                            systemImage: "network"
                        )
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
        // Outside the stack so pushed settings pages get the inset too.
        .splitPaneLeadingInset(splitLeadingInset)
    }
}

private struct SettingsLinkLabel: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

/// App-wide settings for this device. Unlike `ConnectionSettingsView`, these are the same for
/// every organization and account.
struct GeneralSettingsView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var tunnelManager: TunnelManager
    @AppStorage(VPNLiveActivityManager.enabledDefaultsKey) private var liveActivityEnabled = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $liveActivityEnabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dynamic Island & Live Activity")
                            .font(.body)
                        Text("Show connection status in the Dynamic Island and on the Lock Screen.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .tint(.accentColor)
                .onChange(of: liveActivityEnabled) { _, _ in
                    VPNLiveActivityManager.shared.applyEnabledPreference()
                }
            }

            OnDemandActivationSection(
                configManager: configManager,
                tunnelManager: tunnelManager
            )
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }
}
