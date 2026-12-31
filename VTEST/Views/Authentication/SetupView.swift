import SwiftUI

struct SetupView: View {
    enum Page: Hashable {
        case welcome, guide, protection, recovery, password(LossAcknowledgment)

        static let skipDestination = Page.recovery

        var next: Page {
            switch self {
            case .welcome: .guide
            case .guide: .protection
            case .protection, .recovery, .password: .recovery
            }
        }
    }

    @ObservedObject var viewModel: ContentViewModel
    @AccessibilityFocusState private var heading: Page?
    @State private var showingProtection = false
    @State private var path: [Page]

    init(viewModel: ContentViewModel, page: Page = .welcome) {
        self.viewModel = viewModel
        _path = State(initialValue: page == .welcome ? [] : [page])
    }

    var body: some View {
        NavigationStack(path: $path) {
            introduction(.welcome)
                .background { VaultEntryBackground() }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink(value: Page.skipDestination) {
                            Text("Skip", comment: "Button to skip the introduction and read the recovery warning.")
                        }
                        .accessibilityIdentifier("onboarding.skip")
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    Group {
                        switch page {
                        case .recovery:
                            RecoveryNotice(heading: $heading) { path.append(.password($0)) }
                        case .password(let acknowledgment):
                            CreateVaultForm(viewModel: viewModel, acknowledgment: acknowledgment, heading: $heading)
                                .privacySensitive()
                                .navigationBarBackButtonHidden(viewModel.isLoading)
                        default:
                            introduction(page)
                        }
                    }
                    .background { VaultEntryBackground() }
                }
        }
        .sheet(isPresented: $showingProtection) {
            NavigationStack {
                VaultProtectionDetails()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { showingProtection = false } label: {
                                Text("Done", comment: "Close the protection guide.")
                            }
                            .accessibilityIdentifier("onboarding.done")
                        }
                    }
            }
        }
        .onChange(of: path) { _, steps in heading = steps.last ?? .welcome }
    }

    private func introduction(_ page: Page) -> some View {
        let stage: VaultEntryStage = page == .welcome ? .welcome : page == .guide ? .guide : .protection
        return VaultEntryLayout(stage: stage) {
            if page == .welcome {
                VStack(spacing: 14) {
                    Text("Petal Vault", comment: "Product name on the first welcome page. Do not translate.")
                        .font(.largeTitle.bold())
                        .fontDesign(.rounded)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($heading, equals: .welcome)
                    Text("A private space for your photos and videos, encrypted on this device.", comment: "Welcome page introduction to local encrypted storage.")
                        .font(.title3)
                        .foregroundStyle(.primary.opacity(0.76))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
            } else {
                let media = page == .guide
                Group {
                    if media {
                        Text("Your private library", comment: "Title of the illustrated media import step.")
                    } else {
                        Text("How it’s protected", comment: "Title of the illustrated vault protection step.")
                    }
                }
                .font(.largeTitle.bold())
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($heading, equals: page)
                VStack(alignment: .leading, spacing: 18) {
                    if media {
                        explanation("photo.on.rectangle",
                            title: Text("Import a copy", comment: "Guide heading for the system photo picker."),
                            detail: Text("Choose photos or videos to encrypt in your vault. The originals stay in Photos.", comment: "Clarifies the separate copy left in Photos."))
                        explanation("camera.fill",
                            title: Text("Capture in the vault", comment: "Guide heading for direct capture."),
                            detail: Text("The camera saves photos and videos directly to your vault without adding them to Photos.", comment: "Explains where in-app captures are stored."))
                    } else {
                        explanation("person.badge.key",
                            title: Text("Two checks to unlock", comment: "Guide heading for the two required unlock factors."),
                            detail: unlockExplanation)
                        explanation("shield.lefthalf.filled",
                            title: Text("Post-quantum protection", comment: "Heading for the additional protection of encryption keys."),
                            detail: Text("The keys for this device’s vault have an extra layer of protection designed to resist quantum computers.", comment: "Plain-language scope of post-quantum key protection."))
                    }
                }
                if !media {
                    Button { showingProtection = true } label: {
                        Text("Learn More", comment: "Opens local details about protection and recovery limits.")
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("onboarding.learn")
                }
            }

            VStack(spacing: 20) {
                SetupProgress(stage: stage)
                NavigationLink(value: page.next) {
                    Text("Continue", comment: "Button to advance to the next illustrated step.")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glassProminent)
                .tint(.vaultAction)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(page == .welcome ? "onboarding.continue" : page == .guide ? "onboarding.next" : "onboarding.setup")
            }
            .padding(.top, page == .protection ? 0 : 8)
        }
    }

    private var unlockExplanation: Text {
        #if targetEnvironment(macCatalyst)
        Text("Unlock with your password and Touch ID. Your vault locks when you leave.", comment: "Mac guide description of required password and Touch ID.")
        #else
        Text("Unlock with your password and Face ID or Touch ID. Your vault locks when you leave.", comment: "Guide description of mandatory password and biometric checks.")
        #endif
    }

    private func explanation(_ symbol: String, title: Text, detail: Text) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .foregroundStyle(.tint)
                .frame(minWidth: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline)
                detail.foregroundStyle(.primary.opacity(0.76))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SetupProgress: View {
    let stage: VaultEntryStage

    var body: some View {
        HStack(spacing: 6) {
            ForEach([VaultEntryStage.welcome, .guide, .protection, .recovery, .creation, .biometrics, .ready], id: \.self) { step in
                Capsule()
                    .fill(stage == step ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: stage == step ? 22 : 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }
}
