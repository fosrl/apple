import AppKit
import SwiftUI

#if os(macOS)
/// Shown when the organization refuses this Mac because of its security settings: what it
/// doesn't meet, how to fix it, and a button to try again.
struct DevicePostureWindow: View {
    static let windowID = "device-posture"
    static let windowTitle = "Device Requirements"

    @ObservedObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss
    @State private var isConnecting = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 0) {
                Text("This Mac can’t connect yet")
                    .font(.headline)

                Text("It doesn’t meet your organization’s security requirements. Fix the following, then try again.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(tunnelManager.failedPostureChecks) { check in
                        row(check)
                    }
                }
                .padding(.top, 16)

                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Check Again and Connect", action: retry)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isConnecting)
                }
                .padding(.top, 20)
            }
        }
        .padding(20)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        // Emptied once connected, or when the next attempt fails for another reason. Also
        // covers macOS restoring the window at launch.
        .onChange(of: tunnelManager.failedPostureChecks.isEmpty, initial: true) { _, isEmpty in
            if isEmpty { dismiss() }
        }
        .onDisappear(perform: hideFromDockIfLast)
    }

    private func row(_ check: PostureCheck) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: check.status == "unknown" ? "questionmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(check.status == "unknown" ? Color.secondary : Color.red)
            VStack(alignment: .leading, spacing: 4) {
                Text(check.label)
                    .fontWeight(.medium)
                Text(check.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let url = Self.settingsURL(for: check.id) {
                    Button("Open System Settings") { NSWorkspace.shared.open(url) }
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func retry() {
        isConnecting = true
        Task { @MainActor in
            await tunnelManager.connect()
            _ = await tunnelManager.waitUntilSettled()
            isConnecting = false
        }
    }

    /// The System Settings pane that fixes a check. System Integrity Protection has none: it can
    /// only be changed from macOS Recovery.
    private static func settingsURL(for checkID: String) -> URL? {
        let pane: String
        switch checkID {
        case "osVersion", "autoUpdatesEnabled":
            pane = "com.apple.Software-Update-Settings.extension"
        case "diskEncrypted":
            pane = "com.apple.settings.PrivacySecurity.extension?FileVault"
        case "macosGatekeeperEnabled":
            pane = "com.apple.settings.PrivacySecurity.extension?Security"
        case "firewallEnabled", "macosFirewallStealthMode":
            pane = "com.apple.Network-Settings.extension?Firewall"
        case "biometricsEnabled":
            pane = "com.apple.Touch-ID-Settings.extension"
        default:
            return nil
        }
        return URL(string: "x-apple.systempreferences:\(pane)")
    }

    /// Opens the window in front. The app normally has no Dock icon and isn't active, so it has
    /// to become a regular app first.
    @MainActor
    static func open(with openWindow: OpenWindowAction) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: windowID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.title == windowTitle }?.makeKeyAndOrderFront(nil)
        }
    }

    /// Hides the app from the Dock again once no other app window is open.
    private func hideFromDockIfLast() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard !MenuBarLabel.hasVisibleAppWindow(), NSApp.activationPolicy() != .accessory
            else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
#endif
