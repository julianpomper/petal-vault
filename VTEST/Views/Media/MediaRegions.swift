import SwiftUI

/// The preview and its controls share one safe area when flat. On a partial
/// fold, keep the same renderer alive and move controls to the near pane.
struct MediaRegions {
    let media: CGRect
    let controls: CGRect
    var divided: Bool { media != controls }

    init(_ geometry: GeometryProxy) {
        let division: CGRect?
        #if targetEnvironment(macCatalyst)
        division = nil
        #else
        if #available(iOS 27.1, *) {
            division = geometry.reservedRegions(kind: .division).first?.frame
        } else {
            division = nil
        }
        #endif
        self.init(size: geometry.size, division: division)
    }

    init(size: CGSize, division: CGRect?) {
        let bounds = CGRect(origin: .zero, size: size)
        if let fold = division?.intersection(bounds), !fold.isEmpty {
            let gap: CGFloat = 12
            if fold.height > fold.width, min(fold.minX, size.width - fold.maxX) >= 212 {
                media = CGRect(x: 0, y: 0, width: fold.minX - gap, height: size.height)
                controls = CGRect(x: fold.maxX + gap, y: 0, width: size.width - fold.maxX - gap, height: size.height)
                return
            }
            if fold.width > fold.height, min(fold.minY, size.height - fold.maxY) >= 180 {
                media = CGRect(x: 0, y: 0, width: size.width, height: fold.minY - gap)
                controls = CGRect(x: 0, y: fold.maxY + gap, width: size.width, height: size.height - fold.maxY - gap)
                return
            }
        }
        media = bounds
        controls = bounds
    }
}

extension View {
    func placed(in region: CGRect) -> some View {
        frame(width: region.width, height: region.height)
            .position(x: region.midX, y: region.midY)
    }
}
