import SwiftUI

enum PetalPulse {
    /// A smooth crest spans neighboring petals and crosses the seam at the top.
    static func wave(_ index: Int, turn: Double) -> Double {
        let distance = turn - Double(index) / Double(FlowerLayer.petals.count)
        let cosine = max(0, cos(2 * .pi * distance))
        return cosine * cosine
    }

    static func fill(_ index: Int, fraction: Double) -> Double {
        min(1, max(0, fraction * Double(FlowerLayer.petals.count) - Double(index)))
    }
}

/// Keep the shackle seated and the keyhole open. No animation depends on password input.
struct PetalIndicator: View {
    enum Mode: Equatable { case locked, waiting, saved(Double) }
    let mode: Mode
    var monochrome = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @State private var entered = false

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            Group {
                if reduceMotion || phase != .active {
                    flower(side, turn: nil)
                } else if mode == .locked {
                    KeyframeAnimator(initialValue: -0.25, trigger: entered) { turn in
                        flower(side, turn: turn)
                    } keyframes: { _ in
                        LinearKeyframe(1.25, duration: 1.48)
                    }
                    .onAppear { entered = true }
                } else if mode == .waiting {
                    KeyframeAnimator(initialValue: 0.0, repeating: true) { turn in
                        flower(side, turn: turn)
                    } keyframes: { _ in
                        LinearKeyframe(1, duration: 1.45)
                    }
                } else {
                    flower(side, turn: nil)
                        .animation(.smooth(duration: 0.24), value: mode)
                }
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func strength(_ index: Int, turn: Double?) -> Double {
        if case .saved(let fraction) = mode { return PetalPulse.fill(index, fraction: fraction) }
        guard let turn else { return 0 }
        if mode == .locked && abs(turn - Double(index) / 8) > 0.25 { return 0 }
        return PetalPulse.wave(index, turn: turn)
    }

    private func flower(_ side: CGFloat, turn: Double?) -> some View {
        let locked = mode == .locked
        let rich = locked && contrast == .standard && !reduceTransparency
        let finish = FlowerFinish(side: side, dark: scheme == .dark, glossy: rich,
                                  reflection: rich ? turn.map { 1.5 * $0 } : nil)
        let center = UnitPoint(x: 0.5, y: 589.0 / 1024)
        let floor = contrast == .increased || reduceTransparency ? 0.58 : 0.25
        return ZStack {
            if !monochrome { FlowerLayer.shackle.artwork(finish) }
            ForEach(FlowerLayer.petals.indices, id: \.self) { i in
                let petal = FlowerLayer.petals[i]
                let amount = strength(i, turn: turn)
                let intensity = mode == .waiting && turn == nil ? 1 : floor + (1 - floor) * amount
                Group {
                    if monochrome {
                        petal.fill(.white).opacity(intensity)
                    } else if locked {
                        petal.artwork(finish).brightness(rich ? 0.14 * amount : 0)
                    } else {
                        // Animate light over an opaque silhouette. Fading the petal
                        // itself would expose the straight legs of the shackle.
                        petal.fill(scheme == .dark ? Color.black : Color.white)
                            .overlay { petal.artwork(finish).opacity(intensity) }
                    }
                }
                .scaleEffect(1 + (locked ? 0.095 : 0.075) * amount, anchor: center)
            }
        }
        .frame(width: side, height: side)
        .offset(y: monochrome ? -side * 0.075 : 0)
    }
}

struct PetalProgressStyle: ProgressViewStyle {
    var size: CGFloat = 66
    var monochrome = false

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 10) {
            PetalIndicator(mode: configuration.fractionCompleted.map(PetalIndicator.Mode.saved) ?? .waiting,
                           monochrome: monochrome)
                .frame(width: size, height: size)
            configuration.label
            if let fraction = configuration.fractionCompleted {
                ProgressView(value: fraction).progressViewStyle(.linear).frame(maxWidth: 200)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
