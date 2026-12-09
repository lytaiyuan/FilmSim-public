import ImageIO
import SwiftUI
import UIKit

@MainActor
private enum ThumbnailMemoryCache {
    static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1_024 * 1_024
        return cache
    }()
}

/// The grid only decodes the thumbnail URL. Full source pixels never become a
/// UIImage here; a scrolling library therefore does not retain one RAW per cell.
@MainActor
struct PhotoThumbnail: View {
    let url: URL
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            MobileTheme.raised
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(MobileTheme.secondary.opacity(0.5))
            }
        }
        // Filling the cell makes the image itself bigger than the cell: a
        // landscape source is nearly twice the column's width, a square one is
        // taller than the 0.86 row. Without this frame the ZStack reports that
        // filled size, so the cell's layout and hit region grow past the grid
        // cell; `.clipped()` then cuts only the drawing, and a tap on the
        // neighbour lands on this overflowing image instead. Bound the box
        // first, then clip.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        // Clipping is a drawing operation; keep the interactive region inside
        // the same box so an edge tap cannot reach a neighbour's overflow.
        .contentShape(Rectangle())
        .task(id: url) {
            guard !Task.isCancelled else { return }
            image = nil
            if let cached = ThumbnailMemoryCache.images.object(forKey: url as NSURL) {
                image = cached
                return
            }
            let sourceURL = url
            let decoded = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 384,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            guard !Task.isCancelled, let decoded else { return }
            let result = UIImage(cgImage: decoded)
            ThumbnailMemoryCache.images.setObject(result, forKey: sourceURL as NSURL,
                cost: decoded.bytesPerRow * decoded.height)
            image = result
        }
    }
}
