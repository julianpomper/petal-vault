import SwiftUI

/// The entry animation and the static mark share the icon's original paths.
/// A single playhead keeps the shackle and the eight individual flights in sync.
struct VaultFlower: View {
    var blooms = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            let side = min(bounds.size.width, bounds.size.height)
            if blooms && !reduceMotion {
                FlowerEntrance(side: side)
            } else {
                FlowerArtwork(side: side, time: FlowerMotion.duration)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct FlowerEntrance: View {
    let side: CGFloat
    @State private var started = false

    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: started) { time in
            FlowerArtwork(side: side, time: time)
                .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.52),
                                 trigger: time >= FlowerMotion.contact) { _, seated in seated }
        } keyframes: { _ in
            LinearKeyframe(FlowerMotion.duration, duration: FlowerMotion.duration)
        }
        .onAppear { started = true }
    }
}

/// Positions are measured as fractions of the icon artboard, so the flight
/// lands on the same cutout at every screen size, including split view on iPad.
struct FlowerMotion {
    private static let stagger = 0.105
    private static let flightDuration = 1.0
    private static let lastLanding = 7 * stagger + flightDuration
    private static let flightCurve = UnitCurve.bezier(startControlPoint: .init(x: 0.34, y: 0),
                                                      endControlPoint: .init(x: 0.25, y: 1))
    static let contact = lastLanding + 0.16
    private static let settled = contact + 0.24
    static let duration = contact + 0.58
    let time: Double

    struct Flight {
        let scale: Double
        let angle: Double
        let offset: CGSize
        let opacity: Double
    }

    private func progress(from start: Double, to end: Double) -> Double {
        min(1, max(0, (time - start) / (end - start)))
    }

    private func smooth(_ value: Double) -> Double {
        value * value * (3 - 2 * value)
    }

    func flight(index: Int, anchor: UnitPoint) -> Flight {
        let start = Self.stagger * Double(index)
        let phase = progress(from: start, to: start + Self.flightDuration)
        let travel = Self.flightCurve.value(at: phase)
        let remaining = 1 - travel
        // Let each petal unfurl slightly past its final size, then settle flush.
        let unfurl = smooth(min(1, phase / 0.74))
        let settle = smooth(max(0, (phase - 0.74) / 0.26))
        let scale = 0.30 + 0.75 * unfurl - 0.05 * settle
        // Clockwise spiral around the keyhole. Each petal also turns about its
        // own center, independently of the direction it travels.
        let dx = anchor.x - 0.5
        let dy = anchor.y - 589.0 / 1024
        let orbit = -(2.20 + 0.09 * Double(index % 3)) * remaining
        let radial = 1 + (1.18 + 0.12 * Double(index % 2)) * remaining
        let horizontalOffset = radial * (dx * cos(orbit) - dy * sin(orbit)) - dx
        let verticalOffset = radial * (dx * sin(orbit) + dy * cos(orbit)) - dy
        return Flight(scale: scale,
                      angle: orbit - 0.85 * (1 - unfurl),
                      offset: CGSize(width: horizontalOffset, height: verticalOffset),
                      opacity: smooth(min(1, phase / 0.20)))
    }

    var reveal: Double { smooth(progress(from: Self.contact - 0.65, to: Self.contact - 0.29)) }
    var swing: Double { 1 - smooth(progress(from: Self.contact - 0.37, to: Self.contact - 0.11)) }
    var lift: Double {
        let fall = progress(from: Self.lastLanding, to: Self.contact)
        let rebound = progress(from: Self.contact, to: Self.settled)
        return 0.13 * (1 - fall * fall) + 0.017 * sin(.pi * rebound) * (1 - rebound)
    }

    var compression: Double {
        let pulse = progress(from: Self.contact, to: Self.settled)
        return 1 - 0.032 * sin(2 * .pi * pulse) * (1 - pulse)
    }

    // The light catches the crown at contact, then crosses the flower once.
    // It travels in artboard coordinates, independent of screen size.
    var reflection: Double? {
        let position = progress(from: Self.contact - 0.17, to: Self.duration)
        guard position > 0, position < 1 else { return nil }
        return -0.07 + 1.64 * position
    }
}

private struct FlowerArtwork: View {
    let side: CGFloat
    let time: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let motion = FlowerMotion(time: time)
        let finish = FlowerFinish(side: side, dark: scheme == .dark,
                                  glossy: !reduceTransparency && contrast == .standard,
                                  reflection: motion.reflection)
        ZStack {
            FlowerLayer.shackle
                .artwork(finish)
                .rotationEffect(.degrees(-21 * motion.swing), anchor: UnitPoint(x: 0.325, y: 0.44))
                .offset(y: side * (0.25 * (1 - motion.reveal) - motion.lift))
                .opacity(motion.reveal)

            ForEach(FlowerLayer.petals.indices, id: \.self) { index in
                let petal = FlowerLayer.petals[index]
                let anchor = petal.anchor
                let flight = motion.flight(index: index, anchor: anchor)
                petal.artwork(finish)
                    .scaleEffect(flight.scale, anchor: anchor)
                    .rotationEffect(.radians(flight.angle), anchor: anchor)
                    .offset(x: side * flight.offset.width, y: side * flight.offset.height)
                    .opacity(flight.opacity)
            }
        }
        .frame(width: side, height: side)
        .scaleEffect(motion.compression, anchor: UnitPoint(x: 0.5, y: 0.58))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct FlowerFinish {
    let side: CGFloat
    let dark: Bool
    let glossy: Bool
    let reflection: Double?

    /// Each curved surface catches a slightly different angle of the same light.
    func glint(at position: Double, around center: UnitPoint) -> LinearGradient {
        let angle = 1.04 + (center.x - 0.5) * 0.42
        let normal = UnitPoint(x: cos(angle), y: sin(angle))
        let distance = position - 0.51 * center.x - 0.86 * center.y
        func point(_ offset: Double) -> UnitPoint {
            UnitPoint(x: center.x + normal.x * (distance + offset),
                      y: center.y + normal.y * (distance + offset))
        }
        return LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.10), location: 0.39),
            .init(color: .white.opacity(dark ? 0.28 : 0.36), location: 0.54),
            .init(color: .white.opacity(0.07), location: 0.62),
            .init(color: .clear, location: 1)
        ], startPoint: point(-0.15), endPoint: point(0.12))
    }
}

struct FlowerLayer: Shape {
    let colors: [Color]
    let outline: Path

    var anchor: UnitPoint {
        let bounds = outline.boundingRect
        return UnitPoint(x: bounds.midX / 1024, y: bounds.midY / 1024)
    }

    func path(in rect: CGRect) -> Path {
        outline.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 1024, y: rect.height / 1024))
    }

    @ViewBuilder
    func artwork(_ finish: FlowerFinish) -> some View {
        let bounds = outline.boundingRect
        let top = UnitPoint(x: 0.5, y: bounds.minY / 1024)
        let bottom = UnitPoint(x: 0.5, y: bounds.maxY / 1024)
        let base = LinearGradient(colors: colors, startPoint: top, endPoint: bottom)
        if finish.glossy {
            let side = finish.side
            // Inside bevel and reflection follow each original path, including the keyhole.
            let rim = LinearGradient(colors: [.white.opacity(0.72), .white.opacity(0.10),
                                              .black.opacity(0.12), .white.opacity(0.38)],
                                     startPoint: top, endPoint: bottom)
            fill(base.shadow(.inner(color: .white.opacity(finish.dark ? 0.38 : 0.50),
                                    radius: side * 0.009, x: side * 0.003, y: side * 0.007)))
                .stroke(rim, lineWidth: side / 275)
                .overlay {
                    if let position = finish.reflection {
                        fill(finish.glint(at: position, around: anchor))
                    }
                }
                .shadow(color: colors[1].opacity(finish.dark ? 0.22 : 0.15),
                        radius: side * 0.032, y: side * 0.021)
        } else {
            fill(base)
        }
    }

    // Bézier coordinates in the 1024-point artboard of AppIcon.icon/Assets.
    static let shackle = FlowerLayer(
        colors: [Color(red: 0.2823, green: 0.3294, blue: 0.7804), Color(red: 0.5333, green: 0.6863, blue: 1)],
        outline: Path { path in
            path.move(to: .init(x: 287, y: 455))
            path.addArc(center: .init(x: 512, y: 297), radius: 225, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            path.addLine(to: .init(x: 737, y: 455))
            path.addLine(to: .init(x: 646, y: 455))
            path.addArc(center: .init(x: 512, y: 297), radius: 134, startAngle: .zero, endAngle: .degrees(-180), clockwise: true)
            path.addLine(to: .init(x: 378, y: 455))
            path.closeSubpath()
        }
    )

    static let petals: [FlowerLayer] = [
        FlowerLayer( // Coral
            colors: [Color(red: 1, green: 0.5412, blue: 0), Color(red: 1, green: 0.1569, blue: 0.2941)],
            outline: Path { path in
                path.move(to: .init(x: 324.617, y: 401.617))
                path.addCurve(to: .init(x: 430.795, y: 546.228), control1: .init(x: 337.335, y: 450.782), control2: .init(x: 376.549, y: 506.186))
                path.addCurve(to: .init(x: 473.03, y: 602.268), control1: .init(x: 435.924, y: 570.542), control2: .init(x: 451.702, y: 590.927))
                path.addLine(to: .init(x: 472.443, y: 604.894))
                path.addCurve(to: .init(x: 247, y: 589), control1: .init(x: 391.479, y: 630.931), control2: .init(x: 301.371, y: 621.021))
                path.addCurve(to: .init(x: 324.617, y: 401.617), control1: .init(x: 109.603, y: 543.153), control2: .init(x: 195.044, y: 336.882))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Amber
            colors: [Color(red: 1, green: 0.8118, blue: 0), Color(red: 1, green: 0.4118, blue: 0)],
            outline: Path { path in
                path.move(to: .init(x: 512, y: 324))
                path.addCurve(to: .init(x: 481.301, y: 451.934), control1: .init(x: 492.638, y: 356.875), control2: .init(x: 481.361, y: 402.816))
                path.addCurve(to: .init(x: 429, y: 529), control1: .init(x: 450.644, y: 464.087), control2: .init(x: 429, y: 494.016))
                path.addCurve(to: .init(x: 430.795, y: 546.228), control1: .init(x: 429, y: 534.908), control2: .init(x: 429.617, y: 540.671))
                path.addCurve(to: .init(x: 324.617, y: 401.617), control1: .init(x: 376.549, y: 506.186), control2: .init(x: 337.335, y: 450.782))
                path.addCurve(to: .init(x: 512, y: 324), control1: .init(x: 259.882, y: 272.044), control2: .init(x: 466.153, y: 186.603))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Lime
            colors: [Color(red: 0.7961, green: 0.949, blue: 0), Color(red: 0.1961, green: 0.7882, blue: 0.3647)],
            outline: Path { path in
                path.move(to: .init(x: 699.383, y: 401.617))
                path.addCurve(to: .init(x: 578.391, y: 479.339), control1: .init(x: 659.3, y: 411.986), control2: .init(x: 615.069, y: 439.966))
                path.addCurve(to: .init(x: 512, y: 446), control1: .init(x: 563.327, y: 459.074), control2: .init(x: 539.19, y: 446))
                path.addCurve(to: .init(x: 481.301, y: 451.934), control1: .init(x: 501.144, y: 446), control2: .init(x: 490.775, y: 448.084))
                path.addCurve(to: .init(x: 512, y: 324), control1: .init(x: 481.361, y: 402.816), control2: .init(x: 492.638, y: 356.875))
                path.addCurve(to: .init(x: 699.383, y: 401.617), control1: .init(x: 557.847, y: 186.603), control2: .init(x: 764.118, y: 272.044))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Jade
            colors: [Color(red: 0, green: 0.898, blue: 0.5451), Color(red: 0, green: 0.6706, blue: 0.6118)],
            outline: Path { path in
                path.move(to: .init(x: 777, y: 589))
                path.addCurve(to: .init(x: 587.218, y: 564.037), control1: .init(x: 730.515, y: 561.623), control2: .init(x: 657.909, y: 550.409))
                path.addCurve(to: .init(x: 595, y: 529), control1: .init(x: 592.224, y: 553.409), control2: .init(x: 595, y: 541.529))
                path.addCurve(to: .init(x: 578.391, y: 479.339), control1: .init(x: 595, y: 510.351), control2: .init(x: 588.849, y: 493.138))
                path.addCurve(to: .init(x: 699.383, y: 401.617), control1: .init(x: 615.069, y: 439.966), control2: .init(x: 659.3, y: 411.986))
                path.addCurve(to: .init(x: 777, y: 589), control1: .init(x: 828.956, y: 336.882), control2: .init(x: 914.397, y: 543.153))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Lagoon
            colors: [Color(red: 0, green: 0.8392, blue: 0.8941), Color(red: 0, green: 0.5098, blue: 0.9765)],
            outline: Path { path in
                path.move(to: .init(x: 777, y: 589))
                path.addCurve(to: .init(x: 699.383, y: 776.383), control1: .init(x: 914.397, y: 634.847), control2: .init(x: 828.956, y: 841.118))
                path.addCurve(to: .init(x: 551.816, y: 606.055), control1: .init(x: 683.622, y: 715.459), control2: .init(x: 627.176, y: 644.953))
                path.addLine(to: .init(x: 550.97, y: 602.268))
                path.addCurve(to: .init(x: 587.218, y: 564.037), control1: .init(x: 566.834, y: 593.832), control2: .init(x: 579.627, y: 580.394))
                path.addCurve(to: .init(x: 777, y: 589), control1: .init(x: 657.909, y: 550.409), control2: .init(x: 730.515, y: 561.623))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Blue
            colors: [Color(red: 0.2784, green: 0.5137, blue: 1), Color(red: 0.2039, green: 0.2, blue: 0.9294)],
            outline: Path { path in
                path.move(to: .init(x: 699.383, y: 776.383))
                path.addCurve(to: .init(x: 512, y: 854), control1: .init(x: 764.118, y: 905.956), control2: .init(x: 557.847, y: 991.397))
                path.addCurve(to: .init(x: 542.601, y: 714), control1: .init(x: 532.943, y: 818.439), control2: .init(x: 544.428, y: 767.59))
                path.addLine(to: .init(x: 554, y: 714))
                path.addCurve(to: .init(x: 571, y: 692), control1: .init(x: 568, y: 714), control2: .init(x: 573.667, y: 706.667))
                path.addLine(to: .init(x: 551.816, y: 606.055))
                path.addCurve(to: .init(x: 699.383, y: 776.383), control1: .init(x: 627.176, y: 644.953), control2: .init(x: 683.622, y: 715.459))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Iris
            colors: [Color(red: 0.6863, green: 0.251, blue: 1), Color(red: 0.2549, green: 0.3098, blue: 0.9412)],
            outline: Path { path in
                path.move(to: .init(x: 453, y: 692))
                path.addCurve(to: .init(x: 470, y: 714), control1: .init(x: 450.333, y: 706.667), control2: .init(x: 456, y: 714))
                path.addLine(to: .init(x: 542.601, y: 714))
                path.addCurve(to: .init(x: 512, y: 854), control1: .init(x: 544.428, y: 767.59), control2: .init(x: 532.943, y: 818.439))
                path.addCurve(to: .init(x: 324.617, y: 776.383), control1: .init(x: 466.153, y: 991.397), control2: .init(x: 259.882, y: 905.956))
                path.addCurve(to: .init(x: 453.515, y: 689.691), control1: .init(x: 367.651, y: 765.25), control2: .init(x: 415.466, y: 733.818))
                path.closeSubpath()
            }
        ),
        FlowerLayer( // Rose
            colors: [Color(red: 1, green: 0.1765, blue: 0.4706), Color(red: 0.7765, green: 0.2314, blue: 0.8823)],
            outline: Path { path in
                path.move(to: .init(x: 472.443, y: 604.894))
                path.addLine(to: .init(x: 453.515, y: 689.691))
                path.addCurve(to: .init(x: 324.617, y: 776.383), control1: .init(x: 415.466, y: 733.818), control2: .init(x: 367.651, y: 765.25))
                path.addCurve(to: .init(x: 247, y: 589), control1: .init(x: 195.044, y: 841.118), control2: .init(x: 109.603, y: 634.847))
                path.addCurve(to: .init(x: 472.443, y: 604.894), control1: .init(x: 301.371, y: 621.021), control2: .init(x: 391.479, y: 630.931))
                path.closeSubpath()
            }
        ),
    ]
}
