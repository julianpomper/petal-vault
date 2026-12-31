import AVFoundation
import UIKit

enum CapturedMedia: Sendable {
    case image(UIImage)
    case video(VaultMediaWriter)
}

enum CameraFailure: LocalizedError {
    case unavailable, interrupted, microphone, recording

    var errorDescription: String? {
        switch self {
        case .unavailable:
            #if targetEnvironment(macCatalyst)
            String(localized: "The camera is unavailable. Check camera access in System Settings and try again.", comment: "Mac capture permission error.")
            #else
            String(localized: "The camera is unavailable. Check camera access in Settings and try again.", comment: "Camera setup or still photo failed")
            #endif
        case .interrupted:
            String(localized: "Capture was interrupted. The unfinished recording was discarded.", comment: "Camera interruption alert")
        case .microphone:
            #if targetEnvironment(macCatalyst)
            String(localized: "Allow microphone access in System Settings to record video with sound. You can still take photos.", comment: "Mac capture permission error.")
            #else
            String(localized: "Allow microphone access in Settings to record video with sound. You can still take photos.", comment: "Microphone permission denied")
            #endif
        case .recording:
            String(localized: "Couldn’t record this video. Check available storage and try again.", comment: "Video encoding or encrypted storage failed")
        }
    }
}

/// Session mutations and both sample delegates share the same serial queue.
/// The preview layer only connects to the session before the session is started.
final class CameraCapture: NSObject, @unchecked Sendable {
    enum Event: Sendable {
        case ready(deviceID: String, canSwitch: Bool)
        case recording
        case captured(CapturedMedia)
        case failure(CameraFailure)
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.pomper.PetalVault.camera", qos: .userInitiated)
    private let photo = AVCapturePhotoOutput()
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private var cameraInput: AVCaptureDeviceInput?
    private var movie: CameraMovie?
    private var callback: (@MainActor @Sendable (Event) -> Void)?

    func start(onEvent: @escaping @MainActor @Sendable (Event) -> Void) {
        queue.async { [self] in
            callback = onEvent
            do {
                guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                      let device = initialCamera else {
                    throw CameraFailure.unavailable
                }
                try configure {
                    if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
                    try installCamera(device)
                    guard session.canAddOutput(photo) else { throw CameraFailure.unavailable }
                    session.addOutput(photo)
                    guard session.canAddOutput(video) else { throw CameraFailure.unavailable }
                    session.addOutput(video)
                    video.alwaysDiscardsLateVideoFrames = true
                }
                session.startRunning()
                guard session.isRunning else { throw CameraFailure.unavailable }
                ready(device)
            } catch {
                send(.failure(.unavailable))
            }
        }
    }

    private func configure(_ changes: () throws -> Void) rethrows {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try changes()
    }

    private var initialCamera: AVCaptureDevice? {
        #if targetEnvironment(macCatalyst)
        AVCaptureDevice.default(for: .video)
        #else
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        #endif
    }

    // Include attached cameras on iPad and Mac. Only switch on explicit input.
    private func nextCamera(after device: AVCaptureDevice) -> AVCaptureDevice? {
        let choices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
        guard choices.count > 1, let index = choices.firstIndex(where: { $0.uniqueID == device.uniqueID }) else { return nil }
        return choices[(index + 1) % choices.count]
    }

    private func installCamera(_ device: AVCaptureDevice) throws {
        let input = try AVCaptureDeviceInput(device: device)
        if let cameraInput { session.removeInput(cameraInput) }
        guard session.canAddInput(input) else { throw CameraFailure.unavailable }
        session.addInput(input)
        cameraInput = input
    }

    private func ready(_ device: AVCaptureDevice) {
        let other = nextCamera(after: device)
        send(.ready(deviceID: device.uniqueID, canSwitch: other != nil))
    }

    func switchCamera() {
        queue.async { [self] in
            guard callback != nil, movie == nil, let cameraInput else { return }
            guard let device = nextCamera(after: cameraInput.device) else {
                ready(cameraInput.device)
                return
            }
            do {
                try configure { try installCamera(device) }
                ready(device)
            } catch {
                send(.failure(.unavailable))
            }
        }
    }

    func capturePhoto(angle: CGFloat) {
        queue.async { [self] in
            guard callback != nil, let connection = photo.connection(with: .video), connection.isActive else {
                send(.failure(.unavailable))
                return
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            photo.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func record(into destination: VaultMediaWriter, angle: CGFloat) {
        queue.async { [self] in
            do {
                guard callback != nil, session.isRunning, movie == nil,
                      AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                      let microphone = AVCaptureDevice.default(for: .audio) else {
                    throw CameraFailure.recording
                }
                try configure {
                    let input = try AVCaptureDeviceInput(device: microphone)
                    guard session.canAddInput(input) else { throw CameraFailure.recording }
                    session.addInput(input)
                    guard session.canAddOutput(audio) else { throw CameraFailure.recording }
                    session.addOutput(audio)
                }
                movie = try CameraMovie(destination: destination, videoOutput: video,
                                        audioOutput: audio, angle: angle)
                video.setSampleBufferDelegate(self, queue: queue)
                audio.setSampleBufferDelegate(self, queue: queue)
                send(.recording)
            } catch {
                destination.cancel()
                send(.failure(.recording))
            }
        }
    }

    func endRecording() {
        queue.async { [self] in
            guard let movie else { return }
            do {
                try movie.finish { [weak self] in
                    self?.queue.async { [weak self] in self?.deliverMovie() }
                }
            } catch {
                discardRecording()
            }
        }
    }

    private func deliverMovie() {
        guard let movie else { return }
        do {
            let result = try movie.completedMovie()
            self.movie = nil
            send(.captured(.video(result)))
        } catch {
            discardRecording()
        }
    }

    private func discardRecording() {
        movie?.cancel()
        movie = nil
        send(.failure(.recording))
    }

    private func send(_ event: Event) {
        guard let callback else { return }
        DispatchQueue.main.async { callback(event) }
    }

    func stop() {
        queue.async { [self] in
            callback = nil
            video.setSampleBufferDelegate(nil, queue: nil)
            audio.setSampleBufferDelegate(nil, queue: nil)
            movie?.cancel()
            movie = nil
            session.stopRunning()
        }
    }
}

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        do {
            try movie?.append(sample, isVideo: output === video)
        } catch {
            discardRecording()
        }
    }
}

extension CameraCapture: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = error == nil ? photo.fileDataRepresentation().flatMap { UIImage(data: $0) } : nil
        queue.async { [self] in
            if let image { send(.captured(.image(image))) }
            else { send(.failure(.unavailable)) }
        }
    }
}
