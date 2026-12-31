import Foundation

enum SecurityError: LocalizedError {
    case encryptionFailed, decryptionFailed, authenticationFailed, invalidPassword
    case biometricNotAvailable, biometricNotEnrolled, biometricLockout
    case notSetUp, mekNotAvailable
    case lockedOut(remainingSeconds: Int)

    var errorDescription: String? {
        switch self {
        case .lockedOut(let seconds):
            return String(localized: "Too many attempts. Try again in \(seconds) s.", comment: "Sign-in delay, seconds remaining")
        case .encryptionFailed:
            return String(localized: "Couldn’t encrypt this item.", comment: "Import error")
        case .decryptionFailed:
            return String(localized: "Couldn’t open this item. It may be damaged.", comment: "Media integrity error")
        case .authenticationFailed:
            return String(localized: "Couldn’t verify your password or biometrics. Try again.", comment: "Failed vault authentication")
        case .invalidPassword:
            return String(localized: "Check the password requirements.", comment: "Setup validation failure")
        case .biometricNotAvailable:
            #if targetEnvironment(macCatalyst)
            return String(localized: "Touch ID is unavailable. Check your Mac and its keyboard in System Settings.", comment: "Mac authentication failure or unavailable hardware.")
            #else
            return String(localized: "Face ID or Touch ID is unavailable. Check your device settings.", comment: "Biometric access unavailable")
            #endif
        case .biometricNotEnrolled:
            #if targetEnvironment(macCatalyst)
            return String(localized: "Set up Touch ID in System Settings before creating a vault.", comment: "Mac authentication failure or unavailable hardware.")
            #else
            return String(localized: "Set up Face ID or Touch ID in Settings before creating a vault.", comment: "Missing biometric enrollment")
            #endif
        case .biometricLockout:
            #if targetEnvironment(macCatalyst)
            return String(localized: "Unlock your Mac with your login password to re-enable Touch ID.", comment: "Mac authentication failure or unavailable hardware.")
            #else
            return String(localized: "Unlock your device with its passcode to re-enable biometrics.", comment: "System biometric lockout")
            #endif
        case .notSetUp:
            #if targetEnvironment(macCatalyst)
            return String(localized: "Vault keys are unavailable. Changing enrolled fingerprints can permanently prevent access.", comment: "Mac authentication failure or unavailable hardware.")
            #else
            return String(localized: "Vault keys are unavailable. Changing Face ID or Touch ID can permanently prevent access.", comment: "Missing credentials during unlock")
            #endif
        case .mekNotAvailable:
            return String(localized: "Your session ended. Unlock the vault again.", comment: "Expired media session")
        }
    }
}
