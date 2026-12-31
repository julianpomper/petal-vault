import LocalAuthentication
import SwiftUI

struct CreateVaultForm: View {
    @ObservedObject var viewModel: ContentViewModel
    let acknowledgment: LossAcknowledgment
    let heading: AccessibilityFocusState<SetupView.Page?>.Binding
    @State private var password = ""
    @State private var confirmation = ""
    @State private var preview: String?
    @State private var deadline: ContinuousClock.Instant?
    @State private var retryMessage: String?
    @State private var showingBiometrics = false
    @State private var biometry: LABiometryType = .none
    @FocusState private var field: Field?
    private enum Field { case password, confirmation }

    private var rules: PasswordRequirements {
        PasswordRequirements(password, confirmation: confirmation)
    }

    var body: some View {
        VaultEntryLayout(stage: .creation, keyProgress: rules.progress) {
            Text("Create a password", comment: "Title of the password step during first setup.")
                .font(.largeTitle.bold())
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(heading, equals: .password(acknowledgment))
            if let retryMessage {
                Text(retryMessage)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("setup.retry")
            }
            VStack(spacing: 12) {
                VaultPasswordField(prompt: LocalizedStringResource("New password", comment: "Label for the password used to create the vault."), text: $password, revealID: "setup.showPassword", preview: $preview)
                    .focused($field, equals: .password)
                    .submitLabel(.next)
                    .onSubmit { field = .confirmation }
                VaultPasswordField(prompt: LocalizedStringResource("Confirm password", comment: "Label for retyping the vault password."), text: $confirmation, revealID: "setup.showConfirmation", preview: $preview)
                    .focused($field, equals: .confirmation)
                    .submitLabel(.done)
                    .onSubmit { field = nil }
                PasswordRequirementsView(password: password, confirmation: confirmation)
                    .padding(.horizontal, 6)
            }
            Text("Use a long, unique password. If you forget it, you can’t unlock this vault.", comment: "Explain permanent loss of access before accepting a new password.")
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            SetupProgress(stage: .creation)
                .padding(.vertical, 4)
            VaultAction(title: LocalizedStringResource("Continue", comment: "Continue from password confirmation to biometric setup."),
                        symbol: "arrow.forward", busy: false) {
                guard rules.confirmed else { return }
                field = nil
                preview = nil
                deadline = .now + .seconds(60)
                showingBiometrics = true
            }
            .disabled(!rules.confirmed)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("setup.next")
            VaultHelpButton { preview = nil }
        }
        .disabled(viewModel.isLoading)
        .onChange(of: password) { draftEdited() }
        .onChange(of: confirmation) { draftEdited() }
        .onChange(of: field) { preview = nil }
        .task(id: deadline) { await expireDraft() }
        .task { biometry = await viewModel.supportedBiometry() }
        .navigationDestination(isPresented: $showingBiometrics) {
            BiometricSetupView(viewModel: viewModel, biometry: biometry, create: submit)
                .task(id: deadline) { await expireDraft() }
                .background { VaultEntryBackground() }
        }
        #if targetEnvironment(macCatalyst)
        .defaultFocus($field, .password)
        #endif
    }

    private func draftEdited() {
        preview = nil
        guard !password.isEmpty || !confirmation.isEmpty else {
            deadline = nil
            return
        }
        retryMessage = nil
        deadline = .now + .seconds(60)
    }

    // Before creation there is no unlocked session to run the idle timer.
    // Keep the same deadline across navigation, including a return via Back.
    private func expireDraft() async {
        guard let expiry = deadline else { return }
        do { try await Task.sleep(until: expiry, clock: .continuous) } catch { return }
        guard expiry == deadline else { return }
        clearDraft()
        returnToPassword()
    }

    private func returnToPassword(error: Error? = nil) {
        let message: String
        if let error, !(error is CancellationError) {
            message = ContentViewModel.description(for: error)
        } else {
            message = String(localized: "Setup didn’t finish. Enter your password again to continue.", comment: "Explain why the setup form was cleared after inactivity or cancelled verification.")
        }
        retryMessage = message
        showingBiometrics = false
        AccessibilityNotification.Announcement(message).post()
    }

    private func clearDraft() {
        preview = nil
        password = ""
        confirmation = ""
        deadline = nil
    }

    private func submit() {
        guard rules.confirmed, !viewModel.isLoading else { return }
        guard let deadline, deadline > .now else { return }
        let submitted = password
        clearDraft()
        Task {
            do { try await viewModel.createVault(password: submitted, acknowledgment: acknowledgment) }
            catch { returnToPassword(error: error) }
        }
    }
}

private struct BiometricSetupView: View {
    @ObservedObject var viewModel: ContentViewModel
    let biometry: LABiometryType
    let create: () -> Void

    private var symbol: String {
        switch biometry {
        case .faceID: "faceid"
        case .touchID: "touchid"
        default: "person.badge.key"
        }
    }

    private var title: Text {
        switch biometry {
        case .faceID: Text("Use Face ID", comment: "Title before requiring Face ID for a new vault.")
        case .touchID: Text("Use Touch ID", comment: "Title before requiring Touch ID for a new vault.")
        default: Text("Verify your identity", comment: "Setup title when the biometric sensor type is unknown.")
        }
    }

    var body: some View {
        VaultEntryLayout(stage: .biometrics, biometricSymbol: symbol) {
            VStack(spacing: 14) {
                title.font(.largeTitle.bold())
                    .fontDesign(.rounded)
                    .accessibilityAddTraits(.isHeader)
                Text("You’ll need your password and a biometric check to unlock. You’ll verify again each time you open a photo or video.", comment: "Explain mandatory biometric checks before asking for access.")
                    .font(.title3)
                    .foregroundStyle(.primary.opacity(0.76))
                warning.font(.subheadline)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            SetupProgress(stage: .biometrics)
            VaultAction(title: LocalizedStringResource("Create Vault", comment: "Button to create a new vault with biometric authentication."),
                        symbol: symbol, busy: viewModel.isLoading, action: create)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("setup.create")
        }
        .navigationBarBackButtonHidden(viewModel.isLoading)
    }

    private var warning: Text {
        #if targetEnvironment(macCatalyst)
        Text("Backups are manual. There’s no password recovery. Losing this Mac, changing enrolled fingerprints or removing your login password can lock you out permanently.", comment: "Mac setup warning about irreversible loss of access.")
        #else
        Text("Backups are manual. There’s no password recovery. Losing this device, changing enrolled biometrics or removing your passcode can lock you out permanently.", comment: "Setup warning about irreversible loss of access, shown before creating a vault.")
        #endif
    }
}

struct VaultReadyView: View {
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VaultEntryLayout(stage: .ready) {
            VStack(spacing: 14) {
                Text("Your vault is ready", comment: "Success heading after vault creation and authentication.")
                    .font(.largeTitle.bold())
                    .fontDesign(.rounded)
                    .accessibilityAddTraits(.isHeader)
                Text("Import a photo or video, or capture something new in your vault.", comment: "Suggest a first action after creating the vault.")
                    .font(.title3)
                    .foregroundStyle(.primary.opacity(0.76))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            SetupProgress(stage: .ready)
            VaultAction(title: LocalizedStringResource("Open My Vault", comment: "Continue to the library in the newly authenticated session."),
                        symbol: "lock.open.fill", busy: false) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { open() }
            }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("setup.open")
        }
        .background { VaultEntryBackground() }
    }
}
