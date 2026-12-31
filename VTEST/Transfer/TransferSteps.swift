import SwiftUI

struct TransferSelection: View {
    @ObservedObject var flow: VaultTransfer
    private var limit: Int { TransferManifest.maximumCount }

    var body: some View {
        List(selection: $flow.selected) {
            Section {
                ForEach(flow.files) { file in
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.title).font(.headline)
                            Text(file.creationDate, format: .dateTime.day().month().year().hour().minute().second())
                            Text(Int64(file.bytes), format: .byteCount(style: .file))
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } icon: {
                        Image(systemName: file.fileType == .image ? "photo.fill" : "video.fill")
                            .foregroundStyle(file.fileType == .image ? Color.accentColor : .pink)
                    }
                    .accessibilityElement(children: .combine)
                    .tag(file.id)
                }
            } header: {
                HStack {
                    Text("Choose items", comment: "Select the source files.")
                    Spacer()
                    if flow.files.count <= limit && flow.selected.count != flow.files.count {
                        Button("Select All") { flow.selected = Set(flow.files.map(\.id)) }
                    } else if !flow.selected.isEmpty {
                        Button("Clear Selection") { flow.selected.removeAll() }
                    }
                }
                .frame(minHeight: 44)
            } footer: {
                if flow.files.count > limit {
                    Text("Choose up to 5,000 items at a time.", comment: "Transfer item count limit.")
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .onChange(of: flow.selected) { flow.keepActive() }
        .safeAreaInset(edge: .bottom) {
            VStack {
                Text("Selected: \(flow.selected.count)", comment: "Selected file count.")
                    .monospacedDigit().contentTransition(.numericText())
                VaultAction(title: "Continue", symbol: "arrow.forward", busy: false, action: flow.selectNext)
                    .disabled(flow.selected.isEmpty || flow.selected.count > limit)
            }
            .padding().background(.bar)
        }
    }
}

struct TransferSecretForm: View {
    @ObservedObject var flow: VaultTransfer
    @State private var input = ""
    @State private var mismatch = false
    private var password: Bool { flow.phase == .authenticate }
    private var confirming: Bool { flow.phase == .confirmKey }
    private var digits: Int { input.utf8.prefix(257).filter { $0.isHex }.count }
    private var ready: Bool { password ? !input.isEmpty : (try? BackupRecoveryKey(parsing: input)) != nil }

    var body: some View {
        SetupKeyIllustration(progress: 4, illuminatedPetals: password ? nil : digits / 8).frame(height: 106)
        Group {
            if password {
                Text("Confirm your vault password", comment: "Prompt for the current vault password.")
            } else if confirming {
                Text("Check your saved key", comment: "Verify the backup key before creating a backup.")
            } else {
                Text("Enter your recovery key", comment: "Unlock a backup.")
            }
        }
        .font(.title2.bold()).fontDesign(.rounded).multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)
        if flow.resumingBackup && !password {
            Text("Paste the key you saved to resume your backup. You’ll confirm your vault password again before exporting.", comment: "After the user switches to a password manager.")
                .multilineTextAlignment(.center)
        } else if password {
            Text("You’ll also confirm with biometrics.", comment: "Explain the second authorization step.")
        } else {
            Text("Enter all 64 characters (0–9 and A–F). Spaces and hyphens are optional.", comment: "Recovery key entry instructions.")
                .multilineTextAlignment(.center)
        }
        VStack(spacing: 10) {
            SecureField(text: $input) {
                if password { Text("Vault password", comment: "Local password field.") }
                else { Text("Recovery key", comment: "Private file key field.") }
            }
            .textContentType(password ? .password : .oneTimeCode)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .keyboardType(password ? .default : .asciiCapable)
            .padding().background(.background, in: .rect(cornerRadius: 16))
            .submitLabel(.continue)
            .onSubmit(submit)
            .onChange(of: input) { _, value in
                if !value.isEmpty { mismatch = false }
                flow.keepActive()
            }
            .onDisappear { input = "" }
            if !password {
                Text("Characters: \(digits) / 64", comment: "Number of recovery key digits entered.")
                    .monospacedDigit().font(.footnote)
                PasteButton(payloadType: String.self) { values in
                    guard let text = values.first, text.utf8.count <= 256 else { return }
                    input = text
                }
                .controlSize(.large)
                if mismatch {
                    Text("This key doesn’t match. Check the saved key and try again.", comment: "Incorrect key transcription.")
                        .foregroundStyle(.red)
                }
            }
        }
        VaultAction(title: "Continue", symbol: "arrow.forward", busy: false, action: submit)
            .disabled(!ready)
    }

    private func submit() {
        guard ready else { return }
        let value = input
        input = ""
        if password { flow.authenticate(value) }
        else if confirming { mismatch = !flow.confirmRecoveryKey(value) }
        else { flow.verify(value) }
    }
}

private extension UInt8 {
    var isHex: Bool { (48...57).contains(self) || (65...70).contains(self) || (97...102).contains(self) }
}

struct TransferSummary: View {
    let plan: TransferManifest

    var body: some View {
        VStack(spacing: 12) {
            LabeledContent("Photos", value: plan.items.filter { $0.type == .image }.count, format: .number)
            LabeledContent("Videos", value: plan.items.filter { $0.type == .video }.count, format: .number)
            Divider()
            LabeledContent("Total", value: plan.total, format: .byteCount(style: .file))
        }
        .padding(20).background(.background, in: .rect(cornerRadius: 22))
    }
}

struct TransferProgressView: View {
    @ObservedObject var flow: VaultTransfer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0
    @State private var sealed = false
    @State private var landing = ContinuousClock.now
    private struct Flight: Equatable { let progress: Double; let finished: Bool }
    private var finished: Bool { flow.phase == .finished }

    var body: some View {
        if flow.phase == .verifying {
            SetupKeyIllustration(progress: 0, illuminatedPetals: Int(flow.progress * 8)).frame(height: 110)
        } else {
            PetalJourney(action: flow.action, progress: reduceMotion ? flow.progress : shown, sealed: sealed)
                .task(id: Flight(progress: flow.progress, finished: finished)) {
                    let value = flow.progress
                    let seconds = value - shown > 0.5 ? 1.65 : 0.23
                    if shown != value {
                        landing = .now.advanced(by: .seconds(seconds))
                        withAnimation(reduceMotion ? nil : .smooth(duration: seconds)) { shown = value }
                    }
                    guard finished else { return }
                    if !reduceMotion {
                        do { try await Task.sleep(until: landing, clock: .continuous) }
                        catch { return }
                    }
                    sealed = true
                }
                .sensoryFeedback(.success, trigger: sealed)
        }
        title.font(.title.bold()).fontDesign(.rounded).multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
        if finished, let plan = flow.manifest {
            TransferReceipt(flow: flow, count: plan.items.count)
        } else if flow.phase == .save {
            Text("Choose where to save the encrypted backup. Keep the key in a different place.", comment: "Archive ready to export.")
                .multilineTextAlignment(.center)
        } else {
            VStack(spacing: 12) {
                HStack {
                    if let plan = flow.manifest, flow.position > 0 {
                        Text("Item \(flow.position) of \(plan.items.count)", comment: "Copy progress.")
                    }
                    Spacer(minLength: 4)
                    Text(flow.progress, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .font(.title2.bold()).fontDesign(.rounded).foregroundStyle(Color.vaultAction)
                        .monospacedDigit()
                }
                ProgressView(value: flow.progress).tint(.vaultAction).accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var title: Text {
        if finished {
            return flow.action == .backup
                ? Text("Backup saved", comment: "Document picker confirmed the save.")
                : Text("Transfer complete", comment: "Transfer receipt is available.")
        }
        if flow.phase == .save { return Text("Ready to save", comment: "Awaiting export destination.") }
        if flow.phase == .verifying { return Text("Checking backup…", comment: "Authenticating all archive records.") }
        if flow.action == .backup { return Text("Encrypting backup…", comment: "Writing an encrypted archive.") }
        if flow.action == .restore { return Text("Restoring items…", comment: "Importing verified media.") }
        return Text("Copying between vaults…", comment: "Active nearby transfer.")
    }
}

struct TransferReceipt: View {
    @ObservedObject var flow: VaultTransfer
    let count: Int

    var body: some View {
        VStack(spacing: 12) {
            LabeledContent("Copied", value: flow.copied, format: .number)
            if flow.skipped > 0 { LabeledContent("Already in vault", value: flow.skipped, format: .number) }
            if flow.unconfirmed > 0 { LabeledContent("Unconfirmed", value: flow.unconfirmed, format: .number) }
            let remaining = count - flow.copied - flow.skipped - flow.unconfirmed
            if remaining > 0 { LabeledContent("Not copied", value: remaining, format: .number) }
        }
        .padding(20).background(.background, in: .rect(cornerRadius: 22))
        if flow.skipped > 0 {
            Text("Skipped items matched existing IDs. Open the existing copies to check them.", comment: "Duplicate IDs do not verify existing media.")
                .multilineTextAlignment(.center)
        }
        if flow.unconfirmed > 0 {
            Text("Check the other device for the unconfirmed item before trying again.", comment: "A peer disconnected before its receipt arrived.")
                .multilineTextAlignment(.center)
        }
        if flow.copied > 0 {
            Text("Your originals are unchanged. Check the copies before erasing anything.", comment: "Verify copies independently.")
                .multilineTextAlignment(.center)
        }
    }
}
