import AVFoundation
import SwiftUI

struct CameraView: View {
    @ObservedObject var viewModel: ContentViewModel
    let onCapture: (CapturedMedia) -> Void

    @ObservedObject private var lifecycle = AppSecurityManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera = CameraCapture()
    @State private var deviceID: String?
    @State private var canSwitch = false
    @State private var captureAngle: CGFloat = 0
    @State private var failure: CameraFailure?
    @State private var phase = Phase.waitingForActivation
    @State private var previewing = false
    @State private var confirmingDiscard = false

    private enum Phase: Equatable {
        case waitingForActivation, busy, ready, startingRecording, recording(Date), saving, closed
    }

    private var waitingForPreview: Bool {
        phase == .ready && scenePhase == .active && !previewing
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !captured && !lifecycle.isLocked && phase != .closed {
                GeometryReader { geometry in
                    let regions = MediaRegions(geometry)
                    CameraPreview(session: camera.session, deviceID: deviceID, captureAngle: $captureAngle,
                                  previewing: $previewing)
                        .accessibilityHidden(true)
                        .accessibilityIgnoresInvertColors()
                        .placed(in: regions.media)
                    if phase == .waitingForActivation || phase == .busy || phase == .saving || waitingForPreview {
                        ProgressView().progressViewStyle(PetalProgressStyle()).placed(in: regions.media)
                    }
                    controls(side: regions.controls.width > regions.controls.height && regions.controls.height >= 240)
                        .placed(in: regions.controls)
                }
            }
        }
        .preferredColorScheme(.dark)
        .privacySensitive()
        .interactiveDismissDisabled()
        .task(id: scenePhase) {
            guard scenePhase == .active, phase == .waitingForActivation else { return }
            do { try await lifecycle.waitForActivation() } catch { return }
            guard phase == .waitingForActivation, lifecycle.recordActivity() else { return }
            phase = .busy
            camera.start { event in receive(event) }
        }
        // A running session alone doesn't mean the layer has a usable picture.
        .task(id: waitingForPreview) {
            guard waitingForPreview else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if waitingForPreview { fail(.unavailable) }
        }
        .onDisappear { close() }
        .onChange(of: lifecycle.isLocked) { _, locked in if locked { close() } }
        .onChange(of: captured) { _, active in if active { close() } }
        .onChange(of: scenePhase) { _, state in
            if state == .background { close() }
            if state == .inactive {
                switch phase {
                case .startingRecording, .recording: fail(.interrupted)
                default: break
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification, object: camera.session)
            .receive(on: DispatchQueue.main)) { _ in
            fail(.interrupted)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification, object: camera.session)
            .receive(on: DispatchQueue.main)) { _ in
            fail(.unavailable)
        }
        .alert("Camera", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { if phase == .closed { dismiss() } }
        } message: { Text(failure?.localizedDescription ?? "") }
    }

    private func controls(side: Bool) -> some View {
        let axis = side ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        let buttons = side ? AnyLayout(VStackLayout(spacing: 28)) : AnyLayout(HStackLayout(spacing: 28))
        return axis {
            HStack {
                Button {
                    if case .recording = phase {
                        confirmingDiscard = true
                    } else {
                        close()
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .disabled(phase == .saving)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Text("Cancel capture", comment: "Close camera or ask before discarding a recording."))
                .confirmationDialog("Discard this recording?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                    Button("Discard Recording", role: .destructive) {
                        guard case .recording = phase else { return }
                        close()
                        dismiss()
                    }
                    Button("Keep Recording", role: .cancel) {}
                } message: {
                    Text("This recording hasn’t been saved. The camera will keep recording until you choose.", comment: "Recording continues while the discard confirmation is visible.")
                }
                Spacer()
                if canSwitch && phase == .ready && previewing {
                    Button {
                        guard lifecycle.recordActivity() else { return }
                        phase = .busy
                        camera.switchCamera()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(Text("Switch camera", comment: "Switch between available cameras"))
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            Spacer()
            if case .recording(let start) = phase {
                Text(start, style: .timer)
                    .font(.headline.monospacedDigit())
                    .padding(10)
                    .background(.black, in: Capsule())
                    .task(id: confirmingDiscard) {
                        guard !confirmingDiscard else { return }
                        // Recording is deliberate foreground activity. Never extend a locked session.
                        while !Task.isCancelled, scenePhase == .active, lifecycle.recordActivity() {
                            do { try await Task.sleep(for: .seconds(15)) } catch { break }
                        }
                    }
                Button {
                    guard lifecycle.recordActivity() else { return }
                    phase = .saving
                    camera.endRecording()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.largeTitle).frame(width: 64, height: 64)
                }
                .accessibilityLabel(Text("Stop and save video", comment: "Finish recording and save the video in the vault"))
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(.red)
            } else {
                buttons {
                    Button {
                        guard lifecycle.recordActivity() else { return }
                        phase = .saving
                        camera.capturePhoto(angle: captureAngle)
                    } label: {
                        Image(systemName: "camera.fill").frame(width: 56, height: 56)
                    }
                    .accessibilityLabel(Text("Take photo", comment: "Capture a photo and save it in the vault"))
                    .tint(.white)
                    .foregroundStyle(.black)
                    Button(action: startRecording) {
                        Image(systemName: "video.fill").frame(width: 56, height: 56)
                    }
                    .accessibilityLabel(Text("Record video", comment: "Start recording a video with sound"))
                    .tint(.red)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(phase != .ready || !previewing)
            }
        }
        .font(.title2)
        .padding()
    }

    private func startRecording() {
        guard lifecycle.recordActivity() else { return }
        phase = .busy
        Task {
            let allowed = await lifecycle.withSystemPrompt { await AVCaptureDevice.requestAccess(for: .audio) }
            guard phase != .closed else { return }
            guard allowed else {
                phase = .ready
                failure = .microphone
                return
            }
            do {
                try await lifecycle.waitForActivation()
                guard phase != .closed else { return }
                let destination = try await viewModel.makeMovieWriter()
                guard phase != .closed, scenePhase == .active, lifecycle.recordActivity() else {
                    destination.cancel()
                    fail(.interrupted)
                    return
                }
                phase = .startingRecording
                camera.record(into: destination, angle: captureAngle)
            } catch {
                fail(.recording)
            }
        }
    }

    @MainActor private func receive(_ event: CameraCapture.Event) {
        guard phase != .closed, !lifecycle.isLocked, !captured else {
            if case .captured(.video(let writer)) = event { writer.cancel() }
            return
        }
        switch event {
        case .ready(let device, let canSwitch):
            deviceID = device
            self.canSwitch = canSwitch
            phase = .ready
        case .recording:
            guard phase == .startingRecording, scenePhase == .active else {
                fail(.interrupted)
                return
            }
            phase = .recording(.now)
        case .captured(let media):
            close()
            onCapture(media)
        case .failure(let error):
            fail(error)
        }
    }

    private func fail(_ error: CameraFailure) {
        guard phase != .closed else { return }
        close()
        failure = error
    }

    private func close() {
        guard phase != .closed else { return }
        confirmingDiscard = false
        phase = .closed
        camera.stop()
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let deviceID: String?
    @Binding var captureAngle: CGFloat
    @Binding var previewing: Bool
    var onAttached: (() -> Void)? = nil

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onAttached: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let onAttached else { return }
            self.onAttached = nil
            Task { @MainActor [weak self] in
                guard self?.window != nil else { return }
                onAttached()
            }
        }

        var rotation: AVCaptureDevice.RotationCoordinator?
        var renderingObserver: NSKeyValueObservation?
        var previewObserver: NSKeyValueObservation?
        var captureObserver: NSKeyValueObservation?
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.onAttached = onAttached
        surface.preview.videoGravity = .resizeAspect
        surface.preview.session = session
        surface.renderingObserver = surface.preview.observe(\.isPreviewing, options: [.initial, .new]) { [weak surface] _, _ in
            Task { @MainActor in
                guard let surface else { return }
                previewing = surface.preview.isPreviewing
            }
        }
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        guard let deviceID, surface.rotation?.device?.uniqueID != deviceID,
              let device = AVCaptureDevice(uniqueID: deviceID) else { return }
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: surface.preview)
        surface.rotation = rotation
        surface.previewObserver = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak surface] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor in
                guard let connection = surface?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
        surface.captureObserver = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            Task { @MainActor in captureAngle = angle }
        }
    }
}
