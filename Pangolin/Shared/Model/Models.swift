import Foundation

// MARK: - Match Domains

/// One match domain: an FQDN wildcard pattern (using * and ? wildcards, e.g.
/// "*.proxy.internal") and, optionally, where olm sends the queries it matches. Without
/// `servers`, olm uses the primary and secondary upstream DNS servers; without `tunnel`, the
/// DNS over tunnel setting. Matches olm's dns.MatchDomain.
///
/// In JSON an entry is either a pattern string, the format older versions use, or an object:
/// `{"domain": "*.corp.internal", "servers": ["10.0.0.53"], "tunnel": true}`. Entries without
/// servers or a tunnel setting are written as strings, so older versions can still read them.
struct MatchDomain: Codable, Hashable {
    var domain: String
    /// IP addresses of the DNS servers for this domain.
    var servers: [String]?
    /// Whether to query the servers through the tunnel.
    var tunnel: Bool?

    init(domain: String, servers: [String]? = nil, tunnel: Bool? = nil) {
        self.domain = domain
        self.servers = servers
        self.tunnel = tunnel
    }

    private enum CodingKeys: String, CodingKey {
        case domain
        case servers
        case tunnel
    }

    init(from decoder: Decoder) throws {
        if let pattern = try? decoder.singleValueContainer().decode(String.self) {
            self.init(domain: pattern)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            domain: try container.decode(String.self, forKey: .domain),
            servers: try container.decodeIfPresent([String].self, forKey: .servers),
            tunnel: try container.decodeIfPresent(Bool.self, forKey: .tunnel))
    }

    func encode(to encoder: Encoder) throws {
        if isPlain {
            var container = encoder.singleValueContainer()
            try container.encode(domain)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(domain, forKey: .domain)
        try container.encodeIfPresent(servers, forKey: .servers)
        try container.encodeIfPresent(tunnel, forKey: .tunnel)
    }

    /// Whether the entry only names a pattern, as entries in the older string-only format do.
    var isPlain: Bool {
        (servers ?? []).isEmpty && tunnel == nil
    }

    /// The entry as a property list value for the tunnel options: the pattern string when
    /// plain, otherwise a dictionary with the same keys as the JSON object.
    var propertyListValue: NSObject {
        if isPlain {
            return domain as NSString
        }
        let entry = NSMutableDictionary()
        entry["domain"] = domain as NSString
        if let servers, !servers.isEmpty {
            entry["servers"] = servers as NSArray
        }
        if let tunnel {
            entry["tunnel"] = NSNumber(value: tunnel)
        }
        return entry
    }
}

extension MatchDomain {
    /// A short summary of a match domains list for Settings.
    static func summary(_ entries: [MatchDomain]) -> String {
        switch entries.count {
        case 0: return "All names"
        case 1: return entries[0].domain
        default: return "\(entries.count) names"
        }
    }

    /// The name of the match domains setting in Settings.
    static let settingTitle = "Match and Route Names"

    /// What the Match and Route Names setting does, below its name in Settings.
    static let settingDescription =
        "Optionally list the names Pangolin should look up, and add DNS servers to ask for each one. If the list is empty, Pangolin looks up every name."

    /// What the match domains editor does, below its title.
    static let editorDescription =
        "List the names Pangolin should look up, and optionally the DNS servers to ask for each one. If the list is empty, Pangolin looks up every name."

    /// The title of the notes on how lookups are routed, in the editor.
    static let routingNotesTitle = "How lookups are routed"

    /// How lookups are routed, one note per item, as Markdown (backticks for code).
    static let routingNotes = [
        "If no names are entered below, all names are captured by Pangolin and routed to the upstream servers (default configuration). If names are entered, a name that doesn't match any name here skips Pangolin and goes to your device's own DNS servers.",
        "Names are checked top to bottom, and the first match is used.",
        "To give a name more than one DNS server, separate them with commas, like `10.0.0.53, 10.0.0.54`. A name with no DNS servers uses the Primary and Secondary Upstream DNS Servers.",
        "Send Over Tunnel sends lookups to that name's DNS servers through the tunnel, so it needs at least one server. Left unchecked, the name follows the DNS Over Tunnel setting. Servers reached through the tunnel must be IPv4 addresses that a Pangolin resource covers.",
        "`*` matches any characters, so `*.corp.internal` matches `vpn.corp.internal` but not `corp.internal` itself.",
        "`?` matches exactly one character, so `host-0?.corp.internal` matches `host-01.corp.internal` but not `host-10.corp.internal`.",
    ]
}

/// A match domain being edited in Settings. Its DNS servers stay as typed until it's saved.
///
/// Settings offers one checkbox, Send Over Tunnel: on sends the queries to the entry's DNS
/// servers through the tunnel (`tunnel` true), off follows the DNS Over Tunnel setting
/// (`tunnel` nil). Sending them over the local network (`tunnel` false) can only be set in the
/// config file for now; such an entry shows the box off and keeps false unless the box is
/// turned on. The box only applies to the entry's own servers, so it's off and can't be turned
/// on while the entry has none.
struct MatchDomainDraft: Identifiable, Hashable {
    let id = UUID()
    var domain: String
    var servers: String
    var sendOverTunnel: Bool
    /// The entry's tunnel setting when the editor opened.
    private let storedTunnel: Bool?

    init(domain: String = "", servers: String = "", tunnel: Bool? = nil) {
        self.domain = domain
        self.servers = servers
        self.sendOverTunnel = tunnel == true
        self.storedTunnel = tunnel
    }

    init(_ entry: MatchDomain) {
        self.init(
            domain: entry.domain,
            servers: (entry.servers ?? []).joined(separator: ", "),
            tunnel: entry.tunnel)
    }

    /// The DNS servers as typed, split on commas and whitespace.
    var serverList: [String] {
        servers.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// Whether Send Over Tunnel can be turned on: only with DNS servers of its own.
    var canSendOverTunnel: Bool { !serverList.isEmpty }

    /// Send Over Tunnel as shown: never on without DNS servers.
    var sendOverTunnelShown: Bool {
        get { sendOverTunnel && canSendOverTunnel }
        set { sendOverTunnel = newValue }
    }

    /// The tunnel setting to save.
    var tunnel: Bool? {
        if sendOverTunnel && canSendOverTunnel { return true }
        return storedTunnel == false ? false : nil
    }

    struct ValidationError: Error {
        let message: String
    }

    /// Checks the drafts and turns them into match domains, dropping drafts left empty. The
    /// error names the domain that's wrong, to show below the list.
    static func matchDomains(from drafts: [MatchDomainDraft]) -> Result<[MatchDomain], ValidationError> {
        var entries: [MatchDomain] = []
        for draft in drafts {
            let domain = draft.domain.trimmingCharacters(in: .whitespacesAndNewlines)
            let servers = draft.serverList
            if domain.isEmpty {
                if servers.isEmpty { continue }
                return .failure(ValidationError(
                    message: "Enter a domain for the DNS servers \(servers.joined(separator: ", "))"))
            }
            if domain.contains(where: { $0 == "," || $0.isWhitespace }) {
                return .failure(ValidationError(
                    message: "\"\(domain)\" isn't a domain. Enter one domain per row, like *.corp.internal"))
            }
            for server in servers {
                guard let isIPv4 = IPAddressValidator.dnsServerIsIPv4(server) else {
                    return .failure(ValidationError(
                        message: "\(domain): \"\(server)\" isn't an IP address (e.g., 10.0.0.53 or 10.0.0.53:5353)"))
                }
                if draft.tunnel == true && !isIPv4 {
                    return .failure(ValidationError(
                        message: "\(domain): DNS servers reached through the tunnel must be IPv4 addresses"))
                }
            }
            entries.append(MatchDomain(
                domain: domain,
                servers: servers.isEmpty ? nil : servers,
                tunnel: draft.tunnel))
        }
        return .success(entries)
    }
}

// MARK: - Configuration

struct Config: Codable {
    var dnsOverrideEnabled: Bool?
    var dnsTunnelEnabled: Bool?
    var primaryDNSServer: String?
    var secondaryDNSServer: String?
    var tunnelMTU: Int?
    /// FQDN wildcard patterns (using * and ? wildcards, e.g. "*.proxy.internal") that olm
    /// should check against local records/upstream DNS, each with optional DNS servers and
    /// tunnel setting of its own (see `MatchDomain`). Queries for domains that don't match any
    /// pattern are sent directly to the host's system DNS servers instead. Nil/empty means
    /// match every domain (the feature is disabled).
    var matchDomains: [MatchDomain]?
    /// When enabled, routes for individual resources are not added to the routing table and
    /// their aliases are not resolved, so all traffic is sent through the exit node instead of
    /// directly to resources. Exit node (gateway) routes are unaffected. Matches olm's
    /// TunnelConfig.DisableRoutesAndAliasesOnExitNode.
    var exitNodeTakesPrecedence: Bool?
    /// When set, overrides Sparkle's automatic update check preference.
    var autoUpdateChecksEnabled: Bool?
    /// When set, overrides Sparkle's automatic download/install preference.
    var autoDownloadUpdatesEnabled: Bool?
    /// When set, overrides Sparkle's scheduled check interval (seconds; minimum 3600).
    var updateCheckIntervalSeconds: Int?

    /// Overrides the cookie name the session token is sent and read under. Nil/empty means use
    /// the API client's built-in default ("p_session_token"). Matches Windows' sessionCookieName.
    var sessionCookieName: String?

    /// On-demand: connect on cellular (iOS) or ethernet (macOS).
    var onDemandNonWiFiEnabled: Bool?
    /// On-demand: connect on Wi-Fi.
    var onDemandWiFiEnabled: Bool?
    /// On-demand SSID filter mode when Wi-Fi is enabled.
    var onDemandSSIDOption: OnDemandSSIDOptionKind?
    /// SSIDs for only/except modes.
    var onDemandSSIDs: [String]?

    /// Per-org overrides, keyed by org ID. Precedence when connecting to an org: server
    /// settings, then its entry here, then the global settings above.
    var orgs: [String: OrgConfig]?

    enum CodingKeys: String, CodingKey {
        case dnsOverrideEnabled
        case dnsTunnelEnabled
        case primaryDNSServer
        case secondaryDNSServer
        case tunnelMTU
        case matchDomains = "dnsMatchDomains"
        case exitNodeTakesPrecedence
        case autoUpdateChecksEnabled
        case autoDownloadUpdatesEnabled
        case updateCheckIntervalSeconds
        case onDemandNonWiFiEnabled
        case onDemandWiFiEnabled
        case onDemandSSIDOption
        case onDemandSSIDs
        case sessionCookieName
        case orgs
    }
}

/// The `orgs` section of pangolin.json: the settings of `Config` that can be set per org, plus
/// `exitNodeResourceId`. An exit node only means something within one org, so it has no global
/// equivalent.
struct OrgConfig: Codable {
    var dnsOverrideEnabled: Bool?
    var dnsTunnelEnabled: Bool?
    var primaryDNSServer: String?
    var secondaryDNSServer: String?
    var tunnelMTU: Int?
    var matchDomains: [MatchDomain]?
    var exitNodeTakesPrecedence: Bool?
    var exitNodeResourceId: Int?

    enum CodingKeys: String, CodingKey {
        case dnsOverrideEnabled
        case dnsTunnelEnabled
        case primaryDNSServer
        case secondaryDNSServer
        case tunnelMTU
        case matchDomains = "dnsMatchDomains"
        case exitNodeTakesPrecedence
        case exitNodeResourceId
    }

    /// Whether any of the settings the user can switch between all organizations and this org's
    /// own are set here.
    var hasOwnSettings: Bool {
        dnsOverrideEnabled != nil || dnsTunnelEnabled != nil || primaryDNSServer != nil
            || secondaryDNSServer != nil || tunnelMTU != nil || exitNodeTakesPrecedence != nil
    }

    var isEmpty: Bool {
        dnsOverrideEnabled == nil && dnsTunnelEnabled == nil && primaryDNSServer == nil
            && secondaryDNSServer == nil && tunnelMTU == nil && matchDomains == nil
            && exitNodeTakesPrecedence == nil && exitNodeResourceId == nil
    }
}

/// The server's GET /org/:orgId/my-client-settings response. A nil field isn't managed by the
/// server.
struct ClientSettings: Codable, Hashable {
    var overrideDns: Bool?
    var mtu: Int?
    var tunnelDns: Bool?
    var primaryDns: String?
    var secondaryDns: String?
    var exitNodeTakesPrecedence: Bool?
    var exitNodeSiteResourceId: Int?
    var exitNodeLocked: Bool?
    /// The match domain patterns alone, as servers that predate `matchDomainRoutes` send them.
    var matchDomains: [String]?
    /// The same entries in full, with each one's DNS servers and tunnel setting.
    var matchDomainRoutes: [MatchDomain]?
    var preferLocalRoutes: Bool?

    /// The match domains the server manages, or nil if it doesn't: the full entries when the
    /// server sends them, otherwise its plain patterns.
    var managedMatchDomains: [MatchDomain]? {
        if let matchDomainRoutes, !matchDomainRoutes.isEmpty {
            return matchDomainRoutes
        }
        return matchDomains.map { $0.map { MatchDomain(domain: $0) } }
    }

    /// The exit node the server forces, or nil if it forces none.
    var lockedExitNode: Int? {
        exitNodeLocked == true ? exitNodeSiteResourceId : nil
    }

    /// The upstream DNS servers are managed together, since they form one list.
    var managesUpstreamDNS: Bool {
        primaryDns != nil || secondaryDns != nil
    }
}

struct MyClientSettingsResponse: Codable {
    let settings: ClientSettings?
}

/// Where a change to a setting that can differ per org is saved.
enum SettingsScope {
    case global
    case org
}

// MARK: - Account Types

struct Account: Identifiable, Codable, Hashable {
    struct OrgSettings: Codable, Hashable {
        var exitNodeResourceId: Int? = nil
        /// The settings the org's server manages for this user, as last fetched from it.
        /// Refreshed on every connect and when Settings opens; only kept here so they still
        /// apply if the server can't be reached.
        var serverSettings: ClientSettings? = nil

        var isEmpty: Bool {
            exitNodeResourceId == nil && serverSettings == nil
        }
    }

    var id: String { userId }

    let userId: String
    let hostname: String
    let email: String
    var orgId: String
    var username: String?
    var name: String?
    var orgSettings: [String: OrgSettings]? = nil
}

extension Account {
    var displayName: String {
        if !email.isEmpty {
            return email
        }
        if let name = name, !name.isEmpty {
            return name
        }
        if let username = username, !username.isEmpty {
            return username
        }
        return "Account"
    }
}

struct AccountStore: Codable {
    var activeUserId: String
    var accounts: [String: Account]

    init(activeUserId: String = "", accounts: [String: Account] = [:]) {
        self.accounts = accounts
        self.activeUserId = activeUserId
    }
}

// MARK: - API Response Types

struct APIResponse<T: Codable>: Codable {
    let data: T?
    let success: Bool?
    let error: Bool?
    let message: String?
    let status: Int?
    let stack: String?
}

// MARK: - Authentication

struct LoginRequest: Codable {
    let email: String
    let password: String
    let code: String?
}

struct LoginResponse: Codable {
    let codeRequested: Bool?
    let emailVerificationRequired: Bool?
    let useSecurityKey: Bool?
    let twoFactorSetupRequired: Bool?
}

struct DeviceAuthStartRequest: Codable {
    let applicationName: String
    let deviceName: String?
}

struct DeviceAuthStartResponse: Codable {
    let code: String
    let expiresInSeconds: Int64
}

struct DeviceAuthPollResponse: Codable {
    let verified: Bool
    let message: String?
    let token: String?
}

// MARK: - User

struct User: Codable {
    let userId: String
    let email: String
    let username: String?
    let name: String?
    let type: String?
    let twoFactorEnabled: Bool?
    let emailVerified: Bool?
    let serverAdmin: Bool?
    let idpName: String?
    let idpId: Int?
}

extension User {
    var displayName: String {
        if !email.isEmpty {
            return email
        }
        if let name = name, !name.isEmpty {
            return name
        }
        if let username = username, !username.isEmpty {
            return username
        }
        return "User"
    }
}

// MARK: - Organizations

struct Organization: Codable {
    let orgId: String
    let name: String
    let isOwner: Bool?
}

struct Org: Codable {
    let orgId: String
    let name: String
    // Add other Org fields as needed based on server schema
}

struct GetOrgResponse: Codable {
    let org: Org
}

struct ListUserOrgsResponse: Codable {
    let orgs: [Organization]
    let pagination: Pagination?
}

// MARK: - Organization Access Policy

struct MaxSessionLengthPolicy: Codable {
    let compliant: Bool
    let maxSessionLengthHours: Float
    let sessionAgeHours: Float
}

struct PasswordAgePolicy: Codable {
    let compliant: Bool
    let maxPasswordAgeDays: Float
    let passwordAgeDays: Float
}

struct OrgAccessPolicies: Codable {
    let requiredTwoFactor: Bool?
    let maxSessionLength: MaxSessionLengthPolicy?
    let passwordAge: PasswordAgePolicy?
}

struct CheckOrgUserAccessResponse: Codable {
    let allowed: Bool
    let error: String?
    let policies: OrgAccessPolicies?
}

// MARK: - Client

struct GetClientResponse: Codable {
    let siteIds: [Int]
    let clientId: Int
    let orgId: String
    let exitNodeId: Int?
    let userId: String?
    let name: String
    let pubKey: String?
    let olmId: String?
    let subnet: String
    let megabytesIn: Int?
    let megabytesOut: Int?
    let lastBandwidthUpdate: String?
    let lastPing: Int?
    let type: String
    let online: Bool
    let lastHolePunch: Int?
}

struct Pagination: Codable {
    let total: Int?
    let limit: Int?
    let offset: Int?
}

// MARK: - OLM

struct Olm: Codable {
    let olmId: String
    let userId: String
    let name: String?
    let secret: String?
    let blocked: Bool?
}

struct CreateOlmRequest: Codable {
    let name: String
}

struct CreateOlmResponse: Codable {
    let olmId: String
    let secret: String
}

struct RecoverOlmRequest: Codable {
    let platformFingerprint: String
}

struct RecoverOlmResponse: Codable {
    let olmId: String
    let secret: String
}

// MARK: - Fingerprint/Posture Checks

struct Fingerprint: Codable {
    let username: String
    let hostname: String
    let platform: String
    let osVersion: String
    let kernelVersion: String
    let arch: String
    let deviceModel: String
    let serialNumber: String
    let platformFingerprint: String
}

/// Nil values are left out of the JSON: the check couldn't be read on this device.
struct Postures: Codable, Equatable {
    let autoUpdatesEnabled: Bool?
    let biometricsEnabled: Bool?
    let diskEncrypted: Bool?
    let firewallEnabled: Bool?
    let tpmAvailable: Bool?

    let macosSipEnabled: Bool?
    let macosGatekeeperEnabled: Bool?
    let macosFirewallStealthMode: Bool?
}

/// A device posture requirement of the organization that this device doesn't meet.
struct PostureCheck: Codable, Equatable, Identifiable {
    /// "platform", "osVersion", or the name of a value in `Postures`.
    let id: String
    let label: String
    /// "fail", or "unknown" when the check couldn't be read.
    let status: String
    /// What is wrong and how to fix it.
    let message: String
}

// MARK: - Tunnel Status

enum TunnelStatus: String, CaseIterable {
    case disconnected = "Disconnected"
    case starting = "Starting..."
    case registering = "Registering..."
    case connected = "Connected"

    var displayText: String {
        // Remove ellipsis from loading states for cleaner display
        switch self {
        case .starting:
            return "Starting"
        case .registering:
            return "Registering"
        default:
            return self.rawValue
        }
    }
}

// MARK: - Socket API

struct SocketStatusError: Codable, Equatable {
    let code: String
    let message: String
    /// Set when the organization refused this device because of its posture.
    let checks: [PostureCheck]?
}

struct SocketStatusResponse: Codable, Equatable {
    let status: String?
    let connected: Bool
    let terminated: Bool
    let tunnelIP: String?
    let version: String?
    let agent: String?
    let peers: [String: SocketPeer]?
    let registered: Bool?
    let orgId: String?
    let networkSettings: NetworkSettings?
    let error: SocketStatusError?
    let exitNode: ExitNodeStatus?
    /// Whether all traffic is routed through a gateway (exit node), the gateway site resource
    /// it was selected from, and the sites currently in use for it.
    let gatewayActive: Bool?
    let gatewaySiteResourceId: Int?
    let gatewaySiteIds: [Int]?
    /// DNS block page state; present only while the org blocks domains that get a block page.
    let blockPage: BlockPageStatus?
}

/// Whether browsers opening a blocked domain see Pangolin's block page. Over HTTPS that needs
/// the system to trust this device's block page certificate authority, which the macOS app
/// installs with the user's approval (see BlockPageTrustManager).
struct BlockPageStatus: Codable, Equatable {
    /// Blocked domains go to the block page; when false their lookups fail instead.
    let active: Bool
    /// The system trusts the block page CA.
    let trusted: Bool
    let caPath: String?
    /// Why the block page is off, if it is.
    let error: String?
    /// The CA exists but is not trusted yet, so installing it would turn the block page on.
    let needsTrust: Bool?
}

struct SocketPeer: Codable, Equatable {
    let siteId: Int?
    let name: String?
    let connected: Bool?
    let rtt: Int64?  // nanoseconds
    let lastSeen: String?
    let endpoint: String?
    let isRelay: Bool?
    let isLocal: Bool?
}

// ExitNodeStatus represents the connectivity status of the client's own exit
// node connection (used for site resources hosted on the exit node).
struct ExitNodeStatus: Codable, Equatable {
    let connected: Bool
    let rtt: Int64?  // nanoseconds
    let lastSeen: String?
    let endpoint: String?
}

struct SiteStatusItem: Identifiable, Equatable {
    let id: String
    let name: String
    let connected: Bool
    let endpoint: String?
    let lastSeen: String?
    /// "Local", "Relay", or "Direct". Nil when the status payload has no connection flags.
    let connection: String?
    /// True when this site is one of those currently used as the exit node (gateway)
    /// that all traffic is routed through.
    let isGateway: Bool

    static func list(from status: SocketStatusResponse) -> [SiteStatusItem] {
        var items: [SiteStatusItem] = []
        if let exitNode = status.exitNode {
            items.append(
                SiteStatusItem(
                    id: "exit-node",
                    name: "Pangolin Server",
                    connected: exitNode.connected,
                    endpoint: exitNode.endpoint,
                    lastSeen: exitNode.lastSeen,
                    connection: nil,
                    isGateway: false
                )
            )
        }
        let gatewaySiteIds: Set<Int> = status.gatewayActive == true ? Set(status.gatewaySiteIds ?? []) : []
        if let peers = status.peers {
            for key in peers.keys.sorted() {
                guard let peer = peers[key] else { continue }
                items.append(
                    SiteStatusItem(
                        id: key,
                        name: peer.name ?? "Unknown",
                        connected: peer.connected ?? false,
                        endpoint: peer.endpoint,
                        lastSeen: peer.lastSeen,
                        connection: connectionLabel(isLocal: peer.isLocal, isRelay: peer.isRelay),
                        isGateway: peer.siteId.map { gatewaySiteIds.contains($0) } ?? false
                    )
                )
            }
        }
        return items
    }

    static func connectionLabel(isLocal: Bool?, isRelay: Bool?) -> String {
        if isLocal == true {
            return "Local"
        }
        if isRelay == true {
            return "Relay"
        }
        return "Direct"
    }
}

extension SocketStatusResponse {
    /// Summarizes the exit node the same way the Windows status does: "Off", or "Active"
    /// followed by the exit node's name in parentheses when it is among `exitNodes`.
    func gatewayLabel(exitNodes: [SiteResource]) -> String {
        guard gatewayActive == true else { return "Off" }
        if let id = gatewaySiteResourceId,
            let name = exitNodes.first(where: { $0.siteResourceId == id })?.name
        {
            return "Active (\(name))"
        }
        return "Active"
    }
}

struct NetworkSettings: Codable, Equatable {
    let tunnelRemoteAddress: String?
    let mtu: Int?
    let dnsServers: [String]?
    let ipv4Addresses: [String]?
    let ipv4SubnetMasks: [String]?
    let ipv4IncludedRoutes: [IPv4Route]?
    let ipv4ExcludedRoutes: [IPv4Route]?
    let ipv6Addresses: [String]?
    let ipv6NetworkPrefixes: [String]?
    let ipv6IncludedRoutes: [IPv6Route]?
    let ipv6ExcludedRoutes: [IPv6Route]?

    enum CodingKeys: String, CodingKey {
        case tunnelRemoteAddress = "tunnel_remote_address"
        case mtu
        case dnsServers = "dns_servers"
        case ipv4Addresses = "ipv4_addresses"
        case ipv4SubnetMasks = "ipv4_subnet_masks"
        case ipv4IncludedRoutes = "ipv4_included_routes"
        case ipv4ExcludedRoutes = "ipv4_excluded_routes"
        case ipv6Addresses = "ipv6_addresses"
        case ipv6NetworkPrefixes = "ipv6_network_prefixes"
        case ipv6IncludedRoutes = "ipv6_included_routes"
        case ipv6ExcludedRoutes = "ipv6_excluded_routes"
    }
}

struct IPv4Route: Codable, Equatable {
    let destinationAddress: String
    let subnetMask: String?
    let gatewayAddress: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case destinationAddress = "destination_address"
        case subnetMask = "subnet_mask"
        case gatewayAddress = "gateway_address"
        case isDefault = "is_default"
    }
}

struct IPv6Route: Codable, Equatable {
    let destinationAddress: String
    let networkPrefixLength: Int?
    let gatewayAddress: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case destinationAddress = "destination_address"
        case networkPrefixLength = "network_prefix_length"
        case gatewayAddress = "gateway_address"
        case isDefault = "is_default"
    }
}

struct SocketExitResponse: Codable {
    let status: String
}

struct SocketSwitchOrgRequest: Codable {
    let orgId: String
    
    enum CodingKeys: String, CodingKey {
        case orgId = "org_id"
    }
}

struct SocketSwitchOrgResponse: Codable {
    let status: String
}

struct UpdateMetadataResponse: Codable {
    let status: String
}

struct SocketSelectGatewayRequest: Codable {
    let siteResourceId: Int
    let siteIds: [Int]
}

struct SocketGatewayResponse: Codable {
    let status: String
}

// MARK: - Gateway (Exit Node) Resources

/// A site resource as returned by GET /org/:orgId/site-resources. Only the fields the exit node
/// picker needs are modeled. Gateway-mode resources are what the app calls exit nodes.
struct SiteResource: Codable, Identifiable, Equatable {
    var id: Int { siteResourceId }

    let siteResourceId: Int
    let niceId: String
    let name: String
    let mode: String
    let enabled: Bool
    let siteIds: [Int]
}

struct ListSiteResourcesResponse: Codable {
    let siteResources: [SiteResource]
}

// MARK: - Server Info

struct ServerInfo: Codable {
    let version: String
    let supporterStatusValid: Bool
    let build: String  // "oss" | "enterprise" | "saas"
    let enterpriseLicenseValid: Bool
    let enterpriseLicenseType: String?
}

// MARK: - Resource Launcher

struct LauncherLabel: Codable, Equatable, Hashable {
    let labelId: Int
    let name: String
    let color: String
}

struct LauncherSiteInfo: Codable, Equatable, Hashable, Identifiable {
    var id: Int { siteId }

    let siteId: Int
    let name: String
    let niceId: String
    let type: String
    let online: Bool?
}

/// A resource from the launcher API. `resourceType` is "site" for private resources and
/// "public" for public ones.
struct LauncherResource: Codable, Equatable, Identifiable {
    var id: String { launcherResourceKey }

    let launcherResourceKey: String
    let resourceType: String
    let resourceId: Int
    let siteResourceId: Int?
    let niceId: String
    let name: String
    let accessDisplay: String
    let accessCopyValue: String
    let accessUrl: String?
    let enabled: Bool
    let mode: String
    /// Private resources only, and missing from older servers.
    let alias: String?
    /// "push" means SSH takes no user prefix. Missing from older servers.
    let pamMode: String?
    let labels: [LauncherLabel]
    let sites: [LauncherSiteInfo]

    var isPrivate: Bool { resourceType == "site" }

    /// The command that opens an SSH session to this resource, as the web launcher shows it:
    /// `pangolin ssh [user@]<alias or identifier>`. Nil unless it's an SSH resource.
    var sshCommand: String? {
        guard mode == "ssh" else { return nil }
        let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (alias?.isEmpty == false ? alias : nil) ?? niceId
        return "pangolin ssh " + (pamMode == "push" ? target : "user@\(target)")
    }

    /// Exit nodes route all traffic, so they have no address of their own.
    var isExitNode: Bool { mode == "gateway" }

    /// The address to show, or nil when there's none.
    var displayAddress: String? {
        if isExitNode { return "Routes all traffic" }
        return accessDisplay.isEmpty ? nil : accessDisplay
    }

    /// A web link to open in the browser. Other kinds of address are only copied.
    var browserURL: URL? {
        guard let accessUrl, let url = URL(string: accessUrl),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    /// Sites as listed in the details: online first, then by name.
    var sitesForDisplay: [LauncherSiteInfo] {
        sites.sorted { a, b in
            let aOnline = a.online == true
            let bOnline = b.online == true
            if aOnline != bOnline { return aOnline }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var onlineSiteCount: Int {
        sites.filter { $0.online == true }.count
    }

    /// "3 Sites · 2 Online", or "Sites" when there are none.
    var sitesSummary: String {
        guard !sites.isEmpty else { return "Sites" }
        let noun = sites.count == 1 ? "1 Site" : "\(sites.count) Sites"
        return "\(noun) · \(onlineSiteCount) Online"
    }

    /// This resource as an exit node to select, or nil if it isn't one. The org's exit node
    /// list (`available`) is what the picker connects with; the launcher's copy of the
    /// resource stands in only until that list has loaded.
    func exitNode(in available: [SiteResource]) -> SiteResource? {
        guard isExitNode, let siteResourceId else { return nil }
        return available.first(where: { $0.siteResourceId == siteResourceId })
            ?? SiteResource(
                siteResourceId: siteResourceId, niceId: niceId, name: name, mode: mode,
                enabled: enabled, siteIds: sites.map(\.siteId))
    }
}

struct LauncherPagination: Codable, Equatable {
    let total: Int
    let page: Int
    let pageSize: Int
}

struct ListLauncherResourcesResponse: Codable {
    let resources: [LauncherResource]
    let pagination: LauncherPagination
}
