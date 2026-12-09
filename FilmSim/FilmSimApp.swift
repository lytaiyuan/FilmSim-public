import SwiftUI
import UIKit

@main
struct FilmSimApp: App {
    @UIApplicationDelegateAdaptor(FilmSimAppDelegate.self) private var appDelegate
    /// The launch's UI layout. Resolved once here; feature code only ever sees
    /// the resulting layout policies, never the device family.
    @State private var layoutFamily = MobileLayoutResolver.current()
    #if DEBUG
    private var rawMatrixFolder: String? {
        let arguments = ProcessInfo.processInfo.arguments
        for flag in ["--raw-matrix", "--filmsim-raw-matrix"] {
            if let index = arguments.firstIndex(of: flag), index + 1 < arguments.count {
                return arguments[index + 1]
            }
        }
        return nil
    }
    private var rawMemoryExperimentFolder: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--filmsim-raw-memory-experiment") else { return nil }
        return index + 1 < arguments.count ? arguments[index + 1] : ""
    }
    private var cameraExperimentFolder: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--filmsim-camera-experiment") else { return nil }
        return index + 1 < arguments.count ? arguments[index + 1] : ""
    }
    #endif
    var body: some Scene {
        WindowGroup {
            Group {
            #if DEBUG
            if let folder = rawMatrixFolder { RawMatrixExperimentView(folderName: folder) }
            else if let folder = rawMemoryExperimentFolder { RawPipelineMemoryExperimentView(folderName: folder) }
            else if let folder = cameraExperimentFolder { MobileCameraExperimentView(folderName: folder) }
            else if ProcessInfo.processInfo.arguments.contains("--filmsim-frame-experiment") { FrameExperimentView() }
            else if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") { EditorExperimentView() }
            else if ProcessInfo.processInfo.arguments.contains("--filmsim-export-experiment") { ExportExperimentView() }
            else {
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--filmsim-camera-controls-experiment") { CameraControlsExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-capture-review-experiment") { CameraReviewExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-thumbnail-experiment") { ThumbnailExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-library-order-experiment") { LibraryOrderingExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-capture-experiment") { CameraWorkflowExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-library-deletion-experiment") { LibraryDeletionExperimentView() }
                else if ProcessInfo.processInfo.arguments.contains("--filmsim-photo-import-experiment") { PhotoImportExperimentView() }
                else { ContentView() }
                #else
                ContentView()
                #endif
            }
            #else
            ContentView()
            #endif
            }
            .background(alignment: .topLeading) {
                FilmSimTypographyAnchor().frame(width: 1, height: 1)
            }
            .dynamicTypeSize(.large)
            .mobileAdaptiveInterfaceOrientation(layoutFamily)
        }
    }
}

/// Pin UIKit as well as SwiftUI. A scene override also reaches presented
/// controllers and additional app windows, without changing device settings.
@MainActor
private struct FilmSimTypographyAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> FilmSimTypographyAnchorView { FilmSimTypographyAnchorView(frame: .zero) }
    func updateUIView(_ view: FilmSimTypographyAnchorView, context: Context) {
        #if DEBUG
        view.dynamicTypeDescription = String(describing: context.environment.dynamicTypeSize)
        view.refreshDiagnostics()
        #endif
    }
}

@MainActor
private final class FilmSimTypographyAnchorView: UIView {
    #if DEBUG
    var dynamicTypeDescription = ""
    private let diagnostics = ProcessInfo.processInfo.arguments.contains("--standard-text-regression")
    private var contentSizeObserver: NSObjectProtocol?
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        #if DEBUG
        if diagnostics {
            isAccessibilityElement = true
            accessibilityIdentifier = "typography-policy-state"
            accessibilityLabel = "界面字号状态"
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: FilmSimTypographyAnchorView, _: UITraitCollection) in
                view.refreshDiagnostics()
            }
            contentSizeObserver = NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification,
                object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refreshDiagnostics() }
                }
        }
        #endif
    }
    required init?(coder: NSCoder) { return nil }

    deinit {
        #if DEBUG
        if let contentSizeObserver { NotificationCenter.default.removeObserver(contentSizeObserver) }
        #endif
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Always install the override, even when the current system setting is
        // already Large, so a later system text-size change cannot leak in.
        window?.windowScene?.traitOverrides.preferredContentSizeCategory = .large
        #if DEBUG
        refreshDiagnostics()
        #endif
    }

    #if DEBUG
    override var accessibilityValue: String? {
        get { diagnostics ? diagnosticValue : super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    func refreshDiagnostics() {
        guard diagnostics else { return }
        super.accessibilityValue = diagnosticValue
    }

    private var diagnosticValue: String? {
        guard let window, let scene = window.windowScene else { return nil }
        let state: [String: Any] = ["dynamicType": dynamicTypeDescription,
            "sceneCategory": scene.traitCollection.preferredContentSizeCategory.rawValue,
            "windowCategory": window.traitCollection.preferredContentSizeCategory.rawValue,
            "rootControllerCategory": window.rootViewController?.traitCollection.preferredContentSizeCategory.rawValue ?? "",
            "screenCategory": scene.screen.traitCollection.preferredContentSizeCategory.rawValue,
            "bodyPointSize": UIFont.preferredFont(forTextStyle: .body, compatibleWith: scene.traitCollection).pointSize]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    #endif
}
