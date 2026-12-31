import SwiftUI

/// Static, local explanations. Reading them never opens or queries a vault.
struct VaultProtectionDetails: View {
    var body: some View {
        List {
            topic("lock.fill",
                  Text("What encryption does", comment: "Learn More heading about encrypted media."),
                  Text("Petal Vault encrypts each photo and video on this device. You choose which items to copy to another device or save in an encrypted backup.", comment: "Simple explanation of encryption and local storage."))
            topic("key.fill",
                  Text("Why post-quantum matters", comment: "Learn More heading about the future of key protection."),
                  Text("Someone could save a copy of encrypted data today and try to read it years from now. Future quantum computers could break some common ways of protecting keys.", comment: "Plain-language motivation for post-quantum protection."),
                  Text("Petal Vault uses a post-quantum standard to help protect vault keys on this device. Transfers and backups use separate encryption. No method can guarantee protection against every future threat.", comment: "Scope and limits of post-quantum key protection."))
            topic("timer",
                  Text("When it locks", comment: "Learn More heading about the automatic lock."),
                  Text("Leaving the app locks the vault. In Settings → Auto-Lock, you can adjust the idle timer for the vault, photos and videos. You verify your identity again to open each item.", comment: "Explains inactivity and per-item verification."))
            topic("photo.on.rectangle",
                  Text("What stays outside", comment: "Learn More heading about originals and copies."),
                  Text("Importing protects the vault copy. The original stays in Photos and may sync with iCloud. Screenshots can also create copies outside the vault.", comment: "Explains the limits of protection outside the vault."))
            topic("externaldrive.fill",
                  Text("Who can open a backup?", comment: "Learn More heading about access to portable backups."),
                  Text("Anyone with the backup file and its recovery key can read the saved items without your device, password or biometrics. Keep the key separate from the file. Support can’t replace it.", comment: "Explains independent access to an encrypted backup."))
            topic("exclamationmark.triangle.fill",
                  Text("Before you start", comment: "Learn More heading for loss of access warning."),
                  Text("There’s no automatic backup or password recovery. Losing this device, forgetting your password or changing your enrolled biometrics can permanently lock you out. Keep separate originals of irreplaceable items.", comment: "Warns about permanent loss of access and irreplaceable media."))
        }
        .navigationTitle(Text("Vault protection", comment: "Title of the Learn More sheet."))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func topic(_ symbol: String, _ title: Text, _ body: Text, _ extra: Text? = nil) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label { title } icon: { Image(systemName: symbol).foregroundStyle(.tint) }
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                body
                extra
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
        }
    }
}
