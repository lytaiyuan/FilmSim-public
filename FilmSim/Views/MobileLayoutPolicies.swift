import SwiftUI

/// Per-screen layout policies. Each screen receives a concrete policy for the
/// launch's `MobileLayoutFamily`, so shared feature code never reads device or
/// window state itself. The `.phone`, `.duo` and `.ipad` presets live in
/// `Phone/`, `Duo/` and `iPad/` and may not import each other.
struct LibraryLayoutPolicy: Equatable, Sendable {
    /// Duo only: show one continuous six-column gallery across the expanded
    /// inner display, and avoid active cameras.
    let usesExpandedGallery: Bool
    let insetsForOcclusion: Bool
    let usesSystemBrowsingToolbar: Bool
}

/// Which family-owned implementation arranges the editor's photo and tools.
/// The value travels in `EditorLayoutPolicy`; shared screens never choose a
/// family implementation from device state.
enum EditorPaneLayout: Equatable, Sendable {
    /// One column; a regular-width window splits at the shared ratio (Phone).
    case singleColumn
    /// The iPad scheme's pane geometry, initially a copy of singleColumn.
    case tablet
    /// Split at the physical fold, using the window's native axes (Duo).
    case foldPanes
}

/// The editor's pane arrangement and presentation rules for the launch's
/// family. The pane geometry itself is owned by the matching family preset.
struct EditorLayoutPolicy: Equatable, Sendable {
    /// Compact phones rotate the whole editor into a full-screen landscape
    /// preview; the Duo and iPad keep the split editor.
    let allowsLandscapeFullScreen: Bool
    /// Which family-owned pane geometry arranges the photo and tools.
    let paneLayout: EditorPaneLayout
    let insetsForOcclusion: Bool
    /// The Duo splits at the physical fold; the other families do not.
    var usesFoldPanes: Bool { paneLayout == .foldPanes }
}

/// The family-owned editor pane geometry. This is the single place that maps a
/// policy value to a concrete implementation; shared screens read only the
/// resulting `panesProvider`.
extension EditorLayoutPolicy {
    @MainActor var panesProvider: any EditorPanesProviding {
        switch paneLayout {
        case .singleColumn: PhoneEditorPanes()
        case .tablet: IPadEditorPanes()
        case .foldPanes: DuoEditorPanes()
        }
    }

    /// The physical fold region used by the editor header, when this
    /// family has one. Resolved here so the shared editor never names a
    /// family implementation outside this policy file.
    @MainActor @available(iOS 27.1, *)
    func foldDivisionFrame(in geometry: GeometryProxy) -> CGRect? {
        guard usesFoldPanes else { return nil }
        return DuoEditorPanes.division(in: geometry)?.frame
    }

    #if DEBUG
    /// The Duo fold diagnostics, resolved here so the shared editor never
    /// names a family implementation outside this policy file.
    @MainActor @available(iOS 27.1, *)
    func debugDivisions(in geometry: GeometryProxy) -> [[String: Any]]? {
        guard usesFoldPanes else { return nil }
        return DuoEditorPanes.divisions(in: geometry).map {
            ["frame": [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height],
             "active": $0.isActive] as [String: Any]
        }
    }
    #endif
}

/// How the camera presents in the launch's windows.
///
/// The Duo and iPad lay the camera chrome out in the window's native axes;
/// an ordinary phone keeps its portrait window and rotates the chrome with
/// gravity. Live-preview filling and the logical front-camera route are
/// independent: the iPad keeps the phone's centred photo rectangle and RAW
/// front policy, while the Duo fills its expanded display and captures JPEG
/// from the logical front camera.
struct CameraLayoutPolicy: Equatable, Sendable {
    let nativeWindowAxes: Bool
    /// The live image fills the whole window (cropped) instead of the
    /// shared centred photo rectangle.
    let fillsWindowWithPreview: Bool
    /// The logical front camera must produce a true JPEG; other families
    /// may use an AVFoundation RAW front format when one exists.
    let frontCameraRequiresJPEG: Bool
    let insetsForOcclusion: Bool
}

/// Sheet chrome is presentation, not behaviour: the phone and iPad keep the
/// app's own heading and swipe dismissal, while the Duo follows the system
/// sheet's navigation bar. Choosing it here keeps `MobileImportSheet` free of
/// device-family checks.
struct SheetLayoutPolicy: Equatable, Sendable {
    let usesSystemChrome: Bool
}

/// The Duo carries a system-toolbar diagnostic probe; the phone and iPad must
/// not install it (or make the navigation stack observe system bars). Shared
/// navigation code reads this policy instead of the device family.
struct NavigationLayoutPolicy: Equatable, Sendable {
    let installsSystemToolbarProbe: Bool
}

/// The policy set for one launch's family. Each value is a concrete policy
/// preset owned by that family's folder; the app root injects them into the
/// environment and shared screens only ever read them.
extension MobileLayoutFamily {
    var libraryPolicy: LibraryLayoutPolicy {
        switch self {
        case .phone: .phone
        case .duo: .duo
        case .ipad: .ipad
        }
    }

    var editorPolicy: EditorLayoutPolicy {
        switch self {
        case .phone: .phone
        case .duo: .duo
        case .ipad: .ipad
        }
    }

    var cameraPolicy: CameraLayoutPolicy {
        switch self {
        case .phone: .phone
        case .duo: .duo
        case .ipad: .ipad
        }
    }

    var sheetPolicy: SheetLayoutPolicy {
        switch self {
        case .phone: .phone
        case .duo: .duo
        case .ipad: .ipad
        }
    }

    var navigationPolicy: NavigationLayoutPolicy {
        switch self {
        case .phone: .phone
        case .duo: .duo
        case .ipad: .ipad
        }
    }
}

private struct MobileLibraryLayoutKey: EnvironmentKey {
    static let defaultValue = LibraryLayoutPolicy.phone
}

private struct MobileEditorLayoutKey: EnvironmentKey {
    static let defaultValue = EditorLayoutPolicy.phone
}

private struct MobileCameraLayoutKey: EnvironmentKey {
    static let defaultValue = CameraLayoutPolicy.phone
}

private struct MobileSheetLayoutKey: EnvironmentKey {
    static let defaultValue = SheetLayoutPolicy.phone
}

private struct MobileNavigationLayoutKey: EnvironmentKey {
    static let defaultValue = NavigationLayoutPolicy.phone
}

extension EnvironmentValues {
    var mobileLibraryLayout: LibraryLayoutPolicy {
        get { self[MobileLibraryLayoutKey.self] }
        set { self[MobileLibraryLayoutKey.self] = newValue }
    }
    var mobileEditorLayout: EditorLayoutPolicy {
        get { self[MobileEditorLayoutKey.self] }
        set { self[MobileEditorLayoutKey.self] = newValue }
    }
    var mobileCameraLayout: CameraLayoutPolicy {
        get { self[MobileCameraLayoutKey.self] }
        set { self[MobileCameraLayoutKey.self] = newValue }
    }
    var mobileSheetLayout: SheetLayoutPolicy {
        get { self[MobileSheetLayoutKey.self] }
        set { self[MobileSheetLayoutKey.self] = newValue }
    }
    var mobileNavigationLayout: NavigationLayoutPolicy {
        get { self[MobileNavigationLayoutKey.self] }
        set { self[MobileNavigationLayoutKey.self] = newValue }
    }
}

/// Bridge from a policy flag to the edge insets a screen applies. The Duo
/// occlusion regions are resolved here, so shared screens never name them and
/// the other families simply return zero.
enum MobileLayoutInsets {
    static func resolve(_ enabled: Bool, in geometry: GeometryProxy) -> EdgeInsets {
        guard enabled else { return EdgeInsets() }
        return MobileOcclusionInsets.resolve(geometry).edgeInsets
    }
}
