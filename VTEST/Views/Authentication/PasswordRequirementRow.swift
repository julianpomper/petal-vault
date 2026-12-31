import SwiftUI

struct PasswordRequirementsView: View {
    let password: String
    let confirmation: String

    var body: some View {
        let rules = PasswordRequirements(password, confirmation: confirmation)
        VStack(alignment: .leading, spacing: 7) {
            PasswordRequirementRow(text: "At least 8 characters", isMet: rules.longEnough)
            PasswordRequirementRow(text: "Uppercase and lowercase letters", isMet: rules.mixedCase)
            PasswordRequirementRow(text: "At least one number", isMet: rules.hasNumber)
            PasswordRequirementRow(text: "Passwords match", isMet: rules.matches)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PasswordRequirementRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: LocalizedStringResource
    let isMet: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: isMet ? "checkmark.circle.fill" : "circle")
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isMet)
                .foregroundStyle(isMet ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            Text(text).foregroundStyle(.primary.opacity(isMet ? 1 : 0.74))
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isMet ? Text("Met", comment: "VoiceOver for a satisfied password rule") : Text("Not met", comment: "VoiceOver for an unmet password rule"))
    }
}
