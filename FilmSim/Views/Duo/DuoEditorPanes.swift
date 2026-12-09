import SwiftUI

/// Hinged-phone editor: the photo and tools are divided at the physical fold,
/// including a partially folded display, and the window's native axes are used
/// instead of a rotated compact layout.
struct DuoEditorPanes: EditorPanesProviding {
    func panes(in geometry: GeometryProxy, outerHeight: CGFloat,
               horizontalSizeClass: UserInterfaceSizeClass?, occlusion: EdgeInsets,
               fullScreen: Bool) -> EditorPanes {
        var bounds = EditorPaneShapes.bounds(geometry, insets: occlusion)
        if fullScreen { return EditorPaneShapes.fullScreen(bounds) }
        if #available(iOS 27.1, *), let region = Self.division(in: geometry)?.frame {
            let size = bounds.size
            // ReservedRegion.frame already includes its avoidance margins.
            if region.height > region.width {
                let leading = max(0, min(size.width, region.minX))
                let trailing = max(leading, min(size.width, region.maxX))
                if leading > 0, trailing < size.width {
                    return EditorPanes(horizontal: true,
                        canvas: CGSize(width: leading, height: size.height),
                        controls: CGSize(width: size.width - trailing, height: size.height),
                        spacing: trailing - leading, origin: bounds.origin)
                }
                if leading == 0 { bounds.origin.x = trailing; bounds.size.width -= trailing }
                else { bounds.size.width = leading }
            } else {
                let top = max(0, min(size.height, region.minY))
                let bottom = max(top, min(size.height, region.maxY))
                if top > 0, bottom < size.height {
                    return EditorPanes(horizontal: false,
                        canvas: CGSize(width: size.width, height: top),
                        controls: CGSize(width: size.width, height: size.height - bottom),
                        spacing: bottom - top, origin: bounds.origin)
                }
                if top == 0 { bounds.origin.y = bottom; bounds.size.height -= bottom }
                else { bounds.size.height = top }
            }
        }
        return EditorPaneShapes.standard(bounds, outerHeight: outerHeight,
                                         horizontalSizeClass: horizontalSizeClass,
                                         splitsWideWindow: true)
    }

    /// Every division this window reports, used by the layout diagnostics.
    @available(iOS 27.1, *)
    static func divisions(in geometry: GeometryProxy) -> [ReservedRegion] {
        let size = geometry.size
        return geometry.reservedRegions(kind: .division, options: .includeInactive).filter {
            let frame = $0.frame
            return !frame.isNull && frame.minX.isFinite && frame.maxX.isFinite &&
                frame.minY.isFinite && frame.maxY.isFinite &&
                frame.maxX >= 0 && frame.minX <= size.width &&
                frame.maxY >= 0 && frame.minY <= size.height
        }
    }

    /// The physical fold in this window, including an inactive one that is only
    /// a line. Nil means the display reports no usable division.
    @available(iOS 27.1, *)
    static func division(in geometry: GeometryProxy) -> ReservedRegion? {
        divisions(in: geometry).first
    }
}
