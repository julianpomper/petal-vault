import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairingCode: View {
    private let image: CGImage?

    init(invitation: String) {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(invitation.utf8)
        generator.correctionLevel = "M"
        if let output = generator.outputImage {
            image = CIContext(options: [.cacheIntermediates: false]).createCGImage(output, from: output.extent)
        } else {
            image = nil
        }
    }

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(22)
                .frame(maxWidth: 306)
                .background(.white, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityIgnoresInvertColors()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("One-time pairing code", comment: "VoiceOver label, never announce the pairing secret."))
                .privacySensitive()
        } else {
            Text("Couldn’t create a code. Cancel and try again.", comment: "QR rendering failed.")
        }
    }
}

/// A black or failed preview gets one new capture session. A late timeout
/// from the discarded session must not fail the replacement.
struct ScannerAttempts {
    private(set) var current = UUID()
    private var retried = false

    mutating func retry(_ id: UUID) -> Bool {
        guard id == current, !retried else { return false }
        retried = true
        current = UUID()
        return true
    }
}

struct PairingScanner: View {
    let found: (String) -> Void
    let failed: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var attempts = ScannerAttempts()

    var body: some View {
        Group {
            if scene == .active {
                let id = attempts.current
                ScannerPreview { code in
                    guard attempts.current == id else { return }
                    found(code)
                } failed: {
                    guard scene == .active, attempts.current == id else { return }
                    if !attempts.retry(id) { failed() }
                }
                .id(id)
            } else {
                Color.black.overlay { ProgressView().tint(.white) }
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Point the camera at the other device’s QR code.", comment: "QR camera instructions."))
    }
}

private struct ScannerPreview: View {
    let found: (String) -> Void
    let failed: () -> Void
    @State private var camera = PairingCapture()
    @State private var device: String?
    @State private var rendering = false
    @State private var angle: CGFloat = 0
    @State private var running = false
    @State private var attached = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        CameraPreview(session: camera.session, deviceID: device, captureAngle: $angle,
                      previewing: $rendering, onAttached: { attached = true })
            .overlay {
                if !rendering { ProgressView().tint(.white) }
            }
            .task(id: attached) {
                guard attached, scene == .active, !running else { return }
                let lifecycle = AppSecurityManager.shared
                do { try await lifecycle.waitForActivation() } catch { return }
                guard !Task.isCancelled, scene == .active, !lifecycle.isLocked else { return }
                running = true
                camera.start { event in
                    guard running, scene == .active, !lifecycle.isLocked else { return }
                    switch event {
                    case .ready(let identifier): device = identifier
                    case .found(let code): running = false; found(code)
                    case .failed: retry()
                    }
                }
            }
            .task(id: running && !rendering) {
                guard running, !rendering else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if !rendering { retry() }
            }
            .onDisappear { running = false; camera.stop() }
    }

    private func retry() {
        guard running, scene == .active else { return }
        running = false
        camera.stop()
        failed()
    }
}

/// A metadata-only capture session. Never request an audio input or retain a frame.
private final class PairingCapture: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum Event: Sendable { case ready(String), found(String), failed }
    let session = AVCaptureSession()
    // Serialize old-session shutdown with replacement startup.
    private static let captureQueue = DispatchQueue(label: "dev.pomper.PetalVault.pair", qos: .userInitiated)
    private let queue = PairingCapture.captureQueue
    private var callback: (@MainActor @Sendable (Event) -> Void)?

    func start(_ callback: @escaping @MainActor @Sendable (Event) -> Void) {
        queue.async { [self] in
            self.callback = callback
            do {
                guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                      let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                          ?? AVCaptureDevice.default(for: .video) else { throw CameraFailure.unavailable }
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureMetadataOutput()
                try configure(input, output)
                guard output.availableMetadataObjectTypes.contains(.qr) else { throw CameraFailure.unavailable }
                output.setMetadataObjectsDelegate(self, queue: queue)
                output.metadataObjectTypes = [.qr]
                session.startRunning()
                guard session.isRunning else { throw CameraFailure.unavailable }
                let identifier = device.uniqueID
                Task { @MainActor in callback(.ready(identifier)) }
            } catch {
                self.callback = nil
                Task { @MainActor in callback(.failed) }
            }
        }
    }

    private func configure(_ input: AVCaptureDeviceInput, _ output: AVCaptureMetadataOutput) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw CameraFailure.unavailable }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw CameraFailure.unavailable }
        session.addOutput(output)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let callback, objects.count == 1,
              let value = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              value.hasPrefix("PV1:"), value.utf8.count <= 180 else { return }
        self.callback = nil
        stop()
        Task { @MainActor in callback(.found(value)) }
    }

    func stop() {
        queue.async { [self] in
            callback = nil
            if session.isRunning { session.stopRunning() }
        }
    }
}
