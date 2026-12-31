import SwiftUI

struct PrivacyShield: View {
    /// The separate inactive window must cover every pixel synchronously.
    /// No SwiftUI presentation, timers or animation during system authentication.
    static func makeLock() -> UIView {
        let cover = UIView()
        cover.backgroundColor = .black
        cover.isOpaque = true
        cover.accessibilityViewIsModal = true
        let mark = UIImageView(image: UIImage(resource: .vaultMark))
        mark.overrideUserInterfaceStyle = .dark
        mark.contentMode = .scaleAspectFit
        mark.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(mark)
        NSLayoutConstraint.activate([
            mark.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 88),
            mark.heightAnchor.constraint(equalTo: mark.widthAnchor)
        ])
        return cover
    }

    var body: some View {
        Color.black.overlay {
            PetalIndicator(mode: .waiting).frame(width: 88, height: 88)
                .environment(\.colorScheme, .dark)
        }
        .accessibilityElement(children: .ignore)
    }
}
