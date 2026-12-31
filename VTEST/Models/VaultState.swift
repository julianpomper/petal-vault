import Foundation

enum VaultState {
    case checking, new, locked, unavailable
}

struct PasswordRequirements {
    let longEnough: Bool
    let mixedCase: Bool
    let hasNumber: Bool
    let matches: Bool

    init(_ password: String, confirmation: String = "") {
        longEnough = password.count >= 8
        mixedCase = password.contains(where: \.isUppercase) && password.contains(where: \.isLowercase)
        hasNumber = password.contains(where: \.isNumber)
        matches = !confirmation.isEmpty && password.utf8.elementsEqual(confirmation.utf8)
    }

    var satisfied: Bool { longEnough && mixedCase && hasNumber }
    var confirmed: Bool { satisfied && matches }
    var progress: Int { [longEnough, mixedCase, hasNumber, matches].count(where: { $0 }) }
}

/// Exists only in the current setup navigation path. There is no stored
/// acceptance to carry into a future vault after erasure.
struct LossAcknowledgment: Hashable {
    init?(accepted: Bool) {
        guard accepted else { return nil }
    }
}
