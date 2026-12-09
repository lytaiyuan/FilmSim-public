import SwiftUI
import UIKit
import Observation
@preconcurrency import CoreMotion

private struct MobileCameraControlRotationKey: EnvironmentKey {
    static let defaultValue = Angle.zero
}

private struct MobileCameraLayoutOrientationKey: EnvironmentKey {
    static let defaultValue = UIDeviceOrientation.portrait
}

private struct MobileExpandedDisplayKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var mobileUsesExpandedDisplay: Bool {
        get { self[MobileExpandedDisplayKey.self] }
        set { self[MobileExpandedDisplayKey.self] = newValue }
    }
    var mobileCameraControlRotation: Angle {
        get { self[MobileCameraControlRotationKey.self] }
        set { self[MobileCameraControlRotationKey.self] = newValue }
    }
    var mobileCameraLayoutOrientation: UIDeviceOrientation {
        get { self[MobileCameraLayoutOrientationKey.self] }
        set { self[MobileCameraLayoutOrientationKey.self] = newValue }
    }
}

/// Physical layout policy, independent of the locked interface orientation.
/// The diagonal dead band and short stable interval prevent repeated switches
/// near 45 degrees. Face-up/down and near-flat samples retain the last layout.
struct MobileCameraGravityPolicy {
    private(set) var rotationDegrees: Double = 0
    private var candidate: Double?
    private var candidateSince: TimeInterval = 0

    init(rotationDegrees: Double = 0) { self.rotationDegrees = rotationDegrees }

    mutating func update(x: Double, y: Double, z: Double, timestamp: TimeInterval) -> Double? {
        guard x.isFinite, y.isFinite, z.isFinite, timestamp.isFinite,
              hypot(x, y) >= 0.5, abs(z) <= 0.86 else {
            candidate = nil
            return nil
        }
        let horizontal = abs(x), vertical = abs(y)
        guard max(horizontal, vertical) >= 0.65,
              max(horizontal, vertical) >= min(horizontal, vertical) * 1.25 else {
            candidate = nil
            return nil
        }
        let degrees: Double = horizontal > vertical ? (x < 0 ? 90 : -90) : (y < 0 ? 0 : 180)
        guard degrees != rotationDegrees else { candidate = nil; return nil }
        guard candidate == degrees, timestamp >= candidateSince else {
            candidate = degrees; candidateSince = timestamp
            return nil
        }
        guard timestamp - candidateSince >= 0.18 else { return nil }
        rotationDegrees = degrees
        candidate = nil
        return degrees
    }
}

/// Compact phone windows stay portrait while their controls follow gravity.
/// The Duo inner display and iPad windows lay the camera out in native window
/// geometry. The shared orientation manager keeps the compact phone portrait
/// unless a hinge or the editor needs landscape, and lets iPad use all four
/// interface orientations as App Store submission requires. Capture pixels
/// remain independent of interface policy.
@Observable @MainActor
final class MobileCameraOrientation {
    static let shared = MobileCameraOrientation()
    private(set) var controlRotation = Angle.zero
    private(set) var layoutOrientation = UIDeviceOrientation.portrait
    var isLandscape: Bool { layoutOrientation.isLandscape }
    @ObservationIgnored private var leases: [ObjectIdentifier: Set<UUID>] = [:]
    @ObservationIgnored private var activeScenes: Set<ObjectIdentifier> = []
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var gravityPolicy = MobileCameraGravityPolicy()
    @ObservationIgnored private var tracking = false
    @ObservationIgnored private var usingDeviceOrientation = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var hingeWindows: [ObjectIdentifier: Set<UUID>] = [:]
    /// Editors that are currently on screen. While any is open a compact
    /// phone supports landscape, so the system — and therefore the user's
    /// orientation lock — decides whether the editor rotates.
    @ObservationIgnored private var editorLandscapeTokens: Set<UUID> = []

    var allowsEditorLandscape: Bool { !editorLandscapeTokens.isEmpty }

    func supportedOrientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let window, let scene = window.windowScene else { return .portrait }
        // App Store requires iPad apps to support all four interface
        // orientations; the iPad layout handles every window shape.
        if window.traitCollection.userInterfaceIdiom == .pad { return .all }
        guard window.traitCollection.userInterfaceIdiom == .phone else { return .portrait }
        // A hinged display rotates natively; an open editor does the same on a
        // compact phone, so the system orientation lock can refuse the rotation
        // instead of the app rotating its content behind the lock's back.
        guard usesHinge(in: scene) || allowsEditorLandscape else { return .portrait }
        return [.portrait, .landscapeLeft, .landscapeRight]
    }

    /// Opens or closes the editor's landscape window support. The editor owns a
    /// token for as long as it is on screen; the supported mask and the scene's
    /// geometry are re-evaluated when the first token arrives or the last leaves.
    func setEditorLandscape(_ allowed: Bool, token: UUID) {
        let changed = allowed
            ? editorLandscapeTokens.insert(token).inserted
            : editorLandscapeTokens.remove(token) != nil
        guard changed, let scene = activeScene else { return }
        update(scene)
    }

    private var activeScene: UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }

    private func usesHinge(in scene: UIWindowScene) -> Bool {
        hingeWindows[ObjectIdentifier(scene)]?.isEmpty == false
    }

    /// A hinge is available on both Duo displays, including the closed outer
    /// display. Both orientations are therefore allowed for the whole app so
    /// the gallery, editor and camera resize together instead of only the
    /// camera chrome following gravity inside a portrait window.
    func setHingeAvailable(_ available: Bool, token: UUID, scene: UIWindowScene) {
        let id = ObjectIdentifier(scene)
        let previous = usesHinge(in: scene)
        if available { hingeWindows[id, default: []].insert(token) }
        else {
            hingeWindows[id]?.remove(token)
            if hingeWindows[id]?.isEmpty == true { hingeWindows.removeValue(forKey: id) }
        }
        if previous != usesHinge(in: scene) { update(scene) }
    }

    func acquire(_ token: UUID, scene: UIWindowScene) {
        let id = ObjectIdentifier(scene)
        leases[id, default: []].insert(token)
        if scene.activationState == .foregroundActive { activeScenes.insert(id) }
        reconcileTracking()
        update(scene)
    }

    func release(_ token: UUID, scene: UIWindowScene) {
        let id = ObjectIdentifier(scene)
        leases[id]?.remove(token)
        if leases[id]?.isEmpty == true {
            leases.removeValue(forKey: id)
            activeScenes.remove(id)
        }
        reconcileTracking()
        update(scene)
    }

    func setSceneActive(_ active: Bool, scene: UIWindowScene) {
        let id = ObjectIdentifier(scene)
        guard leases[id]?.isEmpty == false else { return }
        if active { activeScenes.insert(id) } else { activeScenes.remove(id) }
        reconcileTracking()
        if active, usesHinge(in: scene) { update(scene) }
    }

    func refreshPhysicalOrientation() {
        guard tracking, usingDeviceOrientation else { return }
        switch UIDevice.current.orientation {
        case .portrait: apply(degrees: 0)
        case .landscapeLeft: apply(degrees: 90)
        case .landscapeRight: apply(degrees: -90)
        case .portraitUpsideDown: apply(degrees: 180)
        default: return // Keep the last meaningful direction when flat.
        }
    }

    private func reconcileTracking() {
        let shouldTrack = !leases.isEmpty && !activeScenes.isEmpty
        guard shouldTrack != tracking else { return }
        generation &+= 1
        tracking = shouldTrack
        if !shouldTrack {
            motion.stopDeviceMotionUpdates()
            if usingDeviceOrientation { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
            usingDeviceOrientation = false
            return
        }
        gravityPolicy = MobileCameraGravityPolicy(rotationDegrees: controlRotation.degrees)
        #if targetEnvironment(simulator)
        beginDeviceOrientation()
        #else
        guard motion.isDeviceMotionAvailable else { beginDeviceOrientation(); return }
        motion.deviceMotionUpdateInterval = 1.0 / 15
        let expectedGeneration = generation
        motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, error in
            let x = sample?.gravity.x, y = sample?.gravity.y, z = sample?.gravity.z, timestamp = sample?.timestamp
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.tracking, self.generation == expectedGeneration, !self.usingDeviceOrientation else { return }
                if failed {
                    self.motion.stopDeviceMotionUpdates()
                    self.beginDeviceOrientation()
                } else if let x, let y, let z, let timestamp,
                          let degrees = self.gravityPolicy.update(x: x, y: y, z: z, timestamp: timestamp) {
                    self.apply(degrees: degrees)
                }
            }
        }
        #endif
    }

    private func beginDeviceOrientation() {
        guard !usingDeviceOrientation else { return }
        usingDeviceOrientation = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        refreshPhysicalOrientation()
    }

    private func apply(degrees: Double) {
        switch degrees {
        case 90: layoutOrientation = .landscapeLeft
        case -90: layoutOrientation = .landscapeRight
        case 180: layoutOrientation = .portraitUpsideDown
        default: layoutOrientation = .portrait
        }
        controlRotation = .degrees(degrees)
    }

    private func update(_ scene: UIWindowScene) {
        UIView.performWithoutAnimation {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if usesHinge(in: scene) || allowsEditorLandscape
                || scene.traitCollection.userInterfaceIdiom == .pad {
                // Reevaluate after changing displays or returning to the scene.
                // An empty preference lets the system choose the native axes,
                // and lets the user's orientation lock veto the rotation. iPad
                // must stay free to use all four interface orientations.
                scene.requestGeometryUpdate(.iOS()) { _ in }
            } else {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

@MainActor
private struct MobileAdaptiveInterfaceOrientation: ViewModifier {
    /// Resolved once by the app root from the device model (or
    /// `--filmsim-layout`). The shared feature code receives only the concrete
    /// policies below; it never reads the family or hinge state itself.
    let layoutFamily: MobileLayoutFamily
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Layout follows the compact/regular width the system reports.
    private var usesExpandedDisplay: Bool { horizontalSizeClass == .regular }

    func body(content: Content) -> some View {
        content
            .environment(\.mobileLibraryLayout, layoutFamily.libraryPolicy)
            .environment(\.mobileEditorLayout, layoutFamily.editorPolicy)
            .environment(\.mobileCameraLayout, layoutFamily.cameraPolicy)
            .environment(\.mobileSheetLayout, layoutFamily.sheetPolicy)
            .environment(\.mobileNavigationLayout, layoutFamily.navigationPolicy)
            .environment(\.mobileUsesExpandedDisplay, usesExpandedDisplay)
            .background(alignment: .topLeading) {
                // The hinge observer is Duo UI; each other family installs
                // its own debug probe. Everything below the app root is shared.
                switch layoutFamily {
                case .duo:
                    DuoInterfaceOrientationAnchor()
                        .frame(width: 1, height: 1)
                case .phone:
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") {
                        PhoneOrientationPolicyProbe()
                            .frame(width: 1, height: 1)
                    }
                    #endif
                case .ipad:
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") {
                        IPadOrientationPolicyProbe()
                            .frame(width: 1, height: 1)
                    }
                    #endif
                }
            }
    }
}

@MainActor
final class FilmSimAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MobileCameraOrientation.shared.supportedOrientations(for: window)
    }
}

@MainActor
private final class MobileCameraPortraitAnchorSurface: UIView {
    private let token = UUID()
    private weak var registeredScene: UIWindowScene?
    #if DEBUG
    var expandedDisplay = false
    private let diagnostics = ProcessInfo.processInfo.arguments.contains("--filmsim-orientation-regression")
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        #if DEBUG
        if diagnostics {
            isAccessibilityElement = true
            accessibilityIdentifier = "camera-orientation-policy"
            accessibilityLabel = "相机窗口方向策略"
        }
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let next = window?.windowScene
        guard next !== registeredScene else { return }
        detach()
        if let next {
            registeredScene = next
            MobileCameraOrientation.shared.acquire(token, scene: next)
        }
    }

    func detach() {
        if let registeredScene { MobileCameraOrientation.shared.release(token, scene: registeredScene) }
        registeredScene = nil
    }

    #if DEBUG
    override var accessibilityValue: String? {
        get { diagnostics ? diagnosticSnapshot() : super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    private func diagnosticSnapshot() -> String? {
        guard let window, let scene = window.windowScene else { return nil }
        let bounds = window.bounds, screen = scene.screen.bounds
        var state: [String: Any] = [
            "expandedDisplay": expandedDisplay,
            "supportedMask": MobileCameraOrientation.shared.supportedOrientations(for: window).rawValue,
            "activationState": scene.activationState.rawValue,
            "interfaceOrientation": scene.effectiveGeometry.interfaceOrientation.rawValue,
            "physicalOrientation": UIDevice.current.orientation.rawValue,
            "windowFrame": [bounds.minX, bounds.minY, bounds.width, bounds.height],
            "screenFrame": [screen.minX, screen.minY, screen.width, screen.height]
        ]
        if #available(iOS 26.0, *) {
            state["interfaceOrientationLocked"] = scene.effectiveGeometry.isInterfaceOrientationLocked
        }
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    #endif
}

@MainActor
private struct MobileCameraPortraitAnchor: UIViewRepresentable {
    @Environment(\.mobileUsesExpandedDisplay) private var usesExpandedDisplay

    func makeUIView(context: Context) -> MobileCameraPortraitAnchorSurface {
        let view = MobileCameraPortraitAnchorSurface()
        #if DEBUG
        view.expandedDisplay = usesExpandedDisplay
        #endif
        return view
    }
    func updateUIView(_ uiView: MobileCameraPortraitAnchorSurface, context: Context) {
        #if DEBUG
        uiView.expandedDisplay = usesExpandedDisplay
        #endif
    }
    static func dismantleUIView(_ uiView: MobileCameraPortraitAnchorSurface, coordinator: ()) { uiView.detach() }
}

@MainActor
private struct MobileCameraPortraitLayout: ViewModifier {
    @State private var orientation = MobileCameraOrientation.shared
    private var diagnostics: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--filmsim-orientation-regression")
        #else
        false
        #endif
    }
    func body(content: Content) -> some View {
        content
            .environment(\.mobileCameraControlRotation, orientation.controlRotation)
            .environment(\.mobileCameraLayoutOrientation, orientation.layoutOrientation)
            .background {
                MobileCameraPortraitAnchor().frame(width: diagnostics ? 1 : 0, height: diagnostics ? 1 : 0)
                    .accessibilityHidden(!diagnostics)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                orientation.refreshPhysicalOrientation()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
                if let scene = notification.object as? UIWindowScene { orientation.setSceneActive(true, scene: scene) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
                if let scene = notification.object as? UIWindowScene { orientation.setSceneActive(false, scene: scene) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { notification in
                if let scene = notification.object as? UIWindowScene { orientation.setSceneActive(false, scene: scene) }
            }
    }
}

private struct MobileCameraRotatingContent: ViewModifier {
    @Environment(\.mobileCameraControlRotation) private var rotation
    func body(content: Content) -> some View { content.rotationEffect(rotation) }
}

extension View {
    @MainActor func mobileAdaptiveInterfaceOrientation(
        _ layoutFamily: MobileLayoutFamily = MobileLayoutResolver.current()
    ) -> some View {
        modifier(MobileAdaptiveInterfaceOrientation(layoutFamily: layoutFamily))
    }
    @MainActor func mobileCameraPortraitLayout() -> some View { modifier(MobileCameraPortraitLayout()) }
    func mobileCameraRotatingContent() -> some View { modifier(MobileCameraRotatingContent()) }
}
