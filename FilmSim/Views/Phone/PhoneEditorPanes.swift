import SwiftUI

/// Ordinary-iPhone editor: one column, plus the shared regular-width split for
/// a wide phone window. The iPad scheme has its own copy in `iPad/`; no fold,
/// occlusion or native-window geometry is consulted here.
struct PhoneEditorPanes: EditorPanesProviding {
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
