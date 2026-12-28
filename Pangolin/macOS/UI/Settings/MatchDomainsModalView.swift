import SwiftUI
import AppKit

/// Edits the match domains (Match and Route Names): the names the DNS proxy resolves, each with
/// optional DNS servers of its own and whether to reach them through the tunnel. Other names go
/// to the system's DNS servers.
struct MatchDomainsModalView: View {
    @Binding var isPresented: Bool
    /// Saves the list; false if it couldn't be saved.
    let onSave: ([MatchDomain]) -> Bool
    @State private var drafts: [MatchDomainDraft]
    @State private var errorMessage: String?

    private static let rowHeight: CGFloat = 30
    private static let focusRingInset: CGFloat = 4

    init(initial: [MatchDomain], isPresented: Binding<Bool>, onSave: @escaping ([MatchDomain]) -> Bool) {
        self._isPresented = isPresented
        self.onSave = onSave
        self._drafts = State(initialValue: initial.map { MatchDomainDraft($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MatchDomain.settingTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Text(MatchDomain.editorDescription)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                RoutingNotes()

                if drafts.isEmpty {
                    Text("All names")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    ScrollView {
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                            GridRow {
                                Text("Name")
                                Text("DNS Servers")
                                Color.clear.frame(width: 1, height: 1)
                                Color.clear.frame(width: 1, height: 1)
                            }
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                            ForEach($drafts) { $draft in
                                GridRow {
                                    TextField("", text: $draft.domain)
                                        .textFieldStyle(.roundedBorder)
                                        .accessibilityLabel("Name")
                                    TextField("Upstream DNS servers", text: $draft.servers)
                                        .textFieldStyle(.roundedBorder)
                                    Toggle("Send Over Tunnel", isOn: $draft.sendOverTunnelShown)
                                        .toggleStyle(.checkbox)
                                        .fixedSize()
                                        .disabled(!draft.canSendOverTunnel)
                                    Button {
                                        let id = draft.id
                                        drafts.removeAll { $0.id == id }
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .foregroundStyle(.red)
                                            .imageScale(.large)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove \(draft.domain.isEmpty ? "name" : draft.domain)")
                                    .accessibilityLabel("Remove \(draft.domain.isEmpty ? "name" : draft.domain)")
                                }
                            }
                        }
                        .font(.system(size: 13))
                        // Room for the fields' focus rings, which the scroll view would
                        // otherwise clip. The negative padding below keeps the fields lined
                        // up with the text above.
                        .padding(Self.focusRingInset)
                    }
                    .frame(height: min(CGFloat(drafts.count + 1) * Self.rowHeight, 300) + Self.focusRingInset * 2)
                    .padding(-Self.focusRingInset)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .onChange(of: drafts) { errorMessage = nil }

            Divider()

            HStack(spacing: 12) {
                Button("Add Name") {
                    drafts.append(MatchDomainDraft())
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer()

                Button("Cancel") {
                    isPresented = false
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)

                Button("Done") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 700)
        .background(Color(NSColor.windowBackgroundColor))
        .cornerRadius(10)
        .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
    }

    private func save() {
        switch MatchDomainDraft.matchDomains(from: drafts) {
        case .success(let entries):
            if onSave(entries) {
                isPresented = false
            } else {
                errorMessage = "Failed to save settings. Please try again."
            }
        case .failure(let error):
            errorMessage = error.message
        }
    }
}

/// The notes on how lookups are routed, in a yellow box above the list.
private struct RoutingNotes: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(.yellow)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(MatchDomain.routingNotesTitle)
                    .fontWeight(.semibold)
                ForEach(MatchDomain.routingNotes, id: \.self) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("•")
                        Text(LocalizedStringKey(note))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.yellow.opacity(0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.yellow.opacity(0.6))
        )
    }
}
