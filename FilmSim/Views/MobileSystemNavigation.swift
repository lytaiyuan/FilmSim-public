import SwiftUI
import UIKit

/// Standard navigation and toolbar content adapts to the Duo's system bar.
/// Hinge availability persists on its outer display; the system chooses the
/// bar's axis and edge rather than tying navigation to the expanded layout.
///
/// Keep the navigation container mounted when bar visibility changes, so the
/// content retains its identity when entering or leaving selection.
private struct MobileSystemNavigation: ViewModifier {
    @Environment(\.mobileNavigationLayout) private var layout
    let navigationBarVisibility: Visibility

    func body(content: Content) -> some View {
        NavigationStack {
            content
                .toolbar(navigationBarVisibility, for: .navigationBar)
                #if DEBUG
                .background(alignment: .topLeading) {
                    // System bar state is a Duo concern; the phone and iPad
                    // layouts must not install (or expose) a system-toolbar
                    // probe at all.
                    if layout.installsSystemToolbarProbe, #available(iOS 27.1, *), showsToolbarProbe {
                        MobileSystemToolbarProbe().frame(width: 1, height: 1)
                    }
                }
                #endif
        }
    }

    #if DEBUG
    private var showsToolbarProbe: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--filmsim-editor-experiment")
            || arguments.contains("--filmsim-export-experiment")
            || arguments.contains("--filmsim-camera-controls-experiment")
            || arguments.contains("--filmsim-library-deletion-experiment")
    }
    #endif
}

#if DEBUG
@available(iOS 27.1, *)
private struct MobileSystemToolbarProbe: UIViewRepresentable {
    @Environment(\.toolbarVerticalEdge) private var edge

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "system-toolbar-state"
        view.accessibilityLabel = "系统工具栏状态"
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let placement: String
        switch edge {
        case .leading?: placement = "leading"
        case .trailing?: placement = "trailing"
        case nil: placement = "horizontal"
        }
        let state: [String: Any] = ["usesSystemBars": true, "edge": placement]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return }
        view.accessibilityValue = String(decoding: data, as: UTF8.self)
    }
}
#endif

extension View {
    func mobileSystemNavigation(navigationBarVisibility: Visibility = .hidden) -> some View {
        modifier(MobileSystemNavigation(navigationBarVisibility: navigationBarVisibility))
    }
}
