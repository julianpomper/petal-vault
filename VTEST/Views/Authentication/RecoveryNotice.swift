import SwiftUI

struct RecoveryNotice: View {
    let heading: AccessibilityFocusState<SetupView.Page?>.Binding
    let proceed: (LossAcknowledgment) -> Void
    @State private var accepted = false

    var body: some View {
        VaultEntryLayout(stage: .recovery) {
            Text("No password recovery", comment: "Mandatory warning before vault creation.")
                .font(.largeTitle.bold()).fontDesign(.rounded)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(heading, equals: .recovery)
            VStack(alignment: .leading, spacing: 14) {
                Label {
                    Text("Your vault lives only on this device. Nothing is backed up automatically.", comment: "Vault copies stay local unless manually exported.")
                } icon: { Image(systemName: "icloud.slash").foregroundStyle(.indigo).frame(width: 22) }
                Label {
                    Text("We don’t have your password or encryption keys. We can’t reset your password or unlock your vault.", comment: "Support cannot recover access.")
                } icon: { Image(systemName: "key").foregroundStyle(.indigo).frame(width: 22) }
                Label {
                    Text("Keep your password somewhere safe. Make an encrypted backup and store its recovery key separately.", comment: "How to prepare a separate copy.")
                } icon: { Image(systemName: "externaldrive").foregroundStyle(.indigo).frame(width: 22) }
            }
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.primary.opacity(0.86))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $accepted) {
                Text("I understand that if I forget my password, I’ll permanently lose anything stored only in this vault.", comment: "Required acknowledgment of permanent data loss.")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .tint(.vaultAction)
            .padding(16)
            .background(.background, in: .rect(cornerRadius: 22))
            .sensoryFeedback(.selection, trigger: accepted)
            .accessibilityIdentifier("setup.acknowledgeLoss")
            SetupProgress(stage: .recovery)
            VaultAction(title: "Choose Password", symbol: "arrow.forward", busy: false) {
                guard let acknowledgment = LossAcknowledgment(accepted: accepted) else { return }
                proceed(acknowledgment)
            }
            .disabled(!accepted)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("setup.accept")
        }
    }
}
