import SwiftUI

/// Shown when the organization refuses this device because of its security settings: what it
/// doesn't meet, how to fix it, and a button to try again.
struct DevicePostureView: View {
    @ObservedObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss
    @State private var isConnecting = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(tunnelManager.failedPostureChecks) { check in
                        row(check)
                    }
                } header: {
                    Text(
                        "This device doesn’t meet your organization’s security requirements. Fix the following, then try again."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                    .padding(.bottom, 8)
                }

                Section {
                    Button(action: retry) {
                        HStack {
                            Text("Check Again and Connect")
                            if isConnecting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isConnecting)
                }
            }
            .navigationTitle("Can’t Connect Yet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // Emptied once connected, or when the next attempt fails for another reason.
        .onChange(of: tunnelManager.failedPostureChecks.isEmpty, initial: true) { _, isEmpty in
            if isEmpty { dismiss() }
        }
    }

    private func row(_ check: PostureCheck) -> some View {
        let isUnknown = check.status == "unknown"
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: isUnknown ? "questionmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(isUnknown ? Color.secondary : Color.red)
            VStack(alignment: .leading, spacing: 4) {
                Text(check.label)
                    .fontWeight(.medium)
                Text(check.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func retry() {
        isConnecting = true
        Task { @MainActor in
            await tunnelManager.connect()
            _ = await tunnelManager.waitUntilSettled()
            isConnecting = false
        }
    }
}
