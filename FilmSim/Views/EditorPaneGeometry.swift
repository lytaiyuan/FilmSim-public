import SwiftUI

/// Where the photo and the tool panel sit inside the editor. Both layouts
/// return this same value; only the layout that computes it differs.
struct EditorPanes {
    let horizontal: Bool
    let canvas: CGSize
    let controls: CGSize
    var spacing: CGFloat = 0
    var origin: CGPoint = .zero
}

/// Chooses the editor's pane arrangement. `.singleColumn` keeps one column and
/// lets a regular-width window split at 38 %; `.tablet` is the iPad scheme's
/// own copy of that shape; `.foldPanes` additionally divides at the physical
/// fold. The three implementations live in `Phone/`, `Duo/` and `iPad/`.
@MainActor
protocol EditorPanesProviding {
    func panes(in geometry: GeometryProxy, outerHeight: CGFloat,
               horizontalSizeClass: UserInterfaceSizeClass?, occlusion: EdgeInsets,
               fullScreen: Bool) -> EditorPanes
}

/// Pane shapes shared by every layout. The panel budget is independent of the
/// family: tool and stage changes must not move the photo's viewport.
enum EditorPaneShapes {
    static func horizontal(_ bounds: CGRect) -> EditorPanes {
        let width = min(bounds.width / 2, min(360, max(280, bounds.width * 0.38)))
        return EditorPanes(horizontal: true,
            canvas: CGSize(width: bounds.width - width, height: bounds.height),
            controls: CGSize(width: width, height: bounds.height), origin: bounds.origin)
    }

    static func vertical(_ bounds: CGRect, outerHeight: CGFloat) -> EditorPanes {
        let desiredPanel = outerHeight >= 600
            ? min(300, max(270, outerHeight * 0.36))
            : min(270, max(210, outerHeight * 0.34))
        // Short windows must leave room for the picture as well as the tools.
        let controlsHeight = min(103 + desiredPanel, bounds.height * 0.65)
        return EditorPanes(horizontal: false,
            canvas: CGSize(width: bounds.width, height: bounds.height - controlsHeight),
            controls: CGSize(width: bounds.width, height: controlsHeight), origin: bounds.origin)
    }

    /// The ordinary pane arrangement used by the phone and iPad schemes, and
    /// as the Duo's non-fold fallback. A phone or iPad only splits a
    /// landscape window at regular width; a Duo also splits its native
    /// landscape window, whose compact width is not a size-class decision.
    /// Callers pass `splitsWideWindow`; the algorithm itself lives here so
    /// the UI implementations cannot drift.
    static func standard(_ bounds: CGRect, outerHeight: CGFloat,
                         horizontalSizeClass: UserInterfaceSizeClass?,
                         splitsWideWindow: Bool) -> EditorPanes {
        if bounds.width > bounds.height, splitsWideWindow || horizontalSizeClass == .regular {
            return horizontal(bounds)
        }
        return vertical(bounds, outerHeight: outerHeight)
    }

    static func fullScreen(_ bounds: CGRect) -> EditorPanes {
        EditorPanes(horizontal: false, canvas: bounds.size,
                    controls: CGSize(width: bounds.width, height: 0), origin: bounds.origin)
    }

    static func bounds(_ geometry: GeometryProxy, insets occlusion: EdgeInsets) -> CGRect {
        CGRect(x: occlusion.leading, y: occlusion.top,
               width: max(0, geometry.size.width - occlusion.leading - occlusion.trailing),
               height: max(0, geometry.size.height - occlusion.top - occlusion.bottom))
    }
}
