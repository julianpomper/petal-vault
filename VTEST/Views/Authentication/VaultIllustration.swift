import SwiftUI

/// The tour uses only drawn examples. Nothing is loaded from the photo library.
struct VaultIllustration: View {
    enum Scene { case media, protection }

    let scene: Scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var started = false
    private let duration = 1.85

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 320, proxy.size.height / 236)
            Group {
                if reduceMotion {
                    art(at: duration)
                } else {
                    KeyframeAnimator(initialValue: 0.0, trigger: started) { time in
                        art(at: time)
                    } keyframes: { _ in
                        LinearKeyframe(duration, duration: duration)
                    }
                    .onAppear { started = true }
                }
            }
            .frame(width: 320, height: 236)
            .scaleEffect(scale)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func art(at time: Double) -> some View {
        let motion = TourMotion(time: time)
        switch scene {
        case .media:
            ZStack {
                postcard(video: false, motion: motion)
                postcard(video: true, motion: motion)
                badge {
                    VaultFlower().frame(width: 58, height: 58)
                }
                .scaleEffect(0.55 + motion.seal * 0.45)
                .offset(y: 65 - 65 * (1 - motion.seal))
                .opacity(motion.seal)
            }
        case .protection:
            ZStack {
                ForEach(0..<2, id: \.self) { ring in
                    Ellipse()
                        .stroke(.indigo.opacity(0.23), style: StrokeStyle(lineWidth: 1.3, dash: [3, 5]))
                        .frame(width: 274, height: 105)
                        .rotationEffect(.degrees((ring == 0 ? 1 : -1) * (18 + 14 * motion.arrival)))
                }
                ForEach(0..<8, id: \.self) { index in
                    let angle = Double(index) * .pi / 4 + 0.36 - 1.6 * (1 - motion.arrival)
                    let color = Self.spectrum[index]
                    Circle()
                        .fill(color.gradient)
                        .overlay(Circle().stroke(.white.opacity(0.55)))
                        .frame(width: 14, height: 14)
                        .shadow(color: color.opacity(0.4), radius: 5, y: 3)
                        .offset(x: 130 * cos(angle), y: 103 * sin(angle))
                        .opacity(motion.arrival)
                }
                shield
                    .scaleEffect(0.72 + 0.28 * motion.arrival)
                    .opacity(motion.arrival)
                Image(systemName: "key.fill")
                    .font(.system(size: 66, weight: .semibold))
                    .foregroundStyle(.white.gradient)
                    .shadow(color: .indigo.opacity(0.65), radius: 5, y: 4)
                    .rotationEffect(.degrees(-75 * (1 - motion.turn)))
                    .offset(x: -72 * (1 - motion.turn), y: -7)
                    .opacity(motion.turn)
                badge {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 51))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.teal.gradient)
                }
                .scaleEffect(motion.seal)
                .offset(x: 61, y: 57)
            }
        }
    }

    private static let spectrum: [Color] = [.cyan, .blue, .purple, .pink, .red, .orange, .yellow, .mint]

    private var shield: some View {
        let outline = Image(systemName: "shield.fill").resizable().scaledToFit()
        return outline
            .foregroundStyle(LinearGradient(colors: [.cyan, .blue, .indigo, .purple],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                outline.foregroundStyle(.white.opacity(0.65)).scaleEffect(0.90)
                outline.foregroundStyle(LinearGradient(colors: [.cyan, .indigo, .vaultAction],
                                                        startPoint: .topLeading, endPoint: .bottom))
                    .scaleEffect(0.875)
            }
            .frame(width: 174, height: 188)
            .shadow(color: .indigo.opacity(0.32), radius: 14, y: 11)
    }

    @ViewBuilder private func badge<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let seal = content().frame(width: 72, height: 72)
        if reduceTransparency || contrast == .increased {
            seal.background(.white, in: Circle())
        } else {
            seal.background(.white.opacity(0.65), in: Circle()).glassEffect(.regular, in: Circle())
        }
    }

    private func postcard(video: Bool, motion: TourMotion) -> some View {
        let progress = video ? motion.secondCard : motion.firstCard
        let direction: Double = video ? 1 : -1
        let outline = RoundedRectangle(cornerRadius: 19, style: .continuous)
        return ZStack {
            LinearGradient(colors: video ? [.indigo, .pink, .orange] : [.blue, .cyan, .mint],
                           startPoint: .top, endPoint: .bottom)
            Circle()
                .fill(.yellow.gradient)
                .frame(width: 33, height: 33)
                .offset(x: video ? 34 : -29, y: -31 + 32 * (1 - progress))
            ForEach(0..<3, id: \.self) { layer in
                let color = (video ? [Color.pink, .purple, .indigo] : [Color.mint, .teal, .blue])[layer]
                Ellipse()
                    .fill(color.gradient)
                    .frame(width: 242, height: 129)
                    .offset(x: layer == 1 ? 57 : -45, y: 62 + 24 * Double(layer))
            }
            if video {
                Image(systemName: "play.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .offset(x: 2)
                    .frame(width: 47, height: 47)
                    .background(.black.opacity(0.35), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.5))
                    .scaleEffect(motion.turn)
            }
        }
        .frame(width: 148, height: 143)
        .clipShape(outline)
        .overlay(outline.strokeBorder(.white, lineWidth: 6))
        .shadow(color: .indigo.opacity(0.26), radius: 10, y: 9)
        .rotationEffect(.degrees(direction * (30 - 19 * progress)))
        .scaleEffect(0.69 + 0.31 * progress)
        .offset(x: direction * (110 - 53 * progress), y: -10 + 35 * (1 - progress))
        .opacity(progress)
    }
}

private struct TourMotion {
    let time: Double
    var firstCard: Double { eased(0.12, 0.93) }
    var secondCard: Double { eased(0.32, 1.13) }
    var arrival: Double { eased(0.14, 1.18) }
    var turn: Double { eased(0.52, 1.31) }
    var seal: Double { 1.08 * eased(1.05, 1.57) - 0.08 * eased(1.57, 1.85) }

    private func eased(_ start: Double, _ end: Double) -> Double {
        UnitCurve.easeInOut.value(at: min(1, max(0, (time - start) / (end - start))))
    }
}
