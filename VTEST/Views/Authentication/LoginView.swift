import SwiftUI

struct LoginView: View {
    @ObservedObject var viewModel: ContentViewModel
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VaultEntryLayout(stage: .login) {
            VStack(spacing: 12) {
                Text("Vault locked", comment: "Heading on the vault password screen.")
                    .font(.largeTitle.bold())
                    .fontDesign(.rounded)
                    .accessibilityAddTraits(.isHeader)
                #if targetEnvironment(macCatalyst)
                Text("Enter your vault password, then use Touch ID to unlock.", comment: "Mac login instructions for the two required factors.")
                    .foregroundStyle(.primary.opacity(0.76))
                #else
                Text("Enter your password, then use Face ID or Touch ID to unlock.", comment: "Login instructions for the two required factors.")
                    .foregroundStyle(.primary.opacity(0.76))
                #endif
            }
            .multilineTextAlignment(.center)
            VaultPasswordField(prompt: LocalizedStringResource("Vault password", comment: "Login field for the existing vault password."), text: $password)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(submit)
                .disabled(viewModel.isLoading)
            VaultAction(title: LocalizedStringResource("Unlock Vault", comment: "Button to unlock the vault with password and biometrics."),
                        symbol: "lock.open.fill", busy: viewModel.isLoading, action: submit)
                .disabled(password.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("login.unlock")
            VStack(spacing: 4) {
                ResetVaultButton(viewModel: viewModel, forgotPassword: true)
                VaultHelpButton()
            }
            .disabled(viewModel.isLoading)
        }
        #if targetEnvironment(macCatalyst)
        .defaultFocus($focused, true)
        #endif
        .background { VaultEntryBackground() }
        .privacySensitive()
    }

    private func submit() {
        guard !password.isEmpty, !viewModel.isLoading else { return }
        focused = false
        let submitted = password
        password = ""
        Task { await viewModel.unlock(password: submitted) }
    }
}
