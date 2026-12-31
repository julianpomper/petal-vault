import AVFoundation
import AVKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VTEST

@Suite(.serialized)
struct VaultTests {
    @Test func mediaRespectsChangingFoldAndWindowBounds() {
        let flat = MediaRegions(size: CGSize(width: 951, height: 669), division: nil)
        #expect(flat.media == flat.controls)
        #expect(flat.media.size == CGSize(width: 951, height: 669))
        let book = MediaRegions(size: flat.media.size, division: CGRect(x: 468, y: 0, width: 15, height: 669))
        #expect(book.media.maxX <= 468)
        #expect(book.controls.minX >= 483)
        let table = MediaRegions(size: CGSize(width: 669, height: 951), division: CGRect(x: 0, y: 466, width: 669, height: 19))
        #expect(table.media.maxY <= 466)
        #expect(table.controls.minY >= 485)
        let window = MediaRegions(size: CGSize(width: 360, height: 500), division: CGRect(x: 470, y: 0, width: 12, height: 690))
        #expect(window.media == window.controls)
        #expect(window.media.width == 360)
    }

    @Test func zoomCannotLoseThePhotoWhenTheWindowResizes() {
        let offset = CGSize(width: 500, height: -300)
        let image = CGSize(width: 800, height: 400)
        let narrow = CGSize(width: 320, height: 640)
        #expect(PhotoPan.bounded(offset, scale: 2, image: image, viewport: narrow) == CGSize(width: 160, height: 0))
        #expect(PhotoPan.bounded(offset, scale: 1, image: image, viewport: narrow) == .zero)
        #expect(PhotoPan.bounded(offset, scale: 2, image: image, viewport: .zero) == .zero)
    }

    @Test func librarySortingIsStableAndPreservesAllItems() {
        let files = [10, 30, 30].enumerated().map { index, bytes in
            SecureFile(url: .temporaryDirectory.appending(path: String(index)), creationDate: Date(timeIntervalSince1970: Double(3 - index)),
                       fileType: .image, bytes: bytes)
        }
        #expect(LibraryOrder.newest.apply(to: files).map(\.id) == files.map(\.id))
        #expect(LibraryOrder.oldest.apply(to: files).map(\.id) == files.reversed().map(\.id))
        #expect(LibraryOrder.largest.apply(to: files).map(\.id) == [files[1].id, files[2].id, files[0].id])
    }

    @Test func petalsArriveInAVisibleSequence() {
        let midway = FlowerMotion(time: 0.5)
        let petals = (0..<8).map { midway.flight(index: $0, anchor: .topLeading) }
        #expect(petals.first?.opacity == 1)
        #expect(petals.contains { $0.opacity > 0 && $0.opacity < 1 })
        #expect(petals.filter { $0.opacity == 0 }.count >= 2)
        let landing = FlowerMotion(time: 1.1)
        #expect(landing.flight(index: 0, anchor: .topLeading).offset == .zero)
        #expect(landing.flight(index: 7, anchor: .topLeading).offset != .zero)
    }

    @Test func petalsLandBeforeTheLockCloses() {
        let contact = FlowerMotion(time: FlowerMotion.contact)
        #expect(contact.reveal == 1)
        #expect(contact.lift == 0)
        #expect(contact.swing == 0)
        #expect(contact.reflection != nil)
        for index in 0..<8 {
            let flight = contact.flight(index: index, anchor: .topLeading)
            #expect(flight.offset == .zero)
            #expect(flight.angle == 0)
            #expect(flight.opacity == 1)
            #expect(flight.scale == 1)
        }
        let resting = FlowerMotion(time: FlowerMotion.duration)
        #expect(resting.reflection == nil)
        #expect(resting.lift == 0)
        #expect(resting.compression == 1)
    }

    private let master = SymmetricKey(size: .bits256)
    private let payload = Data("private photo bytes".utf8)
    private let metadata = VaultFileCodec.Metadata(type: .image, uti: "public.jpeg")

    private func sampleFile(_ device: MLKEM1024.PrivateKey, bytes: Data, metadata: VaultFileCodec.Metadata) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let writer = try VaultMediaWriter(destination: url, metadata: metadata, master: master, recipient: device.publicKey)
        try writer.append(bytes)
        try writer.prepareForPublication()
        try writer.publish()
        return url
    }

    @Test @MainActor func closingPlaybackDismissesFullscreenEvenAfterLateEntry() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: .init(type: .video, uti: "public.mpeg-4"))
        defer { try? FileManager.default.removeItem(at: url) }
        for lateEntry in [false, true] {
            let reader = try VaultMediaReader(url: url, master: master, device: device)
            let coordinator = SecureVideoPlayer.Coordinator(reader: reader)
            let fullscreen = AVPlayerViewController()
            fullscreen.modalPresentationStyle = .fullScreen
            await withCheckedContinuation { completion in
                host.present(fullscreen, animated: false) { completion.resume() }
            }
            try #require(host.presentedViewController === fullscreen)
            if lateEntry { coordinator.close() }
            coordinator.fullScreenDidEnter(fullscreen)
            if !lateEntry {
                #expect(host.presentedViewController === fullscreen)
                coordinator.close()
            }
            #expect(throws: CancellationError.self) { try reader.read(offset: 0, count: 1) }
            // Even nonanimated UIKit dismissal finishes on a later run-loop pass.
            let deadline = ContinuousClock.now + .seconds(2)
            while host.presentedViewController != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(host.presentedViewController == nil)
            if host.presentedViewController != nil { host.dismiss(animated: false) }
        }
    }

    @Test func listingAccessCannotOpenMediaWithoutItemKey() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try Data(contentsOf: url)
        #expect(file.range(of: payload) == nil)
        #expect(file.range(of: Data("public.jpeg".utf8)) == nil)
        #expect(try VaultFileCodec.metadata(at: url, master: master) == metadata)
        let wrongDevice = try MLKEM1024.PrivateKey.generate()
        #expect(throws: (any Error).self) { try VaultMediaReader(url: url, master: master, device: wrongDevice) }
        #expect(throws: (any Error).self) { try VaultMediaReader(url: url, master: SymmetricKey(size: .bits256), device: device) }
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        #expect(try reader.read(offset: 0, count: payload.count) == payload)
        reader.close()
        #expect(throws: (any Error).self) { try reader.read(offset: 0, count: 1) }
    }

    @Test func credentialRequiresBothFactorsAndPreservesMediaOnPasswordChange() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let encoded = try KeyEnvelope.seal(master, password: "A unique test phrase 1", using: device).encoded()
        let first = try KeyEnvelope.decode(encoded)
        let original = try first.open(password: "A unique test phrase 1", using: device)
        #expect(original == master)
        #expect(throws: CryptoKitError.self) {
            try first.open(password: "A unique test phrase 1", using: MLKEM1024.PrivateKey.generate())
        }
        let changed = try KeyEnvelope.seal(original, password: "A different test phrase 2", using: device)
        #expect(first != changed)
        #expect(throws: CryptoKitError.self) {
            try changed.open(password: "A unique test phrase 1", using: device)
        }
        let restored = try KeyEnvelope.decode(changed.encoded()).open(password: "A different test phrase 2", using: device)
        let reader = try VaultMediaReader(url: url, master: restored, device: device)
        #expect(try reader.read(offset: 0, count: payload.count) == payload)
    }

    @Test func rejectsInvalidCredentialsAndDowngrades() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let encoded = try KeyEnvelope.seal(master, password: "Sample phrase 3", using: device).encoded()
        #expect(throws: (any Error).self) { try KeyEnvelope.decode(encoded.dropLast()) }
        #expect(throws: (any Error).self) { try KeyEnvelope.decode(Data(repeating: 1, count: 60)) }
        let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for name in ["encapsulated", "salt", "wrappedKey"] {
            var changed = fields
            var data = try #require((fields[name] as? String).flatMap { Data(base64Encoded: $0) })
            data[0] ^= 1
            changed[name] = data.base64EncodedString()
            let record = try KeyEnvelope.decode(JSONSerialization.data(withJSONObject: changed))
            #expect(throws: (any Error).self) { try record.open(password: "Sample phrase 3", using: device) }
            changed[name] = data.dropLast().base64EncodedString()
            let truncated = try JSONSerialization.data(withJSONObject: changed)
            #expect(throws: (any Error).self) { try KeyEnvelope.decode(truncated) }
        }
        var previous = fields
        previous["version"] = 1
        let oldRecord = try JSONSerialization.data(withJSONObject: previous)
        #expect(throws: (any Error).self) { try KeyEnvelope.decode(oldRecord) }
    }

    @Test func windowFocusExceptionsEndWithTheirSystemPrompt() {
        var policy = WindowInterruptionPolicy()
        #expect(policy.shouldLock(authorizing: false))
        #expect(!policy.shouldLock(authorizing: true))
        policy.pickingPhotos = true
        #expect(!policy.shouldLock(authorizing: false))
        policy.pickingPhotos = false
        policy.pickingDocument = true
        #expect(!policy.shouldLock(authorizing: false))
        policy.pickingDocument = false
        #expect(policy.shouldLock(authorizing: false))
        policy.requestingPermission = true
        #expect(!policy.shouldLock(authorizing: false))
        policy.requestingPermission = false
        #expect(policy.shouldLock(authorizing: false))
    }

    @Test func lockThresholds() {
        let start = ContinuousClock.now
        var state = LockDeadlines(lastActivity: start)
        #expect(!state.expired(at: start + .seconds(59)))
        #expect(state.expired(at: start + .seconds(60)))
        state.enteredBackground = start + .seconds(2)
        #expect(state.expired(at: start + .seconds(2)))
    }

    @Test func setupRequiresAllFourChecksAndByteIdenticalConfirmation() {
        let empty = PasswordRequirements("", confirmation: "")
        #expect(empty.progress == 0)
        #expect(!empty.confirmed)
        let weak = PasswordRequirements("example8", confirmation: "example8")
        #expect(weak.progress == 3)
        #expect(!weak.confirmed)
        let composed = "Exámple8"
        let differentBytes = PasswordRequirements(composed, confirmation: "Exa\u{301}mple8")
        #expect(differentBytes.satisfied)
        #expect(!differentBytes.confirmed)
        #expect(differentBytes.progress == 3)
        let complete = PasswordRequirements(composed, confirmation: composed)
        #expect(complete.confirmed)
        #expect(complete.progress == 4)
    }

    @Test func lockoutAndPasswordPolicy() {
        let now = Date()
        for (failures, delay) in [0,0,0,0,5,15,60,300,900,900].enumerated() {
            let state = LockoutState(failedCount: failures, lastFailure: now)
            #expect(state.remainingLockout(now: now) == Double(delay))
            #expect(state.remainingLockout(now: now.addingTimeInterval(Double(delay))) == 0)
        }
        #expect(PasswordRequirements("Example8").satisfied)
        for invalid in ["short1A", "lowercase8", "UPPERCASE8", "NoNumbers"] {
            #expect(!PasswordRequirements(invalid).satisfied)
        }
    }

    @Test @MainActor func resetRemovesUnlistedFilesAndExcludesDirectoryFromBackup() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let storage = SecureFileManager(directory: folder)
        #expect(try !storage.hasStoredFiles())
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        try payload.write(to: folder.appending(path: ".hidden"), options: .completeFileProtection)
        #expect(try storage.hasStoredFiles())
        try storage.deleteAllSecureFiles()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try storage.deleteAllSecureFiles()
    }

    @Test @MainActor func lockInvalidatesPendingWork() {
        let security = SecurityManager.shared
        let prior = security.generation
        security.lock()
        security.extendSession()
        #expect(!security.isUnlocked)
        #expect(throws: CancellationError.self) { try security.validateSession(prior) }
    }

    @Test func onlyEmptyCredentialsPermitSetup() {
        let reference = Data([7])
        let version = Data([SecureEnclaveKeyManager.currentFormatVersion])
        let state = SecureEnclaveKeyManager.credentialState(reference:marker:wrappedKeyPresent:)
        #expect(state(nil, nil, false) == .new)
        #expect(state(nil, nil, true) == .unavailable)
        #expect(state(nil, version, true) == .unavailable)
        #expect(state(reference, nil, false) == .unavailable)
        #expect(state(reference, version, false) == .unavailable)
        #expect(state(reference, Data([1]), true) == .unavailable)
        #expect(state(reference, Data([99]), true) == .unavailable)
        #expect(state(reference, version, true) == .locked)
    }

    @Test @MainActor func unfocusedWindowRevokesSessionWhileStillForeground() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        guard ProcessInfo.processInfo.isMacCatalystApp || UIDevice.current.userInterfaceIdiom == .pad else { return }
        let lifecycle = AppSecurityManager.shared
        let activate = Notification(name: UIScene.didActivateNotification, object: scene)
        defer {
            scene.traitOverrides.remove(UITraitActiveAppearance.self)
            lifecycle.sceneChanged(activate)
        }
        scene.traitOverrides.activeAppearance = .active
        lifecycle.sceneChanged(activate)
        let previous = SecurityManager.shared.generation
        scene.traitOverrides.activeAppearance = .inactive
        for _ in 0..<50 where previous == SecurityManager.shared.generation {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(previous != SecurityManager.shared.generation)
        #expect(lifecycle.isLocked)
        #expect(scene.windows.contains { !$0.isHidden && $0.windowLevel > .statusBar })
    }

    @Test @MainActor func activationWaitsForPrivacyCoverAndRejectsLateCompletion() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lifecycle = AppSecurityManager.shared
        // A test runner may start a Catalyst window behind another window.
        // Model the foreground appearance as well as the activation notification.
        #if targetEnvironment(macCatalyst)
        scene.traitOverrides.activeAppearance = .active
        defer { scene.traitOverrides.remove(UITraitActiveAppearance.self) }
        #endif
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            Issue.record("Privacy cover did not settle. Scene \(scene.activationState.rawValue), appearance \(scene.traitCollection.activeAppearance.rawValue)")
            lifecycle.lockApp()
        }
        defer { watchdog.cancel() }
        let deactivate = Notification(name: UIScene.willDeactivateNotification, object: scene)
        let activate = Notification(name: UIScene.didActivateNotification, object: scene)
        let background = Notification(name: UIScene.didEnterBackgroundNotification, object: scene)
        defer {
            if scene.windows.contains(where: { !$0.isHidden && $0.windowLevel > .statusBar }) {
                lifecycle.sceneChanged(activate)
            }
        }

        // Render the actual cover before simulating activation. This exercises
        // the display transition and detects any transparent areas in the window.
        func verifyCover() throws -> UIWindow {
            let shields = scene.windows.filter { !$0.isHidden && $0.windowLevel > .statusBar }
            let shield = try #require(shields.first)
            #expect(shields.count == 1)
            #expect(!shield.canBecomeKey)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let snapshot = UIGraphicsImageRenderer(bounds: shield.bounds, format: format).image { _ in
                let complete = shield.drawHierarchy(in: shield.bounds, afterScreenUpdates: true)
                #expect(complete)
            }
            let rendered = try #require(snapshot.cgImage)
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let bitmap = try #require(CGContext(data: nil, width: rendered.width, height: rendered.height,
                                                bitsPerComponent: 8, bytesPerRow: rendered.width * 4,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
            bitmap.draw(rendered, in: shield.bounds)
            let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
            let opaque = stride(from: 3, to: rendered.width * rendered.height * 4, by: 4).allSatisfy { pixels[$0] == 255 }
            #expect(opaque)
            // The biometric shield must match the viewer even in light appearance.
            #expect(pixels[0] == 0 && pixels[1] == 0 && pixels[2] == 0)
            return shield
        }

        // A successful biometric callback can arrive while the system still owns the screen.
        let main = try #require(scene.keyWindow)
        let content = main.subviews
        lifecycle.sceneChanged(deactivate)
        lifecycle.sceneChanged(deactivate)
        let shield = try verifyCover()
        shield.overrideUserInterfaceStyle = .light
        _ = try verifyCover()
        #expect(shield.bounds == main.bounds)
        #expect(scene.keyWindow === main)
        #expect(main.subviews == content)
        var activated = false
        Task { @MainActor in
            lifecycle.sceneChanged(activate)
            activated = true
        }
        try await lifecycle.waitForActivation()
        #expect(activated)
        #expect(shield.isHidden)
        #expect(scene.keyWindow === main)

        // Leaving the app during the prompt invalidates pending work, even on a quick return.
        lifecycle.sceneChanged(deactivate)
        _ = try verifyCover()
        let previous = SecurityManager.shared.generation
        Task { @MainActor in
            lifecycle.sceneChanged(background)
            lifecycle.sceneChanged(activate)
        }
        await #expect(throws: CancellationError.self) { try await lifecycle.waitForActivation() }
        #expect(previous != SecurityManager.shared.generation)
        #expect(lifecycle.isLocked)
    }
}

extension VaultTests {
    @Test(.timeLimit(.minutes(1))) func encryptedMovieSupportsAudioAndRandomAccess() async throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try VaultMediaWriter(destination: url, metadata: .init(type: .video, uti: "public.mpeg-4"),
                                          master: master, recipient: device.publicKey)
        let movie = try CameraMovie(destination: writer, videoSettings: [
            AVVideoWidthKey: 320, AVVideoHeightKey: 240, AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 15]
        ], audioSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ], angle: 0)
        for index in 0..<90 {
            let time = CMTime(value: 3_000_000 + CMTimeValue(index), timescale: 30)
            try movie.append(makeFrame(index, time), isVideo: true)
            try movie.append(makeAudio(time), isVideo: false)
            try await Task.sleep(for: .milliseconds(32))
        }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            do { try movie.finish { completion.resume() } }
            catch { completion.resume(throwing: error) }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let completed = try movie.completedMovie()
        try completed.prepareForPublication()
        try completed.publish()
        let encrypted = try Data(contentsOf: url)
        #expect(encrypted.range(of: Data("ftyp".utf8)) == nil)
        #expect(encrypted.range(of: Data("moov".utf8)) == nil)
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        let loader = EncryptedAssetResourceLoader(reader: reader)
        defer { loader.close() }
        let asset = loader.makeAsset()
        try await VaultMediaValidation.validateVideo(asset)
        let tracks = try await asset.load(.tracks)
        #expect(tracks.contains { $0.mediaType == .audio })
        #expect(tracks.contains { $0.mediaType == .video })
        let frames = AVAssetImageGenerator(asset: asset)
        frames.requestedTimeToleranceAfter = .zero
        frames.requestedTimeToleranceBefore = .zero
        for position in [60, 10, 40] {
            let result = try await frames.image(at: CMTime(value: CMTimeValue(position), timescale: 30))
            #expect(result.image.width == 320)
        }
        loader.close()
        #expect(throws: CancellationError.self) { try reader.read(offset: 0, count: 1) }
    }

    @Test(.timeLimit(.minutes(1))) func rejectsUnreadableMovieBeforeImport() async throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: .init(type: .video, uti: "public.mpeg-4"))
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        let loader = EncryptedAssetResourceLoader(reader: reader)
        defer { loader.close() }
        await #expect(throws: (any Error).self) {
            try await VaultMediaValidation.validateVideo(loader.makeAsset())
        }
    }

    private func makeFrame(_ index: Int, _ timestamp: CMTime) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &image)
        try #require(status == kCVReturnSuccess)
        let pixelBuffer = try #require(image)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        memset(CVPixelBufferGetBaseAddress(pixelBuffer), Int32(index), CVPixelBufferGetDataSize(pixelBuffer))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        let format = try CMVideoFormatDescription(imageBuffer: pixelBuffer)
        let timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30),
                                        presentationTimeStamp: timestamp, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: timing)
    }

    private func makeAudio(_ timestamp: CMTime) throws -> CMSampleBuffer {
        let description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        let format = try CMAudioFormatDescription(audioStreamBasicDescription: description)
        let block = try CMBlockBuffer(length: 3200)
        try block.fillDataBytes(with: 0)
        let timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 48_000),
                                        presentationTimeStamp: timestamp, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1600,
                                  sampleTimings: [timing], sampleSizes: [2])
    }
}

extension VaultTests {
    @Test func streamAuthenticatesSegmentBoundariesAndSeeks() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let capacity = VaultStreamCipher.capacity
        let first = capacity - VaultStreamCipher.headerSize
        let bytes = Data((0..<(capacity * 4)).map { UInt8(truncatingIfNeeded: $0) })
        for length in [1, first - 1, first, first + 1, first + capacity, bytes.count] {
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let writer = try VaultMediaWriter(destination: url, metadata: metadata, master: master, recipient: device.publicKey)
            for start in stride(from: 0, to: length, by: 16381) {
                try writer.append(bytes[start..<min(length, start + 16381)])
            }
            try writer.prepareForPublication()
            try writer.publish()
            #expect(throws: CancellationError.self) { try writer.append(payload) }
            #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            let reader = try VaultMediaReader(url: url, master: master, device: device)
            #expect(reader.byteCount == Int64(length))
            for offset in [length - 1, first - 5, first, 0, first + capacity - 10] where offset < length {
                let count = min(length - offset, 256 * 1024)
                #expect(try reader.read(offset: Int64(offset), count: count) == bytes[offset..<(offset + count)])
            }
            #expect(throws: (any Error).self) { try reader.read(offset: Int64.max, count: 1) }
            #expect(throws: (any Error).self) { try reader.read(offset: -1, count: 1) }
            #expect(throws: (any Error).self) { try reader.read(offset: 0, count: Int.max) }
        }
    }

    @Test func rejectsTamperingTruncationAndReordering() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let size = VaultStreamCipher.segmentSize
        let url = try sampleFile(device, bytes: Data(repeating: 73, count: size * 4), metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try Data(contentsOf: url)
        func verify(_ data: Data) throws {
            try data.write(to: url, options: .completeFileProtection)
            let reader = try VaultMediaReader(url: url, master: master, device: device)
            var position: Int64 = 0
            while position < reader.byteCount {
                let count = Int(min(Int64(size), reader.byteCount - position))
                _ = try reader.read(offset: position, count: count)
                position += Int64(count)
            }
        }
        for index in [0, 1, 2, 3, 80, 1200, 1700, size, size * 2, original.count - 1] {
            var damaged = original
            damaged[index] ^= 1
            #expect(throws: (any Error).self) { try verify(damaged) }
            #expect(throws: (any Error).self) { try verify(original.prefix(index)) }
        }
        #expect(throws: (any Error).self) { try verify(original.dropLast(size)) }
        #expect(throws: (any Error).self) { try verify(original + payload) }
        let start = 3 + Int(original[1]) + (Int(original[2]) << 8) + 1568 + 88
        var swapped = original
        swapped.replaceSubrange((start + size)..<(start + 2 * size), with: original[(start + 2 * size)..<(start + 3 * size)])
        #expect(throws: (any Error).self) { try verify(swapped) }
        var previous = original
        previous[0] = 2
        #expect(throws: (any Error).self) { try verify(previous) }
    }

    @Test func interruptedRecordingLeavesNoPublishedFileOrPlaintext() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let url = folder.appending(path: UUID().uuidString)
        let device = try MLKEM1024.PrivateKey.generate()
        let writer = try VaultMediaWriter(destination: url, metadata: metadata, master: master, recipient: device.publicKey)
        try writer.append(payload + Data(repeating: 0, count: 300_000))
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let staging = try #require(files.first)
        #expect(staging != url)
        #expect(try Data(contentsOf: staging).range(of: payload) == nil)
        writer.cancel()
        #expect(throws: CancellationError.self) { try writer.append(payload) }
        #expect(throws: CancellationError.self) { try writer.prepareForPublication() }
        let finished = try VaultMediaWriter(destination: url, metadata: metadata, master: master, recipient: device.publicKey)
        try finished.append(payload)
        try finished.prepareForPublication()
        finished.cancel()
        #expect(throws: CancellationError.self) { try finished.publish() }
        #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func rejectsOversizeOrUnreadablePhotosBeforeDecoding() throws {
        #expect(throws: MediaValidationError.tooLarge) {
            try VaultMediaValidation.checkPhotoLength(64_000_001)
        }
        #expect(throws: MediaValidationError.tooLarge) {
            try VaultMediaValidation.checkPhotoDimensions(width: 11_000, height: 10_000)
        }
        #expect(throws: MediaValidationError.tooLarge) {
            try VaultMediaValidation.checkPhotoDimensions(width: Int.max, height: Int.max)
        }
        #expect(throws: MediaValidationError.unreadable) {
            try VaultMediaValidation.decodePhoto(payload)
        }
        try VaultMediaValidation.checkPhotoDimensions(width: 8_064, height: 6_048)
    }

    @Test func interruptedImportReportsOnlyPublishedItems() {
        var result = PhotoImportResult(total: 3)
        #expect(result.incompleteMessage != nil)
        result.recordSave()
        #expect(result.saved == 1)
        #expect(result.incompleteMessage != nil)
        result.recordSave()
        result.recordSave()
        #expect(result.incompleteMessage == nil)
    }

    @Test @MainActor func photoDecodesOnProtectedSurface() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: #require(image.jpegData(compressionQuality: 1)), metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        let photo = try reader.decodePhoto()
        let surface = ProtectedPhotoSurface.Surface()
        #expect(surface.show(photo))
        let layer = try #require(surface.layer as? AVSampleBufferDisplayLayer)
        #expect(layer.preventsCapture)
        #expect(surface.subviews.isEmpty)
        surface.clear()
    }
}

extension VaultTests {
    @Test @MainActor func coldStartDiscardsOnlyAbandonedEncryptedStagingFiles() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let storage = SecureFileManager(directory: folder)
        defer { try? storage.deleteAllSecureFiles() }
        #expect(try !storage.hasStoredFiles())
        let abandoned = folder.appending(path: ".\(UUID().uuidString).partial")
        let finished = folder.appending(path: UUID().uuidString)
        let other = folder.appending(path: ".unrelated.partial")
        for url in [abandoned, finished, other] { try payload.write(to: url, options: .completeFileProtection) }
        let relaunched = SecureFileManager(directory: folder)
        #expect(try relaunched.hasStoredFiles())
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(try Data(contentsOf: finished) == payload)
        #expect(try Data(contentsOf: other) == payload)
    }
}

extension VaultTests {
    @Test @MainActor func lockedSessionCannotListOrOpenAnEncryptedItem() async throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let security = SecurityManager.shared
        security.lock()
        await #expect(throws: SecurityError.self) { try await SecureFileManager.shared.listSecureFiles() }
        #expect(throws: SecurityError.self) { try security.mediaType(at: url) }
        await #expect(throws: SecurityError.self) { try await security.authorizeViewing(at: url) }
        #expect(!security.isUnlocked)
    }

    @Test func libraryFiltersPreserveOrderAndKeepUnreadableItemsInAll() {
        let files = [MediaType.video, .unknown, .image, .video].map { type in
            SecureFile(url: .temporaryDirectory.appending(path: UUID().uuidString),
                       creationDate: .now, fileType: type, bytes: 42)
        }
        #expect(LibraryFilter.all.items(in: files).map(\.id) == files.map(\.id))
        #expect(LibraryFilter.photos.items(in: files).map(\.id) == [files[2].id])
        #expect(LibraryFilter.videos.items(in: files).map(\.id) == [files[0].id, files[3].id])
        #expect(LibraryFilter.photos.items(in: []).isEmpty)
    }

    @Test func revocationStopsConcurrentRangeRequests() async throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let bytes = Data(repeating: 47, count: 2 * VaultStreamCipher.segmentSize)
        let url = try sampleFile(device, bytes: bytes, metadata: .init(type: .video, uti: "public.mpeg-4"))
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        let loader = EncryptedAssetResourceLoader(reader: reader)
        let (progress, output) = AsyncStream<Void>.makeStream()
        let seeks = Task.detached {
            defer { output.finish() }
            for index in 0..<128 {
                let position = (index * 8191) % VaultStreamCipher.segmentSize
                let block = try reader.read(offset: Int64(position), count: 4096)
                guard block == bytes[position..<(position + 4096)] else { throw SecurityError.decryptionFailed }
                output.yield()
            }
        }
        for await _ in progress { break }
        loader.close()
        output.finish()
        do { try await seeks.value } catch is CancellationError { }
        #expect(throws: CancellationError.self) { try reader.read(offset: 10, count: 100) }
    }
}

extension VaultTests {
    @Test func nearbyManifestRejectsRepeatedItemsAndInvalidChunks() async throws {
        let photo = TransferItem(id: UUID(), type: .image, uti: "public.jpeg", length: 10, created: Date())
        let endpoint = TestTransferEndpoint()
        let pipe = TransferPipe(endpoint: endpoint)
        await #expect(throws: TransferError.duplicate) {
            try await pipe.offer(TransferManifest(items: [photo, photo]))
        }
        try await pipe.offer(TransferManifest(items: [photo]))
        let received = try await pipe.readOffer()
        #expect(received.items.first?.id == photo.id)
        try await pipe.writeChunk(Data([1, 2, 3]), index: 0)
        await #expect(throws: TransferError.invalid) {
            _ = try await pipe.readChunk(index: 1, remaining: 3)
        }
        try await pipe.writeChunk(Data([1, 2, 3]), index: 0)
        await #expect(throws: TransferError.invalid) {
            _ = try await pipe.readChunk(index: 0, remaining: 2)
        }
    }
}

private actor TestTransferEndpoint: TransferEndpoint {
    var frames: [Data] = []
    func send(_ frame: Data) { frames.append(frame) }
    func receive() throws -> Data {
        guard !frames.isEmpty else { throw TransferError.interrupted }
        return frames.removeFirst()
    }
}
extension VaultTests {
    @Test func backupRecoveryKeyRoundTripsAndRedacts() throws {
        let key = BackupRecoveryKey()
        let display = key.formatted
        #expect(display.split(separator: "-").count == 16)
        #expect(display.count == 79)
        let transcription = display.lowercased().replacingOccurrences(of: "-", with: " \n")
        let parsed = try BackupRecoveryKey(parsing: transcription)
        #expect(parsed == key)
        #expect(!String(reflecting: parsed).contains(display))
        #expect(throws: BackupError.invalidRecoveryKey) { try BackupRecoveryKey(parsing: String(display.dropLast())) }
        #expect(throws: BackupError.invalidRecoveryKey) { try BackupRecoveryKey(parsing: display + "0") }
        #expect(throws: BackupError.invalidRecoveryKey) { try BackupRecoveryKey(parsing: String(repeating: "Z", count: 64)) }
    }
}

extension VaultTests {
    private func archiveItems(_ sizes: [Int]) -> TransferManifest {
        TransferManifest(items: sizes.map { size in
            TransferItem(id: UUID(), type: .image, uti: "public.png", length: Int64(size),
                         created: Date(timeIntervalSince1970: 1_700_000_000))
        })
    }

    @Test func backupWriterEnforcesBoundariesAndSingleUse() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let manifest = archiveItems([3, 5])
        let key = BackupRecoveryKey()
        let writer = try BackupWriter(url: url, key: key, manifest: manifest)
        await #expect(throws: BackupError.invalidContent) { try await writer.append(Data(count: 4)) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(throws: BackupError.invalidContent) { try BackupWriter(url: url, key: key, manifest: manifest) }
        let parsed = try BackupRecoveryKey(parsing: key.formatted)
        #expect(throws: BackupError.invalidContent) { try BackupWriter(url: url, key: parsed, manifest: manifest) }
        let short = try BackupWriter(url: url, key: BackupRecoveryKey(), manifest: manifest)
        try await short.append(Data(count: 3))
        await #expect(throws: BackupError.invalidContent) { try await short.finish() }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let cancelled = try BackupWriter(url: url, key: BackupRecoveryKey(), manifest: manifest)
        await cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.append(Data(count: 3)) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let original = Data("existing".utf8)
        try original.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        try SecureFileManager.protect(url)
        #expect(throws: (any Error).self) { try BackupWriter(url: url, key: BackupRecoveryKey(), manifest: manifest) }
        #expect(try Data(contentsOf: url) == original)
    }
}

private actor BackupCapture {
    private var bytes = Data()
    func append(_ chunk: Data) { bytes.append(chunk) }
    func matches(_ expected: Data) -> Bool { bytes == expected }
}

extension VaultTests {
    private func exportSampleArchive(_ records: [Data], at url: URL) async throws -> BackupRecoveryKey {
        let key = BackupRecoveryKey()
        let writer = try BackupWriter(url: url, key: key, manifest: archiveItems(records.map(\.count)))
        for record in records {
            var tail = record[...]
            while !tail.isEmpty {
                let part = tail.prefix(117_321)
                try await writer.append(part)
                tail = tail.dropFirst(part.count)
            }
        }
        try await writer.finish()
        return key
    }

    @Test func backupRoundTripAuthenticatesBeforeRestoringMultipleItems() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let records = [Data("Private test item".utf8), Data(repeating: 47, count: 620_000), Data([42])]
        let key = try await exportSampleArchive(records, at: url)
        let archive = try Data(contentsOf: url)
        #expect(archive.range(of: records[0]) == nil)
        #expect(archive.range(of: Data("public.png".utf8)) == nil)
        let recovered = try BackupRecoveryKey(parsing: key.formatted)
        let backup = try await VerifiedBackup.open(url: url, key: recovered)
        #expect(backup.manifest.items.map(\.length) == records.map { Int64($0.count) })
        for index in records.indices.reversed() {
            let capture = BackupCapture()
            try await backup.readItem(at: index) { chunk in
                #expect(!chunk.isEmpty && chunk.count <= 256 * 1024)
                await capture.append(chunk)
            }
            #expect(await capture.matches(records[index]))
        }
        await backup.close()
        await #expect(throws: CancellationError.self) {
            try await backup.readItem(at: 0) { _ in Issue.record("Closed backup delivered bytes") }
        }
    }
}

extension VaultTests {
    @Test func backupRejectsWrongKeyDamageTruncationTrailingDataAndLinks() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let link = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: url)
        }
        let key = try await exportSampleArchive([Data(repeating: 21, count: 520_000), Data(count: 12_345)], at: url)
        await #expect(throws: BackupError.invalidArchive) {
            _ = try await VerifiedBackup.open(url: url, key: BackupRecoveryKey())
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        await #expect(throws: BackupError.invalidArchive) {
            _ = try await VerifiedBackup.open(url: link, key: key)
        }
        let original = try Data(contentsOf: url)
        var damaged = original
        damaged[original.count / 2] ^= 1
        var unsupported = original
        unsupported[0] ^= 1
        let variations = [unsupported, damaged, original.prefix(50), original.dropLast(),
                          original.dropLast(10_000), original + Data([0])]
        for bytes in variations {
            try bytes.write(to: url, options: [.completeFileProtection])
            try SecureFileManager.protect(url)
            await #expect(throws: BackupError.invalidArchive) {
                _ = try await VerifiedBackup.open(url: url, key: key)
            }
        }
    }

    @Test func backupRechecksAfterVerificationAndPropagatesCancellation() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = try await exportSampleArchive([Data(count: 533_000), Data(count: 91)], at: url)
        await #expect(throws: CancellationError.self) {
            _ = try await VerifiedBackup.open(url: url, key: key) { _, _ in throw CancellationError() }
        }
        let revoked = try await VerifiedBackup.open(url: url, key: key)
        await #expect(throws: CancellationError.self) {
            try await revoked.readItem(at: 0) { _ in await revoked.close() }
        }
        let backup = try await VerifiedBackup.open(url: url, key: key)
        await #expect(throws: BackupError.invalidArchive) {
            try await backup.readItem(at: 0) { _ in
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.truncate(atOffset: 48)
            }
        }
        await #expect(throws: BackupError.invalidArchive) {
            try await backup.readItem(at: 1) { _ in Issue.record("Modified file delivered content") }
        }
    }
}

extension VaultTests {
    @Test func transferListingPreservesIdentityWithoutDisclosingFilename() throws {
        let device = try MLKEM1024.PrivateKey.generate()
        let bytes = Data(repeating: 3, count: VaultStreamCipher.segmentSize + 50)
        let url = try sampleFile(device, bytes: bytes, metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let date = Date()
        let first = try VaultFileCodec.transferItem(at: url, master: master, created: date)
        #expect(first.length == Int64(bytes.count))
        #expect(first.id.uuidString != url.lastPathComponent)
        let second = try VaultFileCodec.transferItem(at: url, master: master, created: date)
        #expect(first.id == second.id)
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        #expect(reader.transferID == first.id)
        #expect(reader.byteCount == first.length)
    }
}

extension VaultTests {
    @Test @MainActor func incomingPhotoMustValidateBeforePublicationAndCanBeCopiedAgain() async throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let device = try MLKEM1024.PrivateKey.generate()
        let id = UUID()
        let original = Date(timeIntervalSince1970: 1_700_000_000)
        let item = VaultFileCodec.Metadata(type: .image, uti: "public.png", transferID: id, originalDate: original)
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try VaultMediaWriter(destination: url, metadata: item, master: master, recipient: device.publicKey)
        try writer.append(photo)
        try writer.prepareForPublication()
        #expect(throws: (any Error).self) { try writer.publish() }
        try await writer.validateTransfer(length: Int64(photo.count))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try writer.publish()
        let copy = try VaultFileCodec.transferItem(at: url, master: master, created: Date())
        #expect(copy.id == id)
        #expect(copy.created == original)
        let reader = try VaultMediaReader(url: url, master: master, device: device)
        #expect(try reader.read(offset: 0, count: photo.count) == photo)
        let protected = try Data(contentsOf: url)
        #expect(protected.range(of: photo) == nil)
        #expect(protected.range(of: Data(id.uuidString.utf8)) == nil)
    }

    @Test func invalidOrCancelledImportsNeverPublish() async throws {
        let device = try MLKEM1024.PrivateKey.generate()
        for type in [MediaType.image, .video] {
            let item = VaultFileCodec.Metadata(type: type, uti: nil, transferID: UUID(), originalDate: Date())
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let writer = try VaultMediaWriter(destination: url, metadata: item, master: master, recipient: device.publicKey)
            try writer.append(payload)
            try writer.prepareForPublication()
            await #expect(throws: (any Error).self) {
                try await writer.validateTransfer(length: Int64(payload.count))
            }
            writer.cancel()
            #expect(throws: (any Error).self) { try writer.publish() }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}

extension VaultTests {
    @Test @MainActor func lockedVaultCannotStartTransfer() {
        AppSecurityManager.shared.lockApp()
        #expect(throws: TransferError.interrupted) { _ = try TransferStorage() }
    }

    @Test @MainActor func shortOrCancelledTransfersNeverReplaceExistingFiles() async throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let device = try MLKEM1024.PrivateKey.generate()
        let url = try sampleFile(device, bytes: payload, metadata: metadata)
        defer { try? FileManager.default.removeItem(at: url) }
        let existing = try Data(contentsOf: url)
        for scenario in 0...2 {
            let item = VaultFileCodec.Metadata(type: .image, uti: "public.png", transferID: UUID(), originalDate: Date())
            let writer = try VaultMediaWriter(destination: url, metadata: item, master: master, recipient: device.publicKey)
            try writer.append(photo)
            try writer.prepareForPublication()
            if scenario == 0 {
                await #expect(throws: TransferError.invalid) {
                    try await writer.validateTransfer(length: Int64(photo.count + 1))
                }
            } else {
                try await writer.validateTransfer(length: Int64(photo.count))
                if scenario == 1 { writer.cancel() }
            }
            #expect(throws: (any Error).self) { try writer.publish() }
            #expect(try Data(contentsOf: url) == existing)
        }
    }

    @Test(.timeLimit(.minutes(1))) func encryptedVideoValidatesBeforeDestinationPublication() async throws {
        let sourceDevice = try MLKEM1024.PrivateKey.generate()
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        let writer = try VaultMediaWriter(destination: source, metadata: .init(type: .video, uti: "public.mpeg-4"),
                                          master: master, recipient: sourceDevice.publicKey)
        let movie = try CameraMovie(destination: writer, videoSettings: [
            AVVideoWidthKey: 320, AVVideoHeightKey: 240, AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 15]
        ], audioSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ], angle: 0)
        for index in 0..<42 {
            let time = CMTime(value: CMTimeValue(index), timescale: 30)
            try movie.append(makeFrame(index, time), isVideo: true)
            try movie.append(makeAudio(time), isVideo: false)
            try await Task.sleep(for: .milliseconds(36))
        }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            do { try movie.finish { completion.resume() } }
            catch { completion.resume(throwing: error) }
        }
        let completed = try movie.completedMovie()
        try completed.prepareForPublication()
        try completed.publish()
        let reader = try VaultMediaReader(url: source, master: master, device: sourceDevice)
        defer { reader.close() }
        let targetDevice = try MLKEM1024.PrivateKey.generate()
        let targetMaster = SymmetricKey(size: .bits256)
        let info = VaultFileCodec.Metadata(type: .video, uti: "public.mpeg-4", transferID: reader.transferID, originalDate: Date())
        let incoming = try VaultMediaWriter(destination: destination, metadata: info, master: targetMaster, recipient: targetDevice.publicKey)
        var offset: Int64 = 0
        while offset < reader.byteCount {
            let bytes = try reader.read(offset: offset, count: Int(min(1024, reader.byteCount - offset)))
            try incoming.append(bytes)
            offset += Int64(bytes.count)
        }
        try incoming.prepareForPublication()
        try await incoming.validateTransfer(length: reader.byteCount)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        try incoming.publish()
        let restored = try VaultMediaReader(url: destination, master: targetMaster, device: targetDevice)
        #expect(restored.byteCount == reader.byteCount)
        #expect(restored.transferID == reader.transferID)
        #expect(throws: (any Error).self) { try VaultMediaReader(url: destination, master: master, device: sourceDevice) }
    }
}

@Suite struct NearbyLinkTests {
    @Test func inviteIsUniqueBoundToTheHostingRoleAndStrictlyParsed() throws {
        for role in [NearbyLink.Role.send, .receive] {
            let hosting = try NearbyLink(role: role)
            defer { hosting.cancel() }
            let code = try #require(hosting.invitation)
            let opposite: NearbyLink.Role = role == .send ? .receive : .send
            let scanner = try NearbyLink(role: opposite, scanning: code)
            defer { scanner.cancel() }
            #expect(scanner.invitation == nil)
            #expect(try NearbyLink(role: role).invitation != code)
            #expect(throws: NearbyLink.Failure.wrongRole) { try NearbyLink(role: role, scanning: code) }
            for malformed in ["", String(code.dropLast()), code + " ", "https://example.org", String(repeating: "a", count: 4_096)] {
                #expect(throws: NearbyLink.Failure.invalidInvitation) {
                    try NearbyLink(role: opposite, scanning: malformed)
                }
            }
        }
    }
}

extension NearbyLinkTests {
    @Test func noDataBeforePairingAndNoReuseAfterCancellation() async throws {
        let link = try NearbyLink(role: .receive)
        #expect(!link.isConnected)
        await #expect(throws: NearbyLink.Failure.authentication) { try await link.send(Data([1])) }
        let cancelled = try NearbyLink(role: .send)
        cancelled.cancel()
        cancelled.cancel()
        #expect(cancelled.invitation == nil)
        await #expect(throws: CancellationError.self) { try await cancelled.connect() }
    }

    @Test func shortLivedInvite() throws {
        let stale = try NearbyInvitation(role: .send, scanning: nil, now: Date(timeIntervalSinceNow: -180))
        let code = try #require(stale.code)
        #expect(throws: NearbyLink.Failure.expired) { try NearbyLink(role: .receive, scanning: code) }
    }
}

extension VaultTests {
    @Test func documentSnapshotRejectsRenamedMediaAndMalformedHeaders() throws {
        let area = try TransferWorkspace()
        defer { area.discard() }
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString + ".petalvault")
        defer { try? FileManager.default.removeItem(at: source) }
        let stream = try VaultStreamCipher.newHeader()
        let wrongVersion = Data(backupVersion.dropLast()) + Data([0])
        let badTail = VaultStreamCipher.segmentSize - stream.count + VaultStreamCipher.tagSize
        let cases = [
            Data(repeating: 0x41, count: 512),
            wrongVersion + stream + Data(count: 512),
            backupVersion + Data(count: 512),
            backupVersion + stream + Data(count: VaultStreamCipher.tagSize + 4),
            backupVersion + stream + Data(count: badTail)
        ]
        for bytes in cases {
            try bytes.write(to: source, options: [.completeFileProtection])
            #expect(throws: BackupError.invalidArchive) { try area.snapshot(source) }
            #expect(!FileManager.default.fileExists(atPath: area.archive.path))
        }
    }

    @Test func coordinatedSnapshotPinsBytesAndRejectsLinksAndOverwrites() async throws {
        let area = try TransferWorkspace()
        defer { area.discard() }
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString + ".petalvault")
        let link = URL.temporaryDirectory.appending(path: UUID().uuidString + ".petalvault")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: link)
        }
        let key = BackupRecoveryKey()
        let manifest = archiveItems([VaultStreamCipher.segmentSize])
        let writer = try BackupWriter(url: source, key: key, manifest: manifest)
        try await writer.append(Data(repeating: 0xC5, count: VaultStreamCipher.segmentSize))
        try await writer.finish()
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: TransferError.invalid) { try area.snapshot(link) }
        #expect(!FileManager.default.fileExists(atPath: area.archive.path))
        try area.snapshot(source)
        let bytes = try Data(contentsOf: source)
        #expect(try Data(contentsOf: area.archive) == bytes)
        #expect(try area.archive.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(throws: (any Error).self) { try area.snapshot(source) }
        try Data(count: 10).write(to: source, options: [.completeFileProtection])
        let verified = try await VerifiedBackup.open(url: area.archive, key: key)
        #expect(verified.manifest.items.first?.id == manifest.items.first?.id)
        await verified.close()
    }

    @Test func cancelledDocumentImportNeverTakesASnapshot() async throws {
        let area = try TransferWorkspace()
        defer { area.discard() }
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString + ".petalvault")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await area.importDocument(source)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: area.archive.path))
    }
}

extension VaultTests {
    @Test func nearbyReceiptsMustMatchTheCurrentItemAndStage() async throws {
        let endpoint = TestTransferEndpoint()
        let pipe = TransferPipe(endpoint: endpoint)
        try await pipe.signal(.ready, index: 0)
        #expect(try await pipe.wantsItem(index: 0))
        try await pipe.signal(.skip, index: 1)
        #expect(try await !pipe.wantsItem(index: 1))
        try await pipe.signal(.stored, index: 1)
        await #expect(throws: TransferError.invalid) { try await pipe.expect(.stored, index: 2) }
        try await pipe.signal(.complete, index: 2)
        await #expect(throws: TransferError.invalid) { try await pipe.expect(.stored, index: 2) }
        await #expect(throws: TransferError.interrupted) { try await pipe.expect(.acknowledged, index: 2) }
        try await pipe.signal(.acknowledged, index: 2)
        try await pipe.expect(.acknowledged, index: 2)
    }

    @Test @MainActor func encryptedArchiveRestoresToAnIndependentDeviceWithoutReplacingTheOriginal() async throws {
        let sourceKey = try MLKEM1024.PrivateKey.generate()
        let destinationKey = try MLKEM1024.PrivateKey.generate()
        let destinationMaster = SymmetricKey(size: .bits256)
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let source = try sampleFile(sourceKey, bytes: photo, metadata: .init(type: .image, uti: "public.png"))
        defer { try? FileManager.default.removeItem(at: source) }
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let area = try TransferWorkspace()
        defer { area.discard() }
        let original = try Data(contentsOf: source)
        let item = try VaultFileCodec.transferItem(at: source, master: master, created: Date())
        let recovery = BackupRecoveryKey()
        let exporter = try BackupWriter(url: area.archive, key: recovery, manifest: .init(items: [item]))
        let reader = try VaultMediaReader(url: source, master: master, device: sourceKey)
        defer { reader.close() }
        try await exporter.append(reader.read(offset: 0, count: photo.count))
        try await exporter.finish()
        #expect(try Data(contentsOf: area.archive).range(of: photo) == nil)
        let key = try BackupRecoveryKey(parsing: recovery.formatted)
        let backup = try await VerifiedBackup.open(url: area.archive, key: key)
        let restored = try #require(backup.manifest.items.first)
        let metadata = VaultFileCodec.Metadata(type: restored.type, uti: restored.uti,
                                               transferID: restored.id, originalDate: restored.created)
        let writer = try VaultMediaWriter(destination: destination, metadata: metadata,
                                          master: destinationMaster, recipient: destinationKey.publicKey)
        try await backup.readItem(at: 0) { try writer.append($0) }
        await backup.close()
        try writer.prepareForPublication()
        try await writer.validateTransfer(length: restored.length)
        try writer.publish()
        let copy = try VaultMediaReader(url: destination, master: destinationMaster, device: destinationKey)
        defer { copy.close() }
        #expect(copy.transferID == item.id)
        #expect(try copy.read(offset: 0, count: photo.count) == photo)
        #expect(try Data(contentsOf: source) == original)
        #expect(try Data(contentsOf: destination) != original)
    }
}

extension VaultTests {
    @Test @MainActor func photoPickerImportsAnExtensionlessStillWithoutReencoding() async throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        try photo.write(to: source, options: [.withoutOverwriting, .completeFileProtection])
        let device = try MLKEM1024.PrivateKey.generate()
        let key = master
        let writer = try await EncryptedImport.stage(source, type: .image) { type, uti in
            try VaultMediaWriter(destination: destination, metadata: .init(type: type, uti: uti),
                                 master: key, recipient: device.publicKey)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        try writer.prepareForPublication()
        try writer.publish()
        let reader = try VaultMediaReader(url: destination, master: key, device: device)
        defer { reader.close() }
        #expect(reader.metadata.uti == "public.png")
        #expect(try reader.read(offset: 0, count: photo.count) == photo)
        #expect(try Data(contentsOf: source) == photo)
    }

    @Test func photoImportDistinguishesProviderValidationAndStorageErrors() {
        let provider = PhotoImportResult.failureMessage(SecureFileError.pickerUnavailable)
        let storage = PhotoImportResult.failureMessage(CocoaError(.fileWriteOutOfSpace))
        #expect(provider != storage)
        #expect(PhotoImportResult.failureMessage(MediaValidationError.tooLarge) == MediaValidationError.tooLarge.errorDescription)
        #expect(PhotoImportResult.failureMessage(SecurityError.encryptionFailed) == SecurityError.encryptionFailed.errorDescription)
    }
}

extension VaultTests {
    @Test func nearbyActivityPausesOnlyTheShortIdleTimer() {
        let start = ContinuousClock.now
        var state = LockDeadlines(lastActivity: start)
        let first = UUID()
        let stale = UUID()
        #expect(state.beginNearby(first, at: start) == true)
        #expect(state.beginNearby(stale, at: start) == false)
        #expect(!state.expired(at: start + .seconds(60)))
        #expect(!state.expired(at: start + .seconds(121)))
        #expect(state.expired(at: start + .seconds(300)))
        #expect(state.endNearby(stale, at: start + .seconds(125)) == false)
        #expect(state.endNearby(first, at: start + .seconds(126)) == true)
        #expect(!state.expired(at: start + .seconds(185)))
        #expect(state.expired(at: start + .seconds(186)))
        #expect(state.beginNearby(stale, at: start + .seconds(186)) == false)
    }

    @Test func nearbyActivityNeverIgnoresBackgroundOrRevivesAnExpiredSession() {
        let start = ContinuousClock.now
        let owner = UUID()
        var state = LockDeadlines(lastActivity: start)
        #expect(state.beginNearby(owner, at: start) == true)
        var background = state
        background.enteredBackground = start + .seconds(3)
        #expect(background.expired(at: start + .seconds(3)))
        #expect(background.endNearby(owner, at: start + .seconds(4)) == true)
        #expect(background.expired(at: start + .seconds(4)))
        #expect(state.endNearby(owner, at: start + .seconds(301)) == true)
        #expect(state.expired(at: start + .seconds(301)))
    }

    @Test func scannerAllowsOneFreshPreviewAndRejectsLateCallbacks() {
        var attempts = ScannerAttempts()
        let first = attempts.current
        #expect(attempts.retry(first) == true)
        #expect(first != attempts.current)
        #expect(attempts.retry(first) == false)
        #expect(attempts.retry(attempts.current) == false)
    }
}

extension VaultTests {
    @Test @MainActor func onlyCopiedFreshKeyCanResumeOneExport() throws {
        let selection = Set([URL(filePath: "/vault/one"), URL(filePath: "/vault/two")])
        let key = BackupRecoveryKey()
        let text = key.formatted
        let now = ContinuousClock.now
        let receipt = try BackupHandoff(key: key, selection: selection, now: now)
        #expect(throws: BackupError.invalidContent) { try BackupHandoff(key: key, selection: selection) }
        #expect(throws: BackupError.invalidContent) {
            try BackupHandoff(key: BackupRecoveryKey(parsing: text), selection: selection)
        }
        #expect(receipt.match(in: Array(selection) + [URL(filePath: "/vault/other")]) == selection)
        #expect(receipt.match(in: [URL(filePath: "/vault/one")]) == nil)
        #expect(receipt.resume(BackupRecoveryKey(), now: now) == nil)
        let resumed = try #require(receipt.resume(BackupRecoveryKey(parsing: text.lowercased()), now: now))
        #expect(resumed == key)
        #expect(receipt.resume(try BackupRecoveryKey(parsing: text), now: now) == nil)
        let next = try BackupHandoff(key: resumed, selection: selection, now: now)
        #expect(next.resume(try BackupRecoveryKey(parsing: text), now: now.advanced(by: .seconds(300))) == nil)
    }

    @Test @MainActor func backupClipboardIsLocalAndShortLived() throws {
        let now = Date()
        let options = RecoveryClipboard.options(now: now)
        #expect(options[.localOnly] as? Bool == true)
        #expect(options[.expirationDate] as? Date == now.addingTimeInterval(60))
        let key = BackupRecoveryKey()
        let isolated = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: isolated.name) }
        RecoveryClipboard.copy(key, to: isolated)
        #expect(isolated.numberOfItems == 1)
        let received = isolated.string.flatMap { try? BackupRecoveryKey(parsing: $0) }
        #expect(received == key)
    }
}

extension VaultTests {
    @Test func petalWaveWrapsAndOnlySavedCopiesFillTheFlower() {
        let count = FlowerLayer.petals.count
        #expect(count == 8)
        for i in 0..<count {
            let position = Double(i) / Double(count)
            #expect(PetalPulse.wave(i, turn: position) == 1)
            #expect(PetalPulse.wave(i, turn: position + 1) == 1)
            #expect(PetalPulse.wave(i, turn: position + 0.5) == 0)
            #expect(PetalPulse.fill(i, fraction: position) == 0)
            #expect(PetalPulse.fill(i, fraction: 1) == 1)
        }
        var batch = PhotoImportResult(total: 4)
        #expect(batch.fraction == 0)
        batch.recordSave()
        #expect(batch.fraction == 0.25)
        #expect(PhotoImportResult(total: 1).fraction == nil)
    }
}

extension VaultTests {
    @Test func closingFilePanelCannotLoseAResultOrConfirmCancellation() {
        var dialog = BackupDialog()
        #expect(dialog.begin(.save) == true)
        dialog.showSave = false // SwiftUI can lower the binding before completion.
        #expect(dialog.begin(.open) == false)
        #expect(dialog.finish(.save) == true)
        #expect(dialog.finish(.save) == false)
        #expect(dialog.begin(.open) == true)
        dialog.showOpen = false
        #expect(dialog.finish(.save) == false)
        #expect(dialog.finish(.open) == true)
        #expect(dialog.begin(.save) == true)
        dialog.cancel()
        #expect(dialog.finish(.save) == false)
        #expect(!dialog.showSave && !dialog.showOpen)
    }

    @Test @MainActor func dimPetalsOccludeBothLegsOfTheShackle() throws {
        for mode in [PetalIndicator.Mode.waiting, .saved(0), .saved(0.25)] {
            let view = PetalIndicator(mode: mode)
                .frame(width: 256, height: 256)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.scenePhase, .active)
            let snapshot = try #require(ImageRenderer(content: view).cgImage)
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let bitmap = try #require(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
            bitmap.draw(snapshot, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
            func blue(_ x: Int, _ y: Int) -> UInt8 { pixels[(256 * y + x) * 4 + 2] }
            #expect(blue(128, 28) > 140)
            #expect(blue(87, 100) < 100)
            #expect(blue(169, 100) < 100)
        }
    }
}

extension VaultTests {
    @Test @MainActor func exportPickerIgnoresOldResultsAndReleasesOnLock() throws {
        let area = try TransferWorkspace()
        defer { area.discard() }
        try Data("fixture".utf8).write(to: area.archive, options: [.completeFileProtection])
        let host = BackupExportPresenter.Controller()
        var saved = 0
        var cancelled = 0
        func start() throws -> UIDocumentPickerViewController {
            host.configure(archive: area.archive) { result in
                if case .success = result { saved += 1 }
                if result == nil { cancelled += 1 }
            }
            return try #require(host.picker)
        }
        let first = try start()
        host.documentPickerWasCancelled(first)
        let retry = try start()
        host.documentPicker(first, didPickDocumentsAt: [area.archive])
        #expect(saved == 0 && cancelled == 1)
        host.documentPicker(retry, didPickDocumentsAt: [area.archive])
        host.documentPickerWasCancelled(retry)
        #expect(saved == 1 && cancelled == 1)
        let last = try start()
        host.revoke()
        #expect(last.delegate == nil)
        host.documentPicker(last, didPickDocumentsAt: [area.archive])
        #expect(saved == 1 && cancelled == 1)
    }
}

extension VaultTests {
    @Test @MainActor func skippingIntroductionStillRequiresAcknowledgingLoss() {
        #expect(SetupView.Page.skipDestination == .recovery)
        #expect(SetupView.Page.protection.next == .recovery)
        #expect(LossAcknowledgment(accepted: false) == nil)
        #expect(LossAcknowledgment(accepted: true) != nil)
    }

    @Test func lockPreferencesAreLocalBoundedAndFailClosed() throws {
        let suite = "dev.pomper.PetalVault.Test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = AutoLockPreferences.load(from: defaults)
        #expect(initial.vault == .minute && initial.photos == nil && !initial.keepPlaying)
        #expect(AutoLockDelay.allCases.map(\.rawValue) == [30, 60, 120, 300])
        let updated = AutoLockPreferences(vault: .halfMinute, photos: .twoMinutes, keepPlaying: true)
        updated.save(to: defaults)
        #expect(AutoLockPreferences.load(from: defaults) == updated)
        defaults.set(Data(#"{"vault":0,"photos":9999,"keepPlaying":true}"#.utf8), forKey: AutoLockPreferences.key)
        #expect(AutoLockPreferences.load(from: defaults) == initial)
    }

    @Test func photoTimerBelongsToOneViewerAndCannotReviveExpiredSession() {
        let now = ContinuousClock.now
        let photo = UUID()
        var state = LockDeadlines(lastActivity: now)
        state.preferences = AutoLockPreferences(vault: .halfMinute, photos: .twoMinutes)
        #expect(state.beginPhoto(photo, at: now) == true)
        #expect(!state.expired(at: now + .seconds(119)))
        #expect(state.expired(at: now + .seconds(120)))
        #expect(state.endPhoto(UUID(), at: now + .seconds(5)) == false)
        #expect(state.endPhoto(photo, at: now + .seconds(70)) == true)
        #expect(!state.expired(at: now + .seconds(99)))
        #expect(state.expired(at: now + .seconds(100)))
        #expect(state.beginPhoto(UUID(), at: now + .seconds(100)) == false)
        var shorter = LockDeadlines(lastActivity: now)
        shorter.preferences = AutoLockPreferences(vault: .fiveMinutes, photos: .halfMinute)
        #expect(shorter.beginPhoto(photo, at: now) == true)
        #expect(shorter.endPhoto(photo, at: now + .seconds(30)) == false)
        #expect(shorter.expired(at: now + .seconds(30)))
    }

    @Test func onlyOptedInActivePlaybackRenewsAnUnexpiredSession() {
        let now = ContinuousClock.now
        var state = LockDeadlines(lastActivity: now)
        #expect(!state.canCountPlayback(playing: true, at: now))
        state.preferences.keepPlaying = true
        #expect(!state.canCountPlayback(playing: false, at: now))
        #expect(state.canCountPlayback(playing: true, at: now + .seconds(58)))
        #expect(!state.canCountPlayback(playing: true, at: now + .seconds(60)))
        state.enteredBackground = now
        #expect(!state.canCountPlayback(playing: true, at: now))
    }
}
