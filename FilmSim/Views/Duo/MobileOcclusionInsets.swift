import SwiftUI

/// Active occlusion reserved regions that cut into a view: the front cameras
/// and the Dynamic Island. The fold is a *division* region, not an occlusion,
/// so it is deliberately not queried for insets here.
///
/// Only active regions are requested: the inner front camera is hidden until
/// it is in use, and reserving its space while inactive would push controls
/// away from the display edge for no reason.
struct MobileOcclusionInsets: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0

    var isEmpty: Bool { top == 0 && leading == 0 && bottom == 0 && trailing == 0 }

    var edgeInsets: EdgeInsets {
        EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)
    }

    static func resolve(_ geometry: GeometryProxy) -> MobileOcclusionInsets {
        guard #available(iOS 27.1, *) else { return MobileOcclusionInsets() }
        return geometry.mobileOcclusionInsets
    }
}

@available(iOS 27.1, *)
private extension GeometryProxy {
    var mobileOcclusionInsets: MobileOcclusionInsets {
        let bounds = CGRect(origin: .zero, size: size)
        var insets = MobileOcclusionInsets()
        for region in reservedRegions(kind: .occlusion) {
            let frame = region.frame
            guard !frame.isNull, frame.width > 0, frame.height > 0,
                  frame.intersects(bounds) else { continue }
            // Count the region as an inset on the edge it occupies. A corner
            // camera therefore reserves its whole corner, not just one axis.
            if frame.midY < bounds.midY {
                insets.top = max(insets.top, min(bounds.maxY, frame.maxY))
            } else {
                insets.bottom = max(insets.bottom, bounds.maxY - max(bounds.minY, frame.minY))
            }
            if frame.midX < bounds.midX {
                insets.leading = max(insets.leading, min(bounds.maxX, frame.maxX))
            } else {
                insets.trailing = max(insets.trailing, bounds.maxX - max(bounds.minX, frame.minX))
            }
        }
        return insets
    }
}
