import SwiftUI

/// iPad editor: one column that splits at the shared regular-width ratio.
/// This third scheme began as the ordinary-phone implementation; no fold,
/// occlusion or native-window geometry is consulted here.
struct IPadEditorPanes: EditorPanesProviding {
    func panes(in geometry: GeometryProxy, outerHeight: CGFloat,
               horizontalSizeClass: UserInterfaceSizeClass?, occlusion: EdgeInsets,
               fullScreen: Bool) -> EditorPanes {
        let bounds = EditorPaneShapes.bounds(geometry, insets: occlusion)
        if fullScreen { return EditorPaneShapes.fullScreen(bounds) }
        return EditorPaneShapes.standard(bounds, outerHeight: outerHeight,
                                         horizontalSizeClass: horizontalSizeClass,
                                         splitsWideWindow: false)
    }
}
