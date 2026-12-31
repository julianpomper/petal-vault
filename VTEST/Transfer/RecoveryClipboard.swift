import UIKit
import UniformTypeIdentifiers

/// Only called by an explicit button tap. Never inspect the general clipboard
/// or overwrite a later copy with an app-managed cleanup timer.
@MainActor
enum RecoveryClipboard {
    static func options(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(60)]
    }

    static func copy(_ key: BackupRecoveryKey, to clipboard: UIPasteboard = .general) {
        let text = key.formatted
        #if targetEnvironment(macCatalyst)
        // Opt out of history in Mac clipboard utilities that respect this marker.
        let item: [String: Any] = [UTType.utf8PlainText.identifier: text, "org.nspasteboard.ConcealedType": Data()]
        #else
        let item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        #endif
        clipboard.setItems([item], options: options(now: Date()))
    }
}
