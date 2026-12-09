/// Layouts for iPad. This third scheme started as a copy of the ordinary
/// iPhone presets so the tablet owns an independent file that can diverge
/// without touching `Phone/`. Nothing in this file may read hinge state,
/// reserved regions, occlusion regions or system-bar availability.
extension LibraryLayoutPolicy {
    static let ipad = LibraryLayoutPolicy(usesExpandedGallery: false, insetsForOcclusion: false,
                                         usesSystemBrowsingToolbar: false)
}

extension EditorLayoutPolicy {
    /// The iPad keeps the split editor: unlike a compact phone it does not
    /// rotate the window into a full-screen landscape preview. This is the
    /// one behavioural value that intentionally differs from the phone copy.
    static let ipad = EditorLayoutPolicy(allowsLandscapeFullScreen: false,
                                         paneLayout: .tablet,
                                         insetsForOcclusion: false)
}

extension CameraLayoutPolicy {
    /// The tablet window can already be landscape, so the camera lays its
    /// chrome out in the window's native axes instead of rotating a
    /// portrait canvas with gravity. It keeps the phone's centred preview
    /// rectangle and RAW front-camera policy.
    static let ipad = CameraLayoutPolicy(nativeWindowAxes: true,
                                         fillsWindowWithPreview: false,
                                         frontCameraRequiresJPEG: false,
                                         insetsForOcclusion: false)
}

extension SheetLayoutPolicy {
    static let ipad = SheetLayoutPolicy(usesSystemChrome: false)
}

extension NavigationLayoutPolicy {
    static let ipad = NavigationLayoutPolicy(installsSystemToolbarProbe: false)
}
