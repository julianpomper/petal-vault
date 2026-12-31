import SwiftUI

struct SecureMediaViewer: View {
    let authorization: ContentViewModel.AuthorizedFile
    let dismiss: () -> Void
    @ObservedObject private var lifecycle = AppSecurityManager.shared
    @Environment(\.isSceneCaptured) private var captured
    @State private var photoOwner = UUID()
    @State private var photo: UIImage?
    @State private var revoked = false
    @State private var failure: String?

    var body: some View {
        GeometryReader { geometry in
            let regions = MediaRegions(geometry)
            let headerHeight = regions.divided ? 0.0 : min(geometry.size.height, 56.0)
            let canvas = regions.media.insetBy(dx: 0, dy: headerHeight / 2)
                .offsetBy(dx: 0, dy: headerHeight / 2)
            ZStack {
                Color.black.ignoresSafeArea()
                mediaContent
                    .clipped()
                    .placed(in: canvas)
                if regions.divided {
                    VStack(spacing: 18) {
                        Image(systemName: "lock.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(authorization.file.title).font(.title2.bold())
                        closeButton
                    }
                    .placed(in: regions.controls)
                } else {
                    Text(authorization.file.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .lineLimit(1)
                        .padding(.horizontal, 60)
                        .frame(maxWidth: .infinity, minHeight: headerHeight)
                        .overlay(alignment: .leading) { closeButton.padding(.leading, 8) }
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .overlay {
            if authorization.reader.metadata.type == .image && photo == nil && failure == nil {
                PrivacyShield().ignoresSafeArea().accessibilityLabel("Opening item…")
            }
        }
        .task {
            let reader = authorization.reader
            guard reader.metadata.type != .video else { return }
            defer { reader.close() }
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try reader.decodePhoto()
                }.value
                try Task.checkCancellation()
                guard !revoked, !lifecycle.isLocked, !captured else { return }
                try lifecycle.beginPhoto(photoOwner)
                photo = image
            } catch is CancellationError {
                dismiss()
            } catch {
                failure = ContentViewModel.description(for: error)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { event in
            guard let scene = event.object as? UIWindowScene, scene.session.role == .windowApplication else { return }
            clearMedia()
            dismiss()
        }
        // AVKit temporarily hides the inline host when it goes full screen.
        // SecureVideoPlayer owns teardown on removal and scene deactivation.
        .onDisappear {
            if authorization.reader.metadata.type == .image { clearMedia() }
        }
        .onChange(of: lifecycle.isLocked) { _, locked in
            if locked { clearMedia(); dismiss() }
        }
        .onChange(of: captured) { _, active in
            if active { clearMedia(); dismiss() }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAction(.escape) { clearMedia(); dismiss() }
        .privacySensitive()
    }

    private var closeButton: some View {
        Button {
            clearMedia()
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.headline)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(Text("Close", comment: "Dismiss the secure media viewer"))
    }

    private var mediaContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if revoked || captured || lifecycle.isLocked {
                Color.black
            } else if let failure {
                ContentUnavailableView {
                    Label {
                        Text("Item unavailable", comment: "Viewer heading for a photo or video that cannot be displayed")
                    } icon: { Image(systemName: "exclamationmark.triangle") }
                } description: {
                    Text(failure)
                }
            } else if authorization.reader.metadata.type == .video {
                SecureVideoPlayer(reader: authorization.reader) {
                    guard !revoked, !captured, !lifecycle.isLocked else { return }
                    failure = String(localized: "This video can’t be played. It may be damaged or in an unsupported format.", comment: "Playback error for an unreadable video")
                }
            } else if let photo {
                ZoomableImageView(image: photo) {
                    lifecycle.endPhoto(photoOwner)
                    self.photo = nil
                    failure = String(localized: "This image can’t be displayed.", comment: "Invalid photo data in viewer")
                }
            }
        }
    }

    private func clearMedia() {
        revoked = true
        lifecycle.endPhoto(photoOwner)
        authorization.reader.close()
        photo = nil
    }
}

extension VaultMediaReader {
    /// Decode once at display resolution and release the compressed photo and key.
    func decodePhoto() throws -> UIImage {
        guard metadata.type == .image, let length = Int(exactly: byteCount) else {
            throw SecurityError.decryptionFailed
        }
        try VaultMediaValidation.checkPhotoLength(byteCount)
        var bytes = Data()
        bytes.reserveCapacity(length)
        defer { bytes.resetBytes(in: bytes.indices) }
        while bytes.count < length {
            try Task.checkCancellation()
            bytes.append(try read(offset: Int64(bytes.count), count: min(length - bytes.count, VaultStreamCipher.segmentSize)))
        }
        return try VaultMediaValidation.decodePhoto(bytes)
    }
}
