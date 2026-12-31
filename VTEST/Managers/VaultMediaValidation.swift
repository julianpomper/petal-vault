import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum MediaValidationError: LocalizedError, Equatable {
    case tooLarge, unreadable

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            String(localized: "Choose a photo up to 64 MB and 100 megapixels, with no side longer than 32,768 pixels.", comment: "Size limits for still photos")
        case .unreadable:
            String(localized: "This item is damaged or in a format this device can’t display.", comment: "Media validation failed")
        }
    }
}

/// Check encoded length and decoded dimensions independently before importing.
enum VaultMediaValidation {
    /// Treat incoming bytes as untrusted even after transport or backup authentication.
    /// AVFoundation only sees a revocable resource loader. Images have a strict byte cap.
    static func validateIncoming(_ reader: VaultMediaReader) async throws {
        try Task.checkCancellation()
        switch reader.metadata.type {
        case .image:
            try checkPhotoLength(reader.byteCount)
            var bytes = Data(capacity: Int(reader.byteCount))
            defer { bytes.resetBytes(in: bytes.indices) }
            while bytes.count < reader.byteCount {
                let count = min(VaultStreamCipher.segmentSize, Int(reader.byteCount) - bytes.count)
                bytes.append(try reader.read(offset: Int64(bytes.count), count: count))
            }
            try Task.checkCancellation()
            _ = try validatePhoto(bytes)
        case .video:
            let loader = EncryptedAssetResourceLoader(reader: reader)
            defer { loader.close() }
            try await withTaskCancellationHandler {
                try await validateVideo(loader.makeAsset())
            } onCancel: { loader.close() }
        case .unknown:
            throw MediaValidationError.unreadable
        }
    }

    /// Require a real, decodable video frame. Audio-only files can also be playable.
    static func validateVideo(_ asset: AVURLAsset) async throws {
        let (playable, protected) = try await asset.load(.isPlayable, .hasProtectedContent)
        guard playable, !protected,
              let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.isPlayable) else { throw MediaValidationError.unreadable }
        try Task.checkCancellation()
        let frames = AVAssetImageGenerator(asset: asset)
        frames.maximumSize = CGSize(width: 320, height: 320)
        _ = try await frames.image(at: .zero)
    }

    static func checkPhotoLength(_ count: Int64) throws {
        guard count > 0 else { throw MediaValidationError.unreadable }
        guard count <= 64_000_000 else { throw MediaValidationError.tooLarge }
    }

    static func checkPhotoDimensions(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw MediaValidationError.unreadable }
        guard width <= 32_768, height <= 32_768, width * height <= 100_000_000 else {
            throw MediaValidationError.tooLarge
        }
    }

    static func validatePhoto(_ bytes: Data) throws -> String {
        try checkPhotoLength(Int64(bytes.count))
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true else {
            throw MediaValidationError.unreadable
        }
        _ = try thumbnail(source, maxSide: 512)
        return identifier as String
    }

    static func decodePhoto(_ bytes: Data) throws -> UIImage {
        try checkPhotoLength(Int64(bytes.count))
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
            throw MediaValidationError.unreadable
        }
        return UIImage(cgImage: try thumbnail(source, maxSide: 4096))
    }

    private static func thumbnail(_ source: CGImageSource, maxSide: Int) throws -> CGImage {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw MediaValidationError.unreadable
        }
        try checkPhotoDimensions(width: width, height: height)
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw MediaValidationError.unreadable
        }
        return image
    }
}
