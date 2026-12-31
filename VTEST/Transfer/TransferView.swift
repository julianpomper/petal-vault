import SwiftUI

extension VaultTransfer.Action {
    var name: LocalizedStringResource {
        switch self {
        case .send: LocalizedStringResource("Send Nearby", comment: "Choose the source of a nearby copy.")
        case .receive: LocalizedStringResource("Receive Nearby", comment: "Choose the destination of a nearby copy.")
        case .backup: LocalizedStringResource("Create Backup", comment: "Start an encrypted file backup.")
        case .restore: LocalizedStringResource("Restore Backup", comment: "Add items from an encrypted backup.")
        }
    }

    var symbol: String {
        switch self {
        case .send: "paperplane.fill"
        case .receive: "tray.and.arrow.down.fill"
        case .backup: "archivebox.fill"
        case .restore: "arrow.counterclockwise.circle.fill"
        }
    }

    var detail: Text {
        switch self {
        case .send: Text("Copy selected items to another vault.", comment: "Explain nearby sending.")
        case .receive: Text("Pair with a device you control.", comment: "Explain nearby receiving.")
        case .backup: Text("Save an encrypted file with a separate key.", comment: "Describe manual backup.")
        case .restore: Text("Open a backup with its recovery key.", comment: "Describe restore.")
        }
    }
}

struct TransferView: View {
    @ObservedObject var flow: VaultTransfer
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var stopRequested = false
    @State private var renewals = 0
    @State private var copies = 0
    @AccessibilityFocusState private var focus: VaultTransfer.Phase?

    private var done: Bool { flow.phase == .finished || flow.phase == .stopped }
    private var canGoBack: Bool { !flow.resumingBackup && [.selection, .authenticate, .confirmKey, .scan].contains(flow.phase) }
    private var inProgress: Bool { [.copying, .verifying, .waiting, .save].contains(flow.phase) }

    var body: some View {
        NavigationStack {
            Group {
                if flow.phase == .selection {
                    TransferSelection(flow: flow)
                } else {
                    ScrollView {
                        VStack(spacing: 20) { content }
                            .frame(maxWidth: 480)
                            .padding(22)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center, for: .alignment)
                    .id([.copying, .save, .finished].contains(flow.phase) ? .copying : flow.phase)
                    .transition(reduceMotion || sensitive ? .identity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .animation(reduceMotion || sensitive ? nil : .smooth(duration: 0.26), value: flow.phase)
            .onScrollPhaseChange { _, phase in if phase == .interacting { flow.keepActive() } }
            .background { VaultEntryBackground() }
            .privacySensitive()
            .navigationTitle(flow.phase == .menu ? Text("Transfer & Backup", comment: "Transfer sheet title.") : Text(flow.action.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if targetEnvironment(macCatalyst)
                ToolbarItem(placement: .primaryAction) {
                    Button("Lock Vault", systemImage: "lock.fill", action: AppSecurityManager.shared.lockApp)
                        .keyboardShortcut("l", modifiers: [.command, .shift])
                }
                #endif
                if canGoBack {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: flow.back) {
                            Label { Text("Back", comment: "Go to previous transfer step.") } icon: { Image(systemName: "chevron.backward") }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if done || flow.phase == .menu {
                        Button(action: close) { Text("Done", comment: "Return to the library.") }
                    } else {
                        Button(role: .cancel) {
                            if inProgress { stopRequested = true }
                            else { close() }
                        } label: { Text("Cancel", comment: "Cancel transfer.") }
                    }
                }
            }
            .alert("Stop this transfer?", isPresented: $stopRequested) {
                Button("Stop", role: .destructive) { flow.stop() }
                Button("Continue", role: .cancel) { flow.keepActive() }
            } message: {
                Text("Originals and completed copies stay in place. Unfinished work will be discarded.", comment: "Transfer cancellation warning.")
            }
        }
        .interactiveDismissDisabled(flow.phase != .menu && !done)
        .onChange(of: flow.phase) { _, step in
            stopRequested = false
            focus = step
        }
        .sensoryFeedback(.selection, trigger: flow.phase == .compare) { _, comparing in comparing }
        .fileImporter(isPresented: $flow.dialog.showOpen, allowedContentTypes: [.vaultBackup],
                      allowsMultipleSelection: false) { result in
            flow.finishDialog(.open, result: result.flatMap { urls in
                guard urls.count == 1, let url = urls.first else { return .failure(TransferError.invalid) }
                return .success(url)
            })
        } onCancellation: {
            flow.finishDialog(.open, result: nil)
        }
        .background {
            BackupExportPresenter(archive: flow.dialog.showSave ? flow.exportFile : nil) {
                flow.finishDialog(.save, result: $0)
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private var sensitive: Bool {
        [.authenticate, .recovery, .confirmKey, .enterKey, .invite, .compare, .scan].contains(flow.phase)
    }

    @ViewBuilder private var content: some View {
        switch flow.phase {
        case .menu:
            PetalJourney(action: .send)
            actions([.send, .receive])
            actions([.backup, .restore])
            if flow.hasUnreadableItems {
                note(Text("Unreadable items can’t be selected. Check your copies before erasing this vault.", comment: "Unavailable source files are excluded."))
            }
            note(Text("Copies are independent. Changing your password or erasing this vault won’t delete them.", comment: "Explain independent copies."))
        case .selection: EmptyView()
        case .authenticate, .confirmKey, .enterKey:
            TransferSecretForm(flow: flow)
        case .working:
            ProgressView().progressViewStyle(PetalProgressStyle(size: 86))
            heading(Text("Preparing…", comment: "Waiting for permission or protected file access."))
            keepActive
        case .pair:
            PetalJourney(action: flow.action)
            heading(Text("Connect your devices", comment: "Choose which device scans the code."))
            note(flow.action == .send
                 ? Text("Choose Receive Nearby on the other device. Show a code on one screen and scan it with the other camera.", comment: "Steps on the sender.")
                 : Text("Choose Send Nearby on the other device. Show a code on one screen and scan it with the other camera.", comment: "Steps on the receiver."))
            primary("Show My Code", symbol: "qrcode") { flow.pair() }
            Button(action: flow.startScanning) {
                Label { Text("Scan Their Code", comment: "Open QR camera.") } icon: { Image(systemName: "qrcode.viewfinder") }
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .controlSize(.large).buttonStyle(.glass)
            note(Text("Allow Local Network access. Keep both apps open and your devices close together.", comment: "Local network instructions."))
        case .scan:
            heading(Text("Scan the other screen", comment: "Pairing camera title."))
            PairingScanner(found: { flow.pair(scanning: $0) }, failed: flow.scanFailed)
            note(Text("Scan only a code shown directly in Petal Vault on your other device.", comment: "QR origin warning."))
            keepActive
        case .invite:
            heading(Text("Scan this code", comment: "QR host title."))
            if let invitation = flow.invitation { PairingCode(invitation: invitation) }
            note(Text("Choose Scan Their Code on the other device. This code expires in two minutes. Keep it private.", comment: "QR code privacy and validity."))
            keepActive
        case .compare:
            SetupKeyIllustration(progress: 4).frame(height: 110)
            heading(Text("Do the numbers match?", comment: "Confirm the paired connection."))
            Text(verbatim: flow.comparison)
                .font(.largeTitle.bold().monospacedDigit())
                .tracking(5)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .accessibilityLabel(Text(verbatim: flow.comparison.map(String.init).joined(separator: " ")))
                .padding().glassEffect(.regular, in: .capsule)
            note(Text("Compare all six digits on both screens. If the numbers differ or you can’t see both devices, cancel.", comment: "Mandatory out of band comparison."))
            primary("Numbers Match", symbol: "checkmark.shield", action: flow.confirmMatch)
            Button(role: .destructive) { flow.stop(NearbyLink.Failure.authentication) } label: {
                Text("They Don’t Match", comment: "Decline the pairing.").frame(minHeight: 44)
            }
        case .waiting:
            PetalJourney(action: flow.action, progress: 0)
            heading(Text("Waiting for your other device", comment: "Waiting for explicit peer permission."))
            note(Text("Confirm the connection and review the transfer on both screens.", comment: "Both peers must consent before sending."))
            keepActive
        case .recovery:
            heading(Text("Save your recovery key", comment: "Backup key transcription."))
            note(Text("Save it in a password manager or write it down. Anyone with the key and file can open the backup. A lost key can’t be replaced.", comment: "Warn before exporting a portable backup."))
            if let key = flow.key {
                let groups = key.formatted.split(separator: "-").map(String.init)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                    ForEach(groups.indices, id: \.self) { index in
                        Text(verbatim: groups[index])
                            .font(.title3.monospaced().weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.52)
                            .accessibilityLabel(Text(verbatim: groups[index].map(String.init).joined(separator: " ")))
                    }
                }
                .padding().background(.background, in: .rect(cornerRadius: 22))
                .textSelection(.disabled)
            }
            VStack(spacing: 10) {
                Button {
                    if flow.copyRecoveryKey() { copies += 1 }
                } label: {
                    Label {
                        Text("Copy Recovery Key", comment: "Explicitly copy a private backup key.")
                    } icon: {
                        Image(systemName: "doc.on.doc")
                            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : copies)
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .controlSize(.large).buttonStyle(.glass)
                .sensoryFeedback(.success, trigger: copies)
                .accessibilityIdentifier("backup.copyKey")
                if copies > 0 {
                    note(Text("Copied. Paste into your password manager now. Return within five minutes and unlock to confirm the saved key.", comment: "Leaving the vault suspends only this key confirmation."))
                } else {
                    note(Text("Copies to this device’s clipboard for one minute. Clipboard apps may keep a copy.", comment: "Warn before copying a recovery key."))
                }
            }
            primary("I Saved My Key", symbol: "key", action: flow.requestKeyCheck)
            keepActive
        case .chooseFile:
            PetalJourney(action: .restore)
            heading(Text("Select a backup", comment: "Restore entry."))
            note(Text("Choose a .petalvault file. You’ll need its recovery key. Your existing items stay in place.", comment: "Restore adds files and does not erase the vault."))
            primary("Choose Backup", symbol: "folder", action: flow.chooseDocument)
        case .verifying, .copying, .save, .finished:
            TransferProgressView(flow: flow)
            if flow.phase == .save {
                primary("Save Encrypted File", symbol: "folder.badge.plus", action: flow.chooseDocument)
            }
            if flow.phase == .finished {
                primary("Done", symbol: "checkmark", action: close)
            } else {
                keepActive
            }
        case .review:
            if let plan = flow.manifest {
                PetalJourney(action: flow.action, progress: 0)
                heading(Text("Review your transfer", comment: "Confirm counts and direction."))
                TransferSummary(plan: plan)
                note(reviewNote)
                primary(flow.action.name, symbol: flow.action.symbol, action: flow.accept)
            }
        case .stopped:
            Image(systemName: "exclamationmark.circle").font(.largeTitle).foregroundStyle(.orange)
            heading(Text("Transfer stopped", comment: "Failure or cancellation status."))
            if let failure = flow.failure { Text(failure).multilineTextAlignment(.center) }
            if let plan = flow.manifest { TransferReceipt(flow: flow, count: plan.items.count) }
        }
    }

    private var reviewNote: Text {
        switch flow.action {
        case .send: Text("The other device will keep a separate copy. Verify each new item with biometrics. Your originals stay here.", comment: "Confirm nearby sharing and retention.")
        case .receive: Text("Accept only items you recognize. Verified copies will be added to this vault. Existing copies are skipped.", comment: "Destination approval.")
        case .backup: Text("Verify each item with biometrics. Your file provider may sync the encrypted backup. Keep its key separate.", comment: "Confirm export implications.")
        case .restore: Text("Verified items will be added to this vault. Existing copies are skipped. The backup file stays unchanged.", comment: "Confirm restore implications.")
        }
    }

    private func actions(_ actions: [VaultTransfer.Action]) -> some View {
        VStack(spacing: 0) {
            ForEach(actions, id: \.self) { action in
                let disabled = action.needsSelection && flow.files.isEmpty
                Button { flow.choose(action) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: action.symbol)
                            .font(.title2)
                            .foregroundStyle(action.nearby ? Color.indigo : .teal)
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(action.name).font(.headline)
                            if disabled {
                                Text("Add media first.", comment: "A source must contain items.").font(.subheadline)
                            } else {
                                action.detail.font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(15)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .opacity(disabled ? 0.6 : 1)
                .accessibilityIdentifier("transfer.\(action)")
                if action != actions.last { Divider().padding(.leading, 72) }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
    }

    @ViewBuilder private var keepActive: some View {
        if flow.keepingAwake {
            note(Text("This screen stays awake. Leaving Petal Vault stops the transfer.", comment: "Nearby copying suppresses the one-minute idle lock."))
        } else if !flow.action.nearby {
            backupActivity
        }
    }

    private var backupActivity: some View {
        VStack(spacing: 6) {
            note(Text("Your vault’s auto-lock timer also applies to backup and restore.", comment: "Transfer lock timing."))
            Button {
                flow.keepActive()
                renewals += 1
            } label: {
                Label {
                    Text("Restart Auto-Lock Timer", comment: "Explicitly renew the normal user inactivity timeout.")
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                        .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : renewals)
                }
                .frame(minHeight: 44)
            }
            .sensoryFeedback(.selection, trigger: renewals)
        }
    }

    private func primary(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        VaultAction(title: title, symbol: symbol, busy: false, action: action)
    }

    private func heading(_ title: Text) -> some View {
        title.font(.title.bold()).fontDesign(.rounded).multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($focus, equals: flow.phase)
    }

    private func note(_ text: Text) -> some View {
        text.font(.subheadline).foregroundStyle(.primary.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center)
    }
}
