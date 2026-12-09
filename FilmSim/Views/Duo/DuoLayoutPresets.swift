import SwiftUI
import UIKit

/// Duo UI policies, plus the hinge window observer below. The expanded gallery
/// columns and occlusion regions live beside this file in `Views/Duo`;
/// together they are the only Duo-specific UI, and shared feature code never
/// imports any of them.
extension LibraryLayoutPolicy {
    static let duo = LibraryLayoutPolicy(usesExpandedGallery: true, insetsForOcclusion: true,
                                        usesSystemBrowsingToolbar: true)
}

extension EditorLayoutPolicy {
    static let duo = EditorLayoutPolicy(allowsLandscapeFullScreen: false,
                                        paneLayout: .foldPanes,
                                        insetsForOcclusion: true)
}

extension CameraLayoutPolicy {
    static let duo = CameraLayoutPolicy(nativeWindowAxes: true,
                                        fillsWindowWithPreview: true,
                                        frontCameraRequiresJPEG: true,
                                        insetsForOcclusion: true)
}

extension SheetLayoutPolicy {
    static let duo = SheetLayoutPolicy(usesSystemChrome: true)
}

extension NavigationLayoutPolicy {
    static let duo = NavigationLayoutPolicy(installsSystemToolbarProbe: true)
}

/// The hinge observer and window diagnostics for the Duo. This is the only
/// place in the app that installs `UIHingeInteraction`; the shared orientation
/// manager only receives the resulting availability and remains usable by an
/// ordinary phone or iPad (which install their own probes instead).
///
/// Each visible root or full-screen presentation owns an observer, separate
/// from motion leases so the gallery does not need to start motion updates.
@MainActor
final class DuoInterfaceOrientationAnchorView: UIView {
    private let token = UUID()
    private weak var registeredScene: UIWindowScene?
    private var hingeExpanded = false
    private var hingeAvailable = false
    private var hingeStatus = 0
    private weak var hingeScene: UIWindowScene?
    private var revision: UInt64 = 0
    private var hingeInteraction: AnyObject?
    private var activationObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                self.hingeScene = self.window?.windowScene
                // Hinge availability identifies a hinged phone even while
                // closed. Bar placement itself remains the system's decision.
                self.hingeAvailable = update.hinge != nil
                self.hingeStatus = update.hinge?.status.rawValue ?? 0
                switch update.hinge?.status {
                case .partiallyOpen?, .fullyOpen?: self.hingeExpanded = true
                default: self.hingeExpanded = false
                }
                self.publish()
            }
            hingeInteraction = interaction
            addInteraction(interaction)
        }
    }

    required init?(coder: NSCoder) { return nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let next = window?.windowScene
        if next !== registeredScene {
            detach()
            registeredScene = next
            installActivationObserver(for: next)
        }
        publish()
    }

    /// Hinge updates are input events. A fold that happens while the scene is
    /// inactive may not deliver a callback, so re-arm the interaction when the
    /// scene returns instead of trusting the last state forever.
    private func installActivationObserver(for scene: UIWindowScene?) {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        guard let scene else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: scene, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshHingeState() }
        }
    }

    private func refreshHingeState() {
        guard #available(iOS 27.1, *), let interaction = hingeInteraction as? UIHingeInteraction else { return }
        interaction.isEnabled = false
        interaction.isEnabled = true
        publish()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshDiagnostics()
    }

    func detach() {
        revision &+= 1
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        if let registeredScene {
            MobileCameraOrientation.shared.setHingeAvailable(false, token: token, scene: registeredScene)
        }
        registeredScene = nil
    }

    func publish() {
        revision &+= 1
        let expected = revision
        // Hinge callbacks can arrive while SwiftUI installs the anchor. Publish
        // the environment on the next main-actor turn, discarding stale updates.
        Task { @MainActor [weak self] in
            guard let self, self.revision == expected else { return }
            if let scene = self.registeredScene {
                // Orientation policy is a hinge/window decision: any hinged
                // display may rotate, not only the expanded inner one.
                MobileCameraOrientation.shared.setHingeAvailable(self.hingeAvailable, token: self.token, scene: scene)
            }
            self.refreshDiagnostics()
        }
    }

    func refreshDiagnostics() {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment"), window != nil else { return }
        isAccessibilityElement = true
        accessibilityIdentifier = "interface-orientation-policy"
        accessibilityLabel = "窗口方向策略"
        #endif
    }

    #if DEBUG
    // Read geometry on demand: rotating the inner display may leave the
    // one-point anchor's own bounds unchanged, without another layout pass.
    override var accessibilityValue: String? {
        get { diagnosticSnapshot() ?? super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    private func diagnosticSnapshot() -> String? {
        guard ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment"),
              let window, let scene = window.windowScene else { return nil }
        var state: [String: Any] = [
            "expandedDisplay": expandedInCurrentScene,
            "systemBars": systemBarsInCurrentScene,
            "hingeStatus": hingeStatus,
            "supportedMask": MobileCameraOrientation.shared.supportedOrientations(for: window).rawValue,
            "interfaceOrientation": scene.effectiveGeometry.interfaceOrientation.rawValue,
            "windowFrame": [window.bounds.minX, window.bounds.minY, window.bounds.width, window.bounds.height],
            "declaredOrientations": Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") ?? [],
            "physicalOrientation": UIDevice.current.orientation.rawValue
        ]
        if #available(iOS 26.0, *) {
            state["interfaceOrientationLocked"] = scene.effectiveGeometry.isInterfaceOrientationLocked
        }
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    #endif

    private var expandedInCurrentScene: Bool {
        hingeExpanded && systemBarsInCurrentScene
    }

    private var systemBarsInCurrentScene: Bool {
        guard let scene = registeredScene, hingeScene === scene, window?.windowScene === scene else { return false }
        return hingeAvailable && window?.traitCollection.userInterfaceIdiom == .phone
    }
}

@MainActor
struct DuoInterfaceOrientationAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> DuoInterfaceOrientationAnchorView {
        DuoInterfaceOrientationAnchorView(frame: .zero)
    }
    func updateUIView(_ view: DuoInterfaceOrientationAnchorView, context: Context) {
        view.refreshDiagnostics()
    }
    static func dismantleUIView(_ view: DuoInterfaceOrientationAnchorView, coordinator: ()) { view.detach() }
}
