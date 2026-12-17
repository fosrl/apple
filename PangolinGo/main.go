package main

/*
#include <stdint.h>
#include <stdlib.h>
*/
import (
	"C"
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"syscall"

	olmdns "github.com/fosrl/olm/dns"
	dnsOverride "github.com/fosrl/olm/dns/override"
	olmpkg "github.com/fosrl/olm/olm"
)
import "time"

// InitOlmConfig represents the JSON configuration for initOlm
type InitOlmConfig struct {
	EnableAPI  bool   `json:"enableAPI"`
	SocketPath string `json:"socketPath"`
	LogLevel   string `json:"logLevel"`
	Version    string `json:"version"`
	Agent      string `json:"agent"`
}

// StartTunnelConfig represents the JSON configuration for startTunnel
type StartTunnelConfig struct {
	Endpoint            string   `json:"endpoint"`
	ID                  string   `json:"id"`
	Secret              string   `json:"secret"`
	MTU                 int      `json:"mtu"`
	DNS                 string   `json:"dns"`
	Holepunch           bool     `json:"holepunch"`
	PingIntervalSeconds int      `json:"pingIntervalSeconds"`
	PingTimeoutSeconds  int      `json:"pingTimeoutSeconds"`
	UserToken           string   `json:"userToken"`
	OrgID               string   `json:"orgId"`
	UpstreamDNS         []string `json:"upstreamDNS"`
	// MatchDomains entries are pattern strings or objects (see olm's dns.MatchDomain).
	MatchDomains            []olmdns.MatchDomain `json:"matchDomains"`
	OverrideDNS             bool                 `json:"overrideDNS"`
	TunnelDNS               bool                 `json:"tunnelDNS"`
	ExitNodeTakesPrecedence bool                 `json:"exitNodeTakesPrecedence"`
	Fingerprint             map[string]any       `json:"fingerprint"`
	Postures                map[string]any       `json:"postures"`

	// GatewaySiteResourceID/GatewaySiteIDs, when set, establish the exit node (gateway) as the
	// tunnel comes up. The resource ID is what olm uses to apply later server-pushed changes
	// to that resource only.
	GatewaySiteResourceID int   `json:"gatewaySiteResourceId"`
	GatewaySiteIDs        []int `json:"gatewaySiteIds"`
}

var (
	tunnelRunning bool
	tunnelMutex   sync.Mutex
	olm           *olmpkg.Olm
	olmContext    context.Context

	// tunnelGeneration increases on every start and restart, so the goroutine
	// of a tunnel that was replaced does not mark the new one as stopped.
	tunnelGeneration uint64

	// hostTunFD is the utun descriptor the network extension owns for its
	// whole lifetime. olm always gets a dup of it, because olm closes its
	// descriptor when the tunnel stops; keeping the original lets a restart
	// hand olm a fresh dup of the same interface. 0 when there is none.
	hostTunFD int
)

// olmVersionOverride is the version of the github.com/fosrl/olm module this
// library was built against (with any "v" prefix stripped), set via -ldflags
// from go.mod (see Makefile). It's passed to olm as OlmConfig.OlmVersion so
// the server sees the olm version separately from the app's Version. If it
// wasn't set, olm falls back to reading its module version from build info.
var olmVersionOverride string

//export initOlm
func initOlm(configJSON *C.char) *C.char {
	appLogger.Debug("Initializing with config")

	// Parse JSON configuration
	configStr := C.GoString(configJSON)
	var config InitOlmConfig
	if err := json.Unmarshal([]byte(configStr), &config); err != nil {
		appLogger.Error("Failed to parse init config JSON: %v", err)
		return C.CString(fmt.Sprintf("Error: Failed to parse config JSON: %v", err))
	}

	// Initialize OLM logger with current log level
	InitOLMLogger()

	// Create context for OLM
	olmContext = context.Background()

	// Create OLM GlobalConfig with values from Swift
	olmConfig := olmpkg.OlmConfig{
		LogLevel:   GetLogLevelString(),
		EnableAPI:  config.EnableAPI,
		SocketPath: config.SocketPath,
		Version:    config.Version,
		Agent:      config.Agent,
		OlmVersion: olmVersionOverride,
		// The system extension can't ask the user to approve adding the
		// block page CA to the trust store; the app does that (see
		// BlockPageTrustManager) and tells olm to check again.
		BlockPageTrustByHost: true,
		OnRestart:            restartTunnel,
	}

	// Initialize OLM with context and GlobalConfig
	o, err := olmpkg.Init(olmContext, olmConfig)
	if err != nil {
		return C.CString(fmt.Sprintf("Error: Failed to initialize olm: %v", err))
	}
	olm = o

	// Best-effort sweep of any stale DNS override left behind by a previous
	// unclean shutdown (e.g. a crashed/killed extension process from before
	// this binary skipped installing its own scutil override). No-op if
	// nothing is stuck.
	if err := dnsOverride.CleanupStaleState(""); err != nil {
		appLogger.Warn("Stale DNS cleanup failed (continuing): %v", err)
	}

	appLogger.Debug("Init completed successfully")
	return C.CString("Init completed successfully")
}

// sweepStaleDNS removes any leftover DNS override state (e.g. a scutil key
// from a previous version of this app, or a crashed session) without
// requiring a full tunnel connect/disconnect cycle. Safe to call at any time,
// including while a tunnel is connected - see NativeDNSManaged in
// startTunnel, which means this process no longer installs its own override
// for a running tunnel to disturb. Called from Swift's wake() (see
// PacketTunnelProvider.swift) since that's a hook the OS reliably invokes
// after every sleep - the exact trigger reported for this class of bug - and
// this process (unlike the containing app) still holds the privileges needed
// to touch the scutil state store.
//
//export sweepStaleDNS
func sweepStaleDNS() *C.char {
	if err := dnsOverride.CleanupStaleState(""); err != nil {
		return C.CString(fmt.Sprintf("Error: %v", err))
	}
	return C.CString("DNS sweep completed")
}

//export startTunnel
func startTunnel(fd C.int, configJSON *C.char) *C.char {
	if olm == nil {
		return C.CString("Error: olm has not been initialized yet!")
	}

	appLogger.Debug("Starting tunnel")

	tunnelMutex.Lock()
	defer tunnelMutex.Unlock()

	// Check if tunnel is already running
	if tunnelRunning {
		appLogger.Warn("Tunnel is already running")
		return C.CString("Error: Tunnel already running")
	}

	// Parse JSON configuration
	configStr := C.GoString(configJSON)
	var config StartTunnelConfig
	if err := json.Unmarshal([]byte(configStr), &config); err != nil {
		appLogger.Error("Failed to parse tunnel config JSON: %v", err)
		return C.CString(fmt.Sprintf("Error: Failed to parse config JSON: %v", err))
	}

	// fd is 0 when Swift could not discover the utun descriptor; olm then
	// gets 0 as before and a restart is not possible.
	closeHostTunFD()
	olmFD := 0
	if fd > 0 {
		dup, err := syscall.Dup(int(fd))
		if err != nil {
			appLogger.Error("Failed to duplicate tunnel file descriptor %d: %v", int(fd), err)
			return C.CString(fmt.Sprintf("Error: Failed to duplicate tunnel file descriptor: %v", err))
		}
		hostTunFD = int(fd)
		olmFD = dup
	}

	// Create OLM Config with tunnel parameters
	tunnelConfig := olmpkg.TunnelConfig{
		Endpoint:                          config.Endpoint,
		ID:                                config.ID,
		Secret:                            config.Secret,
		MTU:                               config.MTU,
		Holepunch:                         config.Holepunch,
		PingIntervalDuration:              time.Duration(config.PingIntervalSeconds) * time.Second,
		PingTimeoutDuration:               time.Duration(config.PingTimeoutSeconds) * time.Second,
		FileDescriptorTun:                 uint32(olmFD),
		UserToken:                         config.UserToken,
		OverrideDNS:                       config.OverrideDNS,
		TunnelDNS:                         config.TunnelDNS,
		DisableRoutesAndAliasesOnExitNode: config.ExitNodeTakesPrecedence,
		// This binary is always the macOS/iOS app embed (never the CLI), which
		// applies DNS override natively via NEDNSSettings (see TunnelAdapter.swift).
		NativeDNSManaged:   true,
		UpstreamDNS:        config.UpstreamDNS,
		MatchDomains:       config.MatchDomains,
		OrgID:              config.OrgID,
		InitialFingerprint: config.Fingerprint,
		InitialPostures:    config.Postures,

		GatewaySiteResourceId: config.GatewaySiteResourceID,
		GatewaySiteIds:        config.GatewaySiteIDs,
	}

	// print the config for debugging
	appLogger.Debug("Tunnel config: %+v", tunnelConfig)

	_ = olm.StartApi()

	// Start OLM tunnel with config
	appLogger.Info("Starting OLM tunnel...")
	tunnelRunning = true
	runTunnelLocked(tunnelConfig)

	appLogger.Debug("Start tunnel completed successfully")
	return C.CString("Tunnel started")
}

// runTunnelLocked starts olm's tunnel on its own goroutine as a new
// generation. Must be called with tunnelMutex held.
func runTunnelLocked(config olmpkg.TunnelConfig) {
	tunnelGeneration++
	generation := tunnelGeneration
	go func() {
		olm.StartTunnel(config)
		appLogger.Info("OLM tunnel stopped")

		// Update tunnel state when OLM stops, unless it was replaced by a
		// restart in the meantime.
		tunnelMutex.Lock()
		if tunnelGeneration == generation {
			tunnelRunning = false
		}
		tunnelMutex.Unlock()
	}()
}

// restartTunnel is olm's OnRestart hook, called when the server asks the
// client to restart its connection. The network extension keeps running and
// keeps its utun interface; olm is stopped and started again on a fresh dup
// of the same descriptor. Network settings are cleared by the stop and
// re-applied by the extension's settings poller once olm registers again.
func restartTunnel() {
	tunnelMutex.Lock()
	defer tunnelMutex.Unlock()

	if !tunnelRunning {
		appLogger.Info("Ignoring restart request: tunnel is not running")
		return
	}
	if hostTunFD <= 0 {
		appLogger.Warn("Ignoring restart request: no tunnel file descriptor to restart on")
		return
	}

	appLogger.Info("Restarting tunnel at the server's request")

	// Read before stopping: StopTunnel clears the gateway status it uses.
	config := olm.RestartTunnelConfig(0)

	if err := olm.StopTunnel(); err != nil {
		appLogger.Error("Failed to stop tunnel for restart: %v", err)
	}

	dup, err := syscall.Dup(hostTunFD)
	if err != nil {
		appLogger.Error("Failed to duplicate tunnel file descriptor for restart: %v", err)
		tunnelRunning = false
		return
	}
	config.FileDescriptorTun = uint32(dup)

	runTunnelLocked(config)
}

// closeHostTunFD closes the extension's original utun descriptor once olm no
// longer needs it, matching what happened before olm was given a dup (olm
// closed the original when the tunnel stopped). Must be called with
// tunnelMutex held.
func closeHostTunFD() {
	if hostTunFD > 0 {
		_ = syscall.Close(hostTunFD)
		hostTunFD = 0
	}
}

//export stopTunnel
func stopTunnel() *C.char {
	appLogger.Debug("Stopping tunnel")

	tunnelMutex.Lock()
	defer tunnelMutex.Unlock()

	// Check if tunnel is not running
	if !tunnelRunning {
		closeHostTunFD()
		appLogger.Warn("Tunnel is not running")
		return C.CString("Error: Tunnel not running")
	}

	// Stop OLM tunnel
	_ = olm.StopTunnel()
	_ = olm.StopApi()
	closeHostTunFD()

	tunnelRunning = false
	appLogger.Debug("Tunnel stopped successfully")
	return C.CString("Tunnel stopped")
}

// getNetworkSettingsVersion returns the current network settings version number
//
//export getNetworkSettingsVersion
func getNetworkSettingsVersion() C.long {
	tunnelMutex.Lock()
	running := tunnelRunning
	tunnelMutex.Unlock()

	if !running {
		return C.long(0)
	}

	incrementor := olmpkg.GetNetworkSettingsIncrementor()
	return C.long(incrementor)
}

// getNetworkSettings returns the current network settings as a JSON string
//
//export getNetworkSettings
func getNetworkSettings() *C.char {
	tunnelMutex.Lock()
	running := tunnelRunning
	tunnelMutex.Unlock()

	if !running {
		return C.CString("{}")
	}

	settingsJSON, err := olmpkg.GetNetworkSettingsJSON()
	if err != nil {
		appLogger.Error("Failed to get network settings JSON: %v", err)
		return C.CString("{}")
	}

	return C.CString(settingsJSON)
}

//export setPowerMode
func setPowerMode(mode *C.char) *C.char {
	appLogger.Debug("Setting power mode")

	tunnelMutex.Lock()
	running := tunnelRunning
	tunnelMutex.Unlock()

	if !running {
		appLogger.Warn("Tunnel is not running")
		return C.CString("Error: Tunnel not running")
	}

	modeStr := C.GoString(mode)
	if err := olm.SetPowerMode(modeStr); err != nil {
		appLogger.Error("Failed to set power mode: %v", err)
		return C.CString(fmt.Sprintf("Error: %v", err))
	}
	appLogger.Info("Power mode set to: %s", modeStr)
	return C.CString(fmt.Sprintf("Power mode set to: %s", modeStr))
}

// pokeConnection sends an immediate ping over the control websocket instead
// of waiting for the next scheduled interval, so a live connection confirms
// itself in one round trip and a dead one starts reconnecting right away.
// Intended to be called from a "device woke up" hook (macOS, where sleep no
// longer tears the websocket down via power mode - see setPowerMode's
// iOS-only use in PacketTunnelProvider.swift - so recovery needs a nudge
// tied to a real signal rather than a fixed timer).
//
//export pokeConnection
func pokeConnection() *C.char {
	tunnelMutex.Lock()
	running := tunnelRunning
	tunnelMutex.Unlock()

	if !running {
		appLogger.Warn("Tunnel is not running")
		return C.CString("Error: Tunnel not running")
	}

	olm.PokeConnection()
	return C.CString("Poked connection")
}

//export rebindSocket
func rebindSocket() *C.char {
	appLogger.Debug("Rebinding socket")

	tunnelMutex.Lock()
	running := tunnelRunning
	tunnelMutex.Unlock()

	if !running {
		appLogger.Warn("Tunnel is not running")
		return C.CString("Error: Tunnel not running")
	}

	err := olm.RebindSocket()
	if err != nil {
		appLogger.Error("Failed to rebind socket: %v", err)
		return C.CString(fmt.Sprintf("Error: %v", err))
	}

	appLogger.Info("Socket rebound successfully")
	return C.CString("Socket rebound successfully")
}

// setSystemDNS reports DNS servers observed by the app/extension (via
// SCDynamicStore on iOS), since olm cannot read the OS's DNS configuration
// itself on this platform. serversJSON is a JSON array of "host:port"
// strings, e.g. ["192.168.1.1:53"].
//
//export setSystemDNS
func setSystemDNS(serversJSON *C.char) *C.char {
	if olm == nil {
		return C.CString("Error: olm has not been initialized yet!")
	}

	var servers []string
	if err := json.Unmarshal([]byte(C.GoString(serversJSON)), &servers); err != nil {
		appLogger.Error("Failed to parse system DNS JSON: %v", err)
		return C.CString(fmt.Sprintf("Error: Failed to parse system DNS JSON: %v", err))
	}

	olm.SetSystemDNS(servers)
	return C.CString("System DNS updated")
}

// setNAT64Address reports what the OS's getaddrinfo synthesized for
// 192.0.0.170 on the current network ("" when nothing was synthesized), from
// which olm derives the network's NAT64 prefix. Go's sockets never get the
// OS's own NAT64 synthesis, so without this every IPv4 destination is
// unreachable on an IPv6-only network. Safe to call before initOlm.
//
//export setNAT64Address
func setNAT64Address(address *C.char) *C.char {
	olmpkg.SetNAT64Address(C.GoString(address))
	return C.CString("NAT64 address updated")
}

// We need an entry point; it's ok for this to be empty
func main() {}
