import AVFoundation
import Synchronization
import UniformTypeIdentifiers

/// The asset writer sends fragmented MPEG-4 to its delegate. No movie URL is created.
/// All encoder operations run on the camera's serial queue.
final class CameraMovie {
    private let encoder = AVAssetWriter(contentType: .mpeg4Movie)
    private let video: AVAssetWriterInput.SampleBufferReceiver
    private let audio: AVAssetWriterInput.SampleBufferReceiver
    private let segments: MovieSegments
    private var startTime: CMTime?
    private var hasAudio = false
    private var hasVideo = false
    private var finishing = false

    convenience init(destination: VaultMediaWriter, videoOutput: AVCaptureVideoDataOutput,
         audioOutput: AVCaptureAudioDataOutput, angle: CGFloat) throws {
        guard let videoSettings = videoOutput.recommendedVideoSettingsForAssetWriter(writingTo: .mp4),
              let audioSettings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) else {
            throw CameraFailure.recording
        }
        try self.init(destination: destination, videoSettings: videoSettings, audioSettings: audioSettings, angle: angle)
    }

    init(destination: VaultMediaWriter, videoSettings: [String: Any], audioSettings: [String: Any], angle: CGFloat) throws {
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.transform = CGAffineTransform(rotationAngle: angle * .pi / 180)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        segments = MovieSegments(destination: destination)
        encoder.delegate = segments
        encoder.outputFileTypeProfile = .mpeg4AppleHLS
        encoder.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        encoder.initialSegmentStartTime = .zero
        guard encoder.canAdd(videoInput) else { throw CameraFailure.recording }
        video = encoder.inputReceiver(for: videoInput)
        guard encoder.canAdd(audioInput) else { throw CameraFailure.recording }
        audio = encoder.inputReceiver(for: audioInput)
        try encoder.start()
    }

    func append(_ sample: CMSampleBuffer, isVideo: Bool) throws {
        guard !finishing else { return }
        guard !segments.failed, encoder.status == .writing else { throw CameraFailure.recording }
        let timestamp = sample.presentationTimeStamp
        guard sample.dataReadiness == .ready, timestamp.isNumeric else { return }
        if startTime == nil, isVideo {
            encoder.startSession(atSourceTime: timestamp)
            startTime = timestamp
        }
        guard let startTime, timestamp >= startTime else { return }
        // Never queue live frames in memory while the encoder is backpressured.
        // A fresh descriptor is handed off exactly once on the serial capture queue.
        // Core Media retains the backing buffers, which we never mutate after capture.
        nonisolated(unsafe) let copy = try CMSampleBuffer(copying: sample)
        let buffer = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer: copy)
        if isVideo {
            if try video.appendImmediately(buffer) { hasVideo = true }
        } else {
            if try audio.appendImmediately(buffer) { hasAudio = true }
        }
    }

    func finish(completion: @escaping @Sendable () -> Void) throws {
        guard !finishing, hasVideo, hasAudio, !segments.failed, encoder.status == .writing else {
            throw CameraFailure.recording
        }
        finishing = true
        video.finish()
        audio.finish()
        encoder.finishWriting(completionHandler: completion)
    }

    func completedMovie() throws -> VaultMediaWriter {
        guard encoder.status == .completed, segments.isComplete else { throw CameraFailure.recording }
        return segments.destination
    }

    func cancel() {
        segments.destination.cancel()
        if encoder.status == .writing && !finishing { encoder.cancelWriting() }
    }
}

/// AVFoundation invokes segment callbacks on its own queue. Encrypt in the callback
/// so no unencrypted data accumulates between the encoder and the vault writer.
private final class MovieSegments: NSObject, AVAssetWriterDelegate {
    let destination: VaultMediaWriter
    private enum Phase { case awaitingHeader, awaitingMedia, writing, failed }
    private let phase = Mutex(Phase.awaitingHeader)

    init(destination: VaultMediaWriter) {
        self.destination = destination
    }

    var failed: Bool { phase.withLock { $0 == .failed } }
    var isComplete: Bool { phase.withLock { $0 == .writing } }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType) {
        phase.withLock { state in
            guard state != .failed else { return }
            do {
                guard !data.isEmpty, segmentType == (state == .awaitingHeader ? .initialization : .separable) else {
                    throw CameraFailure.recording
                }
                try destination.append(data)
                state = state == .awaitingHeader ? .awaitingMedia : .writing
            } catch {
                state = .failed
                destination.cancel()
            }
        }
    }
}
