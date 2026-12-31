//
//  ZoomableImageView.swift
//  VTEST
//
//

import SwiftUI

enum PhotoPan {
    static func bounded(_ proposed: CGSize, scale: CGFloat, image: CGSize, viewport: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height)
        func limit(_ distance: CGFloat, side: CGFloat, available: CGFloat) -> CGFloat {
            let extent = max(0, (side * fit * scale - available) / 2)
            return min(extent, max(-extent, distance))
        }
        return CGSize(width: limit(proposed.width, side: image.width, available: viewport.width),
                      height: limit(proposed.height, side: image.height, available: viewport.height))
    }
}

/// A view that allows pinch-to-zoom, pan, and double-tap zoom gestures on an image
struct ZoomableImageView: View {
    let image: UIImage
    let onFailure: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    
    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 5.0
    
    var body: some View {
        GeometryReader { geometry in
            ProtectedPhotoSurface(image: image, onFailure: onFailure)
                .aspectRatio(image.size, contentMode: .fit)
                .scaleEffect(scale)
                .offset(PhotoPan.bounded(offset, scale: scale, image: image.size, viewport: geometry.size))
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .onChange(of: geometry.size) { _, viewport in constrainPan(to: viewport) }
                .onChange(of: scale) { _, _ in constrainPan(to: geometry.size) }
                .contentShape(Rectangle())
                .gesture(magnificationGesture)
                .gesture(dragGesture(in: geometry.size))
                .gesture(doubleTapGesture)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(Text("Private photo", comment: "VoiceOver label in encrypted image viewer"))
                .accessibilityIgnoresInvertColors(true)
                .accessibilityValue(Text(scale, format: .percent))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: scale = min(maxScale, scale + 1)
                    case .decrement: scale = max(minScale, scale - 1)
                    @unknown default: break
                    }
                    if scale == minScale { offset = .zero; lastOffset = .zero }
                    AppSecurityManager.shared.recordActivity()
                }
        }
    }
    
    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let delta = value.magnification / lastScale
                lastScale = value.magnification
                let newScale = scale * delta
                scale = max(minScale, min(newScale, maxScale))
            }
            .onEnded { _ in
                lastScale = 1.0
                AppSecurityManager.shared.recordActivity()
                if scale <= minScale {
                    scale = minScale
                    offset = .zero
                    lastOffset = .zero
                }
            }
    }
    
    private func constrainPan(to viewport: CGSize) {
        offset = PhotoPan.bounded(offset, scale: scale, image: image.size, viewport: viewport)
        lastOffset = offset
    }

    private func dragGesture(in viewport: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1.0 else { return }
                let newOffset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = PhotoPan.bounded(newOffset, scale: scale, image: image.size, viewport: viewport)
            }
            .onEnded { _ in
                AppSecurityManager.shared.recordActivity()
                lastOffset = offset
            }
    }
    
    private var doubleTapGesture: some Gesture {
        TapGesture(count: 2)
            .onEnded {
                AppSecurityManager.shared.recordActivity()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    scale = scale > minScale ? minScale : 2
                    offset = .zero
                    lastOffset = .zero
                }
            }
    }
}
