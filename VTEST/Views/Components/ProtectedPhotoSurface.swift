import AVFoundation
import SwiftUI

/// The only surface used to display a decrypted still. If the protected layer
/// cannot render a frame, keep the image offscreen and show a text error.
struct ProtectedPhotoSurface: UIViewRepresentable {
    let image: UIImage
    let onFailure: @MainActor () -> Void

    func makeUIView(context: Context) -> Surface {
        Surface()
    }

    func updateUIView(_ surface: Surface, context: Context) {
        if !surface.show(image) {
            Task { @MainActor in onFailure() }
        }
    }

    static func dismantleUIView(_ surface: Surface, coordinator: ()) {
        surface.clear()
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        private weak var renderedImage: UIImage?

        func show(_ image: UIImage) -> Bool {
            guard image !== renderedImage else { return true }
            guard let display = layer as? AVSampleBufferDisplayLayer else { return false }
            display.preventsCapture = true
            display.videoGravity = .resizeAspect
            guard display.preventsCapture, let sample = try? Self.frame(for: image) else {
                clear()
                return false
            }
            renderedImage = image
            display.sampleBufferRenderer.enqueue(sample)
            return true
        }

        func clear() {
            (layer as? AVSampleBufferDisplayLayer)?.sampleBufferRenderer.flush(removingDisplayedImage: true)
            renderedImage = nil
        }

        private static func frame(for image: UIImage) throws -> CMSampleBuffer {
            let buffer = try pixels(for: image)
            let format = try CMVideoFormatDescription(imageBuffer: buffer)
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
            sample.sampleAttachments[0][.displayImmediately] = true
            return sample
        }

        private static func pixels(for image: UIImage) throws -> CVPixelBuffer {
            let width = Int((image.size.width * image.scale).rounded())
            let height = Int((image.size.height * image.scale).rounded())
            var output: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
            guard width > 0, height > 0,
                  CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &output) == kCVReturnSuccess,
                  let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else {
                throw CocoaError(.coderInvalidValue)
            }
            defer { CVPixelBufferUnlockBaseAddress(output, []) }
            let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let bytes = CVPixelBufferGetBaseAddress(output),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(output), space: space,
                                          bitmapInfo: format) else { throw CocoaError(.coderInvalidValue) }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height), blendMode: .copy, alpha: 1)
            return output
        }
    }
}
