import SwiftUI

/// The original stays intact. A second set of the icon's Bézier petals
/// crosses the gap and seats in the exact keyhole cutout on the other side.
struct PetalJourney: View {
    let action: VaultTransfer.Action
    var progress: Double?
    var sealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Group {
            if let progress {
                PetalFlight(action: action, fraction: progress, seal: sealed ? 1 : 0)
                    .animation(reduceMotion ? nil : .bouncy(duration: 0.54, extraBounce: 0.1), value: sealed)
            } else if reduceMotion || scene != .active {
                PetalFlight(action: action, fraction: 0.6, seal: 0)
            } else {
                KeyframeAnimator(initialValue: 0.0, repeating: true) { time in
                    PetalFlight(action: action, fraction: min(1, time), seal: 0,
                                fade: min(1, max(0, (1.3 - time) * 5)))
                } keyframes: { _ in
                    LinearKeyframe(1, duration: 4.1)
                    LinearKeyframe(1.3, duration: 1.25)
                }
            }
        }
        .aspectRatio(2.62, contentMode: .fit)
        .frame(maxWidth: 430)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PetalFlight: View, Animatable {
    let action: VaultTransfer.Action
    nonisolated var fraction: Double
    nonisolated var seal: Double
    var fade = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { .init(fraction, seal) }
        set { fraction = newValue.first; seal = newValue.second }
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width / 3.32, proxy.size.height * 0.83)
            let gap = side * 2.15
            let glossy = !solid && contrast == .standard
            let finish = FlowerFinish(side: side, dark: scheme == .dark, glossy: glossy,
                                      reflection: seal > 0 && seal < 1 ? seal * 1.35 : nil)
            ZStack {
                Path { path in
                    path.move(to: .init(x: side * 0.6, y: side * 0.54))
                    path.addCurve(to: .init(x: gap + side * 0.4, y: side * 0.54),
                                  control1: .init(x: side * 1.06, y: -side * 0.1),
                                  control2: .init(x: side * 1.8, y: side * 1.12))
                }
                .stroke(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 7]))
                .frame(width: gap + side, height: side)
                if action == .restore {
                    archive(side: side, glossy: glossy, ready: false).offset(x: -gap / 2)
                } else {
                    VaultFlower().frame(width: side, height: side).offset(x: -gap / 2)
                }
                ZStack {
                    FlowerLayer.shackle.artwork(finish)
                        .offset(y: side * -0.07 * (1 - seal))
                        .rotationEffect(.degrees(-18 * (1 - seal)), anchor: .bottomLeading)
                        .opacity(0.28 + 0.72 * seal)
                    ForEach(FlowerLayer.petals.indices, id: \.self) { index in
                        let petal = FlowerLayer.petals[index]
                        petal.fill(Color(.systemBackground))
                            .overlay { petal.fill(Color.secondary.opacity(contrast == .increased ? 0.28 : 0.11)) }
                        if reduceMotion {
                            if index < Int(fraction * Double(FlowerLayer.petals.count)) { petal.artwork(finish) }
                        } else {
                            flying(petal, index: index, finish: finish, gap: gap)
                        }
                    }
                    if action == .backup {
                        archive(side: side * 0.56, glossy: glossy, ready: seal > 0.85)
                            .offset(y: side * 0.07)
                    }
                }
                .frame(width: side, height: side)
                .offset(x: gap / 2)
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
    }

    private func flying(_ petal: FlowerLayer, index: Int, finish: FlowerFinish, gap: CGFloat) -> some View {
        let start = Double(index) * 0.093
        let phase = min(1, max(0, (fraction - start) / (1 - 7 * 0.093)))
        let travel = phase * phase * (3 - 2 * phase)
        let flutter = sin(.pi * travel)
        let lane = Double(index % 3) * 0.08 - 0.08
        let lift = -0.25 * sin(2 * .pi * travel) + lane * flutter
        let anchor = petal.anchor
        let slide = (anchor.y - 0.55) * flutter
        return petal.artwork(finish)
            .scaleEffect(0.67 + 0.33 * travel + 0.1 * sin(2 * .pi * travel), anchor: anchor)
            .rotationEffect(.radians((1 - travel) * (index.isMultiple(of: 2) ? 4.7 : -4.7)), anchor: anchor)
            .offset(x: -gap * (1 - travel), y: finish.side * (lift - slide))
            .opacity(fade * min(1, phase * 7))
    }

    @ViewBuilder private func archive(side: CGFloat, glossy: Bool, ready: Bool) -> some View {
        let badge = Image(systemName: ready ? "lock.fill" : "archivebox.fill")
            .font(.system(size: side * 0.34, weight: .semibold))
            .foregroundStyle(.indigo)
            .frame(width: side * 0.78, height: side * 0.78)
            .background(Color(.systemBackground).opacity(glossy ? 0.82 : 1), in: Circle())
        if glossy { badge.glassEffect(.regular, in: Circle()) } else { badge }
    }
}
