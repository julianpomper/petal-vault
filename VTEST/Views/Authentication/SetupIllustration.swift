import SwiftUI

/// Only an aggregate count reaches the illustration, never a password or key.
struct SetupKeyIllustration: View {
    let progress: Int
    var illuminatedPetals: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let lit = min(8, max(0, illuminatedPetals ?? progress * 2))
        let fraction = CGFloat(lit) / 8
        let key = Image(systemName: "key.fill").resizable().scaledToFit()
        SetupRosette(illuminated: lit) {
            key.foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                .overlay {
                    key.foregroundStyle(LinearGradient(colors: [.cyan, .blue, .indigo, .purple],
                                                       startPoint: .top, endPoint: .bottom))
                        .mask { Rectangle().scaleEffect(x: 1, y: fraction, anchor: .bottom) }
                }
                .rotationEffect(.degrees(-30 + 30 * fraction))
                .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: lit)
        }
    }
}

struct SetupBiometricIllustration: View {
    let symbol: String

    var body: some View {
        SetupRosette(illuminated: 8, blooms: true) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.primary)
        }
    }
}

/// Pairs of petals light up with the password rules. On the biometric page
/// the petals unfurl once, independently of the system authentication prompt.
private struct SetupRosette<Glyph: View>: View {
    let illuminated: Int
    var blooms = false
    @ViewBuilder var glyph: Glyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var entered = false

    private let colors: [Color] = [.orange, .green, .mint, .cyan, .blue, .purple, .pink, .red]
    private var solid: Bool { reduceTransparency || contrast == .increased }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                ForEach(colors.indices, id: \.self) { index in
                    petal(index, side: side)
                }
                glyph
                    .frame(width: side * 0.36, height: side * 0.36)
                    .frame(width: side * 0.65, height: side * 0.65)
                    .background {
                        if solid {
                            Circle().fill(Color(.systemBackground))
                                .strokeBorder(.primary, lineWidth: side * 0.012)
                        } else {
                            Color.clear.glassEffect(.regular, in: Circle())
                        }
                    }
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { entered = true }
    }

    private func petal(_ index: Int, side: CGFloat) -> some View {
        let lit = index < illuminated
        let open = !blooms || entered || reduceMotion
        let color = lit ? colors[index] : Color(.systemGray4)
        let distance: CGFloat = open ? side * (lit ? 0.275 : 0.21) : 0
        let angle = Double(index) * 45 - (open ? 22.5 : 65)
        let entrance = Animation.smooth(duration: 0.67).delay(0.06 * Double(index))
        let petal = Capsule()
            .fill(color.gradient)
            .overlay(Capsule().strokeBorder(.white.opacity(solid ? 0 : 0.45), lineWidth: side * 0.006))
            .frame(width: side * 0.255, height: side * 0.38)
            .shadow(color: solid ? .clear : color.opacity(0.3), radius: side * 0.035, y: side * 0.018)
        return petal
            .offset(y: -distance)
            .rotationEffect(.degrees(angle))
            .animation(reduceMotion ? nil : .smooth(duration: 0.38), value: lit)
            .animation(reduceMotion ? nil : entrance, value: open)
    }
}
