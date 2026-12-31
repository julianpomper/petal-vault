import SwiftUI

enum VaultEntryStage {
    case welcome, guide, protection, recovery, creation, biometrics, ready, login

    var portraitMark: CGFloat {
        switch self {
        case .welcome, .ready: 320
        case .guide: 250
        case .protection: 222
        case .recovery: 148
        case .creation: 96
        case .biometrics: 220
        case .login: 150
        }
    }

    var portraitHeight: CGFloat {
        switch self {
        case .welcome, .ready: 600
        case .guide, .protection, .recovery: 700
        case .creation: 730
        case .biometrics: 650
        case .login: 610
        }
    }
}

/// The mark and the controls keep their identity when a window resizes or the
/// hinge moves. Only the controls scroll, so a partially open display never
/// needs to carry a password field or a primary button across its fold.
struct VaultEntryLayout<Content: View>: View {
    let stage: VaultEntryStage
    var keyProgress = 0
    var biometricSymbol = "person.badge.key"
    @ViewBuilder var content: Content
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { proxy in
            let regions = MediaRegions(proxy)
            let shortLandscape = verticalSize == .compact || proxy.size.height <= 420
            let wide = shortLandscape
                ? proxy.size.width >= (typeSize.isAccessibilitySize ? 780 : 620)
                : horizontalSize == .regular && proxy.size.width >= (typeSize.isAccessibilitySize ? 920 : 680)
            let beside = regions.divided ? regions.controls.minX > 0 : wide
            let expanded = beside || regions.divided
            let height = availableHeight(proxy.size.height, expanded: expanded)
            let width = regions.divided ? proxy.size.width : min(proxy.size.width, 1100)
            let mark = markHeight(height)
            let artWidth = regions.divided ? regions.media.width : width * (shortLandscape ? 0.34 : 0.46)
            let artHeight = regions.divided ? regions.media.height : mark
            let gap = max(0, beside ? regions.controls.minX - regions.media.maxX
                                    : regions.controls.minY - regions.media.maxY)
            let layout = beside ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap))
            layout {
                illustration(expanded: expanded, mark: mark)
                    .frame(width: beside ? artWidth : nil, height: beside ? nil : artHeight)
                controls(expanded: expanded)
            }
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func availableHeight(_ height: CGFloat, expanded: Bool) -> CGFloat {
        expanded || typeSize > .large ? height : min(height, stage.portraitHeight)
    }

    private func markHeight(_ height: CGFloat) -> CGFloat {
        // Leave the entire short window to the form when a keyboard is onscreen.
        guard height > 300 else { return 0 }
        let fraction: CGFloat
        switch stage {
        case _ where typeSize.isAccessibilitySize: fraction = 0.15
        case .welcome, .ready: fraction = 0.54
        case .guide: fraction = 0.36
        case .protection, .biometrics: fraction = 0.31
        default: fraction = 0.25
        }
        return min(stage.portraitMark, height * fraction)
    }

    private func illustration(expanded: Bool, mark: CGFloat) -> some View {
        Group {
            switch stage {
            case .creation:
                SetupKeyIllustration(progress: keyProgress)
                    .frame(maxWidth: 340, maxHeight: expanded ? 340 : mark)
            case .biometrics:
                SetupBiometricIllustration(symbol: biometricSymbol)
                    .frame(maxWidth: 340, maxHeight: expanded ? 340 : mark)
            case .guide, .protection:
                VaultIllustration(scene: stage == .guide ? .media : .protection)
                    .frame(maxWidth: 450, maxHeight: expanded ? 350 : mark)
            case .login, .recovery:
                PetalIndicator(mode: .locked)
                    .frame(maxWidth: 340, maxHeight: expanded ? 340 : mark)
            case .welcome, .ready:
                let side: CGFloat = expanded ? 450 : mark
                VaultFlower(blooms: true)
                    .frame(maxWidth: side, maxHeight: side)
            }
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controlSpacing: CGFloat {
        switch stage {
        case .protection, .creation: 12
        case .recovery: 16
        default: 22
        }
    }

    private func controls(expanded: Bool) -> some View {
        ScrollView {
            VStack(spacing: controlSpacing) {
                content
            }
            .frame(maxWidth: 424)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(expanded ? .center : .top, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        // Start a new step at its heading even when the previous step scrolled.
        .id(stage)
    }
}
