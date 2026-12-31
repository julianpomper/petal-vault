import SwiftUI

struct VaultEntryBackground: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            if contrast == .standard && !reduceTransparency {
                RadialGradient(colors: [.cyan.opacity(0.13), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 470)
                RadialGradient(colors: [.pink.opacity(0.09), .clear],
                               center: UnitPoint(x: 0, y: 0.3), startRadius: 0, endRadius: 430)
                RadialGradient(colors: [.indigo.opacity(0.13), .clear],
                               center: .bottom, startRadius: 0, endRadius: 360)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
