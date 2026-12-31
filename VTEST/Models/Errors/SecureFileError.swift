import Foundation

enum SecureFileError: LocalizedError {
    case fileCreationFailed, pickerUnavailable, noSpace

    var errorDescription: String? {
        switch self {
        case .fileCreationFailed:
            String(localized: "Couldn’t save the encrypted copy. Try again.", comment: "Failed to write a vault item.")
        case .pickerUnavailable:
            String(localized: "Photos couldn’t provide the selected item. Open it in Photos, then select it again.", comment: "The picker did not supply readable media.")
        case .noSpace:
            String(localized: "Free up space on this device and try again.", comment: "Insufficient local storage.")
        }
    }
}
