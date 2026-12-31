import Foundation
import Security

enum SecureEnclaveError: LocalizedError {
    case keyGenerationFailed, keyNotFound, keyWrappingFailed, keyDerivationFailed
    case keychainOperationFailed(OSStatus)
    case secureEnclaveNotAvailable, invalidKeyData

    var errorDescription: String? {
        switch self {
        case .keychainOperationFailed(errSecMissingEntitlement):
            return String(localized: "This build can’t access its Keychain. Install a corrected build. Don’t erase your vault.", comment: "Signing problem, not a password or biometric error.")
        case .secureEnclaveNotAvailable:
            return String(localized: "This vault requires a device with a Secure Enclave.", comment: "Hardware unavailable during setup")
        case .invalidKeyData, .keyNotFound:
            return SecurityError.notSetUp.errorDescription
        default:
            return String(localized: "Couldn’t access the vault keys. Unlock your device and try again.", comment: "Keychain or Secure Enclave operation failed")
        }
    }
}
