/// Layouts for ordinary iPhones. Nothing in this file may read hinge state,
/// reserved regions, occlusion regions or system-bar availability: an iPhone
/// runs this policy exclusively, so a false hinge report can never reach it.
extension LibraryLayoutPolicy {
    static let phone = LibraryLayoutPolicy(usesExpandedGallery: false, insetsForOcclusion: false,
                                          usesSystemBrowsingToolbar: false)
}

extension EditorLayoutPolicy {
    static let phone = EditorLayoutPolicy(allowsLandscapeFullScreen: true,
                                          paneLayout: .singleColumn,
                                          insetsForOcclusion: false)
}

extension CameraLayoutPolicy {
    static let phone = CameraLayoutPolicy(nativeWindowAxes: false,
                                          fillsWindowWithPreview: false,
                                          frontCameraRequiresJPEG: false,
                                          insetsForOcclusion: false)
}

extension SheetLayoutPolicy {
    static let phone = SheetLayoutPolicy(usesSystemChrome: false)
}

extension NavigationLayoutPolicy {
    static let phone = NavigationLayoutPolicy(installsSystemToolbarProbe: false)
}
