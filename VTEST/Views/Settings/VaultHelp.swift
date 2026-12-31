import SwiftUI

struct VaultHelpButton: View {
    var beforePresent: () -> Void = {}
    @State private var showingHelp = false

    var body: some View {
        Button {
            beforePresent()
            showingHelp = true
        } label: {
            Text("Help & Privacy", comment: "Entry screen button to read the privacy policy and get support.")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("vault.help")
        .sheet(isPresented: $showingHelp) {
            NavigationStack {
                VaultHelp()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingHelp = false }
                        }
                    }
            }
        }
    }
}

struct VaultHelp: View {
    var body: some View {
        List {
            Section {
                NavigationLink {
                    VaultProtectionDetails()
                } label: {
                    Label {
                        Text("Vault protection", comment: "Open the protection guide from Help and Privacy.")
                    } icon: {
                        Image(systemName: "checkmark.shield")
                    }
                }
                .accessibilityIdentifier("help.protection")
                NavigationLink {
                    VaultPrivacyPolicy()
                } label: {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                Link(destination: URL(string: "mailto:contact@office.pomper.dev?subject=Petal%20Vault")!) {
                    Label("Email Support", systemImage: "envelope")
                }
                Text(verbatim: "contact@office.pomper.dev")
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
            } footer: {
                Text("Never send passwords, recovery keys, pairing codes, backup files, private media or screenshots. Opening Mail locks the vault.", comment: "Support guidance about sensitive information and leaving the app.")
            }

            Section("Using your vault") {
                HelpTopic(
                    title: LocalizedStringResource("Where are my originals?", comment: "Help question about originals after an import."),
                    detail: LocalizedStringResource("Importing creates a separate copy. Originals stay in Photos and may sync through iCloud. Live Photos import as still images. Check each copy before making changes in Photos.", comment: "Help answer explaining the location of imported originals, iCloud and Live Photos.")
                )
                HelpTopic(
                    title: LocalizedStringResource("Which formats can I import?", comment: "Help question about supported media formats."),
                    detail: LocalizedStringResource("Choose a playable video or a still image up to 64 MB, 100 megapixels and 32,768 pixels per side. Download the original first if an iCloud import fails.", comment: "Help answer about supported still photo sizes, video playability and iCloud downloads.")
                )
                HelpTopic(
                    title: LocalizedStringResource("How do I copy items to another device?", comment: "Help question about transferring the vault to a different device."),
                    detail: LocalizedStringResource("Create or unlock a vault on each device. In Transfer & Backup, choose Send Nearby on one device and Receive Nearby on the other. Scan the private QR code and confirm only if all six digits match. Approve on both screens. Check the copies before retiring your old device.", comment: "Describe pairing and independent copies between vaults.")
                )
                HelpTopic(
                    title: LocalizedStringResource("How do I create a backup?", comment: "Help question about manual backup."),
                    detail: LocalizedStringResource("In Transfer & Backup, choose Create Backup and select items. Save the new key on paper or copy it to a password manager. If you switch apps, return within five minutes, unlock and paste the saved key. Verify each item with biometrics, then choose where to save the encrypted file. Keep the key separately. Nothing is backed up automatically.", comment: "Help answer about creating a backup and storing its unique key.")
                )
                HelpTopic(
                    title: LocalizedStringResource("How do I restore a backup?", comment: "Help question about recovering selected media."),
                    detail: LocalizedStringResource("Create or unlock a vault. In Transfer & Backup, choose Restore Backup. Select the .petalvault file, enter its recovery key and confirm after verification. Items already in this vault are skipped. A recovery key can’t unlock your vault or reset your password.", comment: "Help answer distinguishing media restore from password recovery.")
                )
                HelpTopic(
                    title: LocalizedStringResource("Why did my transfer stop?", comment: "Help question about interrupted nearby transfers."),
                    detail: LocalizedStringResource("Keep both apps open. Nearby pairing and copying pause the usual idle timer. A code expires after two minutes. Check Wi-Fi, local network access and camera permission. Check completed copies before trying a new code.", comment: "Help answer about transfer interruptions and previously completed copies.")
                )
                HelpTopic(
                    title: LocalizedStringResource("Why did my vault lock?", comment: "Help question about automatic locking."),
                    detail: LocalizedStringResource("Leaving the app locks the vault immediately. In Settings → Auto-Lock, choose how long the vault waits, set a photo timer or keep it unlocked while videos play. The default is one minute, including during playback. Recording video counts as activity unless the discard prompt is open. Nearby pairing and copying allow five minutes without input or progress. Screen recording and mirroring block access.", comment: "Help answer explaining inactivity and screen capture restrictions.")
                )
                HelpTopic(
                    title: LocalizedStringResource("What if I lose access?", comment: "Help question about losing access to encrypted items."),
                    detail: LocalizedStringResource("Your vault requires both your password and enrolled biometrics. Losing this device, deleting the app, changing enrolled biometrics or removing device protection can permanently block access. Support can’t unlock the vault. You can restore a separate backup with its recovery key.", comment: "Help answer about password, biometric enrollment and loss of access.")
                )
                HelpTopic(
                    title: LocalizedStringResource("How do I delete an item?", comment: "Help question about deleting a single item from the vault."),
                    detail: LocalizedStringResource("Swipe left on an item or touch and hold it, then choose Delete. This permanently deletes the local vault copy. Originals in Photos, backups and copies on other devices remain.", comment: "Help instructions for permanently deleting one vault item.")
                )
            }
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                LabeledContent("Petal Vault", value: "\(version) (\(build))")
            }
        }
        .navigationTitle("Help & Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct HelpTopic: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource

    var body: some View {
        DisclosureGroup {
            Text(detail)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        } label: {
            Text(title).frame(minHeight: 44, alignment: .leading)
        }
    }
}

struct VaultPrivacyPolicy: View {
    var body: some View {
        List {
            Section("On this device") {
                Text("Petal Vault works without an account. Pomper.Dev e.U. doesn’t collect your media, passwords, recovery keys, backups, analytics or advertising identifiers through the app. There are no ads or tracking SDKs.", comment: "Privacy policy describing the developer and data collection.")
                Text("This device stores encrypted vault files and excludes them from automatic device backups. Keychain stores protected key material and failed sign-in counts. Your device verifies biometrics without sharing biometric data with the app.", comment: "Privacy policy describing local files, security records and biometrics.")
            }
            Section("Photos and camera") {
                Text("The system picker shares only the items you choose. Originals and any synced copies remain outside the vault. The camera saves directly to the vault and uses the microphone for video sound.", comment: "Privacy policy describing the picker, camera and microphone.")
                Text("Anyone who can see your screen can see an open item. Some screenshots may capture content. You can manage permissions in Settings.", comment: "Privacy policy disclosure about visible media and controls.")
            }
            Section {
                Text("Nearby transfers use your local network and a camera to scan a temporary QR code. Other devices on the network may notice the service, timing and traffic volume.", comment: "Privacy policy covering network visibility and camera use.")
                Text("Paired devices exchange item identifiers, types, dates, sizes and approved media over an encrypted connection. Pomper.Dev e.U. doesn’t relay this data. The recipient controls the copies.", comment: "Privacy policy covering the direct connection and the recipient.")
                Text("Your file provider may see the name, size and dates of an encrypted backup and may sync it. Anyone with the file and recovery key can read the saved items without your original device, password or biometrics. Petal Vault doesn’t store the key. If you copy it, other apps on this device may retain it.", comment: "Privacy policy about file providers and recovery key custody.")
            } header: {
                Text("Nearby transfers and backups", comment: "Privacy policy heading for optional transfers and backups.")
            }
            Section("Retention and deletion") {
                Text("Changing your password, deleting an item or erasing the vault leaves originals, existing backups and copies on other devices untouched.", comment: "Privacy policy clarifying that external copies survive local changes.")
                Text("Items stay in the vault until you delete them or erase the vault. Erase Vault removes vault files and keys after confirmation and device authentication. Deleting the app can leave Keychain records behind.", comment: "Privacy policy explaining retention and reset.")
            }
            Section("Contact") {
                Text("If you email support, Pomper.Dev e.U. receives your address and what you send to respond to your request. Contact us about access or deletion of support correspondence.", comment: "Privacy policy covering optional email support.")
                Text(verbatim: "contact@office.pomper.dev").textSelection(.enabled)
            }
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
