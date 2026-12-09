import SwiftUI
import UIKit
import AVFoundation

/// The capture device owns image orientation. In particular, a square sensor
/// must not inherit the traditional hard-coded portrait ninety-degree turn.
@MainActor
struct MobileCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice?
    let onFocus: (CGPoint) -> Void
    let onLock: (CGPoint) -> Void
    let onCaptureRotation: (CGFloat) -> Void
    /// The session's format owns its aspect ratio. `.resizeAspect` shows the
    /// complete live image inside the allocated viewfinder; `.resizeAspectFill`
    /// keeps the existing full-window diagnostics and expanded-display surface.
    let videoGravity: AVLayerVideoGravity
    let displayZoomFactor: CGFloat

    init(session: AVCaptureSession, device: AVCaptureDevice?, onFocus: @escaping (CGPoint) -> Void,
         onLock: @escaping (CGPoint) -> Void, onCaptureRotation: @escaping (CGFloat) -> Void,
         videoGravity: AVLayerVideoGravity = .resizeAspectFill, displayZoomFactor: CGFloat = 1) {
        self.session = session; self.device = device; self.onFocus = onFocus
        self.onLock = onLock; self.onCaptureRotation = onCaptureRotation
        self.videoGravity = videoGravity
        self.displayZoomFactor = displayZoomFactor
    }

    func makeUIView(context: Context) -> MobileCameraPreviewSurface {
        let view = MobileCameraPreviewSurface()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: MobileCameraPreviewSurface, context: Context) {
        view.onFocus = onFocus; view.onLock = onLock
        view.onCaptureRotation = onCaptureRotation
        view.displayZoomFactor = displayZoomFactor.isFinite ? max(1, displayZoomFactor) : 1
        if view.previewLayer.videoGravity != videoGravity { view.previewLayer.videoGravity = videoGravity }
        if view.previewLayer.session !== session { view.previewLayer.session = session }
        view.configureRotation(device: device)
    }

    static func dismantleUIView(_ view: MobileCameraPreviewSurface, coordinator: ()) {
        view.detach()
    }
}

@MainActor
final class MobileCameraPreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var onFocus: ((CGPoint) -> Void)?
    var onLock: ((CGPoint) -> Void)?
    var onCaptureRotation: ((CGFloat) -> Void)?
    var displayZoomFactor: CGFloat = 1 {
        didSet { if oldValue != displayZoomFactor { focusIndicator.isHidden = true } }
    }
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewRotationObservation: NSKeyValueObservation?
    private var captureRotationObservation: NSKeyValueObservation?
    private var deviceID: String?
    private let focusIndicator = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        previewLayer.videoGravity = .resizeAspectFill
        isAccessibilityElement = true
        accessibilityLabel = "相机实时取景"
        accessibilityHint = "轻点对焦和测光，长按锁定"
        accessibilityIdentifier = "camera-preview"
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focus(_:))))
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(lock(_:))))
        focusIndicator.fillColor = UIColor.clear.cgColor
        focusIndicator.strokeColor = UIColor(red: 0.87, green: 0.72, blue: 0.48, alpha: 1).cgColor
        focusIndicator.lineWidth = 1.5
        focusIndicator.isHidden = true
        layer.addSublayer(focusIndicator)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshRotation()
    }

    func configureRotation(device: AVCaptureDevice?) {
        guard device?.uniqueID != deviceID else { refreshRotation(); return }
        previewRotationObservation = nil; captureRotationObservation = nil
        rotationCoordinator = nil; deviceID = device?.uniqueID
        guard let device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        previewRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
            options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.refreshRotation() }
            }
        captureRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture,
            options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.refreshRotation() }
            }
        refreshRotation()
    }

    func detach() {
        previewRotationObservation = nil; captureRotationObservation = nil
        rotationCoordinator = nil; previewLayer.session = nil
    }

    private func refreshRotation() {
        guard let coordinator = rotationCoordinator else { return }
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle),
           connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
        onCaptureRotation?(coordinator.videoRotationAngleForHorizonLevelCapture)
    }

    private func point(_ recognizer: UIGestureRecognizer) -> (layer: CGPoint, device: CGPoint)? {
        let location = recognizer.location(in: self)
        let imageRect = previewLayer.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard imageRect.contains(location) else { return nil }
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: location)
        guard devicePoint.x.isFinite, devicePoint.y.isFinite else { return nil }
        return (location, CGPoint(x: min(1, max(0, devicePoint.x)), y: min(1, max(0, devicePoint.y))))
    }

    @objc private func focus(_ recognizer: UITapGestureRecognizer) {
        guard let point = point(recognizer) else { return }
        showFocus(at: point.layer)
        onFocus?(point.device)
    }

    @objc private func lock(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let point = point(recognizer) else { return }
        showFocus(at: point.layer)
        onLock?(point.device)
    }

    private func showFocus(at point: CGPoint) {
        let side = 56 / max(1, displayZoomFactor)
        focusIndicator.lineWidth = 1.5 / max(1, displayZoomFactor)
        focusIndicator.path = UIBezierPath(rect: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)).cgPath
        focusIndicator.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.focusIndicator.isHidden = true
        }
    }
}


#if DEBUG && targetEnvironment(simulator)
/// Simulator-only live viewfinder feed. The production camera UI stays in
/// place; only the AVFoundation preview layer is replaced by a local image
/// with a slow handheld drift so screenshots and recordings see a live view.
struct CameraFixtureLivePreview: View {
    let image: UIImage
    @State private var scale: CGFloat = 1.02
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(scale)
                .clipped()
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) {
                        scale = 1.055
                    }
                }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
#endif
