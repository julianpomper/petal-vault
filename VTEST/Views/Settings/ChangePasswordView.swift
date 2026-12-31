import SwiftUI

struct ChangePasswordView: View {
    @ObservedObject var viewModel: ContentViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmation = ""
    @State private var message: String?

    private var ready: Bool {
        !oldPassword.isEmpty && oldPassword != newPassword
            && PasswordRequirements(newPassword, confirmation: confirmation).confirmed && !viewModel.isLoading
    }

    var body: some View {
        Form {
            Section("Current password") {
                SecureField("Current password", text: $oldPassword).textContentType(.password)
            }
            Section("New password") {
                SecureField("New password", text: $newPassword).textContentType(.newPassword)
                SecureField("Confirm password", text: $confirmation).textContentType(.newPassword)
                PasswordRequirementsView(password: newPassword, confirmation: confirmation)
                if oldPassword == newPassword && !newPassword.isEmpty {
                    Text("Choose a different password.", comment: "Password change requires a new value")
                }
            }
            Section {
                VaultAction(title: "Change Password", symbol: "key", busy: viewModel.isLoading) {
                    Task {
                        do {
                            try await viewModel.changePassword(old: oldPassword, new: newPassword)
                            dismiss()
                        } catch is CancellationError { }
                        catch { message = ContentViewModel.description(for: error) }
                    }
                }
                .disabled(!ready)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("Changing this password won’t affect existing backups or copies on other devices.", comment: "Clarify the scope of a local vault password change.")
            }
        }
        .privacySensitive()
        .navigationTitle("Change Password")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(viewModel.isLoading)
        .interactiveDismissDisabled(viewModel.isLoading)
        .disabled(viewModel.isLoading)
        .onChange(of: oldPassword) { AppSecurityManager.shared.recordActivity() }
        .onChange(of: newPassword) { AppSecurityManager.shared.recordActivity() }
        .onChange(of: confirmation) { AppSecurityManager.shared.recordActivity() }
        .alert("Couldn’t change password", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }
}
