import SwiftUI

extension Color {
    /// Keep a white label legible on prominent glass in both appearances.
    static let vaultAction = Color(red: 0.23, green: 0.28, blue: 0.75)
}

struct VaultMark: View {
    var body: some View {
        Image(.vaultMark)
            .resizable()
            .scaledToFit()
            .frame(width: 92, height: 92)
            .shadow(color: .black.opacity(0.09), radius: 12, y: 6)
            .accessibilityHidden(true)
    }
}

struct AccessLayout<Content: View>: View {
    let title: LocalizedStringResource
    let subtitle: LocalizedStringResource
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VaultMark()
                VStack(spacing: 8) {
                    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(subtitle).foregroundStyle(.primary.opacity(0.76))
                }
                .multilineTextAlignment(.center)
                content
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .background { VaultEntryBackground() }
        .privacySensitive()
    }
}

struct VaultPasswordField: View {
    let prompt: LocalizedStringResource
    @Binding var text: String
    var revealID: String?
    var preview: Binding<String?> = .constant(nil)
    private var revealed: Bool { revealID != nil && preview.wrappedValue == revealID }
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(prompt)
                .font(.subheadline.weight(.medium))
                .padding(.leading, 5)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Image(systemName: "key").foregroundStyle(.secondary).accessibilityHidden(true)
                SecureField(text: $text, prompt: Text(verbatim: "")) {
                    Text(prompt)
                }
                .textContentType(revealID != nil ? .newPassword : .password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 44)
                if let revealID {
                    Button { preview.wrappedValue = revealed ? nil : revealID } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(revealed
                        ? Text("Hide password", comment: "Stop showing the password preview.")
                        : Text("Show password", comment: "Temporarily reveal the password for visual verification."))
                    .accessibilityHint(Text(prompt))
                    .accessibilityIdentifier(revealID)
                    .disabled(text.isEmpty)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, revealID == nil ? 16 : 4)
            .frame(minHeight: 52)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            if revealed && scenePhase == .active {
                // Input always stays in SecureField, even during a visual check.
                Text(verbatim: text)
                    .font(.body.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                    .privacySensitive()
                    .accessibilityHidden(true)
                    .padding(.horizontal, 12)
                    .task {
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                        if revealed { preview.wrappedValue = nil }
                    }
            }
        }
        .onChange(of: scenePhase) { preview.wrappedValue = nil }
        .onDisappear { preview.wrappedValue = nil }
    }
}

struct VaultAction: View {
    let title: LocalizedStringResource
    let symbol: String
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if busy { ProgressView().progressViewStyle(PetalProgressStyle(size: 25, monochrome: true)) }
                else { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title).font(.headline)
            }.frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.glassProminent)
        .tint(.vaultAction)
        .controlSize(.large)
        .disabled(busy)
    }
}

struct ResetVaultButton: View {
    @ObservedObject var viewModel: ContentViewModel
    var forgotPassword = false
    @State private var warning = false
    @State private var confirmation = false

    var body: some View {
        Button(role: forgotPassword ? nil : .destructive) {
            warning = true
        } label: {
            if forgotPassword {
                Text("Forgot password?", comment: "Login link explaining reset options").frame(minHeight: 44)
            } else {
                Label("Erase Vault", systemImage: "trash").frame(minHeight: 44)
            }
        }
        .disabled(viewModel.isLoading)
        .alert("Erase this vault?", isPresented: $warning) {
            Button("Cancel", role: .cancel) {}
            Button("Continue", role: .destructive) { confirmation = true }
        } message: {
            Text("You can’t recover a forgotten password. Erasing removes all items and keys in this vault. Originals, backups and copies on other devices remain.", comment: "First warning before irreversible reset")
        }
        .alert("Permanently erase everything?", isPresented: $confirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Erase Vault", role: .destructive) {
                Task { await viewModel.resetEverything() }
            }
        } message: {
            Text("After you verify your identity, the vault will be erased. This can’t be undone.", comment: "Final confirmation before device owner authentication")
        }
    }
}
