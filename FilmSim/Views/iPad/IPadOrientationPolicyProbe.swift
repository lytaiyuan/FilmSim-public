#if DEBUG
import SwiftUI

/// Publishes this iPad's window/orientation policy for the UI regression in
/// the same shape the Duo anchor reports. It reports no hinge and no system
/// bars by construction, and reads the scene on demand so a rotation is
/// observed without another layout pass.
struct IPadOrientationPolicyProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> IPadOrientationPolicyProbeView {
        IPadOrientationPolicyProbeView()
    }

    func updateUIView(_ view: IPadOrientationPolicyProbeView, context: Context) {}
}

@MainActor
final class IPadOrientationPolicyProbeView: UIView {
    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "interface-orientation-policy"
        accessibilityLabel = "窗口方向策略"
    }

    required init?(coder: NSCoder) { return nil }

    override var accessibilityValue: String? {
        get {
            guard let window, let scene = window.windowScene else { return nil }
            // This probe only runs for the iPad family, including the DEBUG
            // override on a phone, so it always reports the iPad declaration.
            var state: [String: Any] = [
                "expandedDisplay": false,
                "systemBars": false,
                "hingeStatus": 0,
                "supportedMask": MobileCameraOrientation.shared.supportedOrientations(for: window).rawValue,
                "interfaceOrientation": scene.effectiveGeometry.interfaceOrientation.rawValue,
                "windowFrame": [window.bounds.minX, window.bounds.minY, window.bounds.width, window.bounds.height],
                "declaredOrientations": Bundle.main.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations~ipad") ?? [],
                "physicalOrientation": UIDevice.current.orientation.rawValue
            ]
            if #available(iOS 26.0, *) {
                state["interfaceOrientationLocked"] = scene.effectiveGeometry.isInterfaceOrientationLocked
            }
            guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        set {}
    }
}
#endif
