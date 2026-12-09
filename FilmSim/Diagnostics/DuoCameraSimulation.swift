#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import Foundation
import UIKit

/// Names a local test signal, not an AVCaptureDevice or a measured camera format.
enum DuoCameraSimulationCamera: String, CaseIterable, Identifiable {
    case rearMain, rearUltraWide, outerFront, innerFront, virtualFront

    var id: String { rawValue }
    var title: String {
        switch self {
        case .rearMain: "后置主摄"
        case .rearUltraWide: "后置超广角"
        case .outerFront: "外屏前摄"
        case .innerFront: "内屏前摄"
        case .virtualFront: "自动前摄"
        }
    }
    var shortTitle: String {
        switch self {
        case .rearMain: "主摄"
        case .rearUltraWide: "超广角"
        case .outerFront: "外屏前摄"
        case .innerFront: "内屏前摄"
        case .virtualFront: "自动前摄"
        }
    }
    var isFront: Bool { self == .outerFront || self == .innerFront || self == .virtualFront }

    func resolved(usesExpandedDisplay: Bool) -> Self {
        self == .virtualFront ? (usesExpandedDisplay ? .innerFront : .outerFront) : self
    }
}

enum DuoCameraSimulationAspect: String, CaseIterable, Identifiable {
    case fullSensor, photo, video

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fullSensor: "方形测试"
        case .photo: "照片 4:3"
        case .video: "视频 16:9"
        }
    }

    /// Front full view uses the documented square sensor; rear uses standard
    /// 4:3 photo framing. Neither describes a measured RAW sensor readout.
    func landscapeRatio(for camera: DuoCameraSimulationCamera) -> CGFloat {
        switch self {
        case .fullSensor: camera.isFront ? 1 : 4.0 / 3.0
        case .photo: 4.0 / 3.0
        case .video: 16.0 / 9.0
        }
    }

    func displayRatio(for camera: DuoCameraSimulationCamera, screenLandscape: Bool,
                      cropOrientation: DuoCameraSimulationCropOrientation = .automatic) -> CGFloat {
        let ratio = landscapeRatio(for: camera)
        let landscape = camera.isFront && self != .fullSensor
            ? cropOrientation.isLandscape(screenLandscape: screenLandscape) : screenLandscape
        return landscape ? ratio : 1 / ratio
    }
}

enum DuoCameraSimulationCropOrientation: String, CaseIterable, Identifiable {
    case automatic, landscape, portrait

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "跟随屏幕"
        case .landscape: "横向"
        case .portrait: "竖向"
        }
    }

    func isLandscape(screenLandscape: Bool) -> Bool {
        switch self {
        case .automatic: screenLandscape
        case .landscape: true
        case .portrait: false
        }
    }
}

struct DuoCameraSimulationConfiguration {
    let camera: DuoCameraSimulationCamera

    init?(arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard arguments.contains("--filmsim-duo-camera-simulation") else { return nil }
        if let index = arguments.firstIndex(of: "--filmsim-duo-camera"), index + 1 < arguments.count,
           let selected = DuoCameraSimulationCamera(rawValue: arguments[index + 1]) {
            camera = selected
        } else {
            // A malformed optional selection must never fall through to a real
            // camera path after the explicit simulation flag was supplied.
            camera = .rearMain
        }
    }
}

/// Fills its viewport without distortion, including the rotation used by
/// compact phones. The caller resolves virtualFront against its current display.
/// No capture session, camera permission, files or external source are involved.
struct DuoCameraSimulationSignal: View {
    let camera: DuoCameraSimulationCamera
    let aspect: DuoCameraSimulationAspect
    var rotation: Angle = .zero
    let landscape: Bool
    var mirrored = false
    var cropOrientation: DuoCameraSimulationCropOrientation = .automatic

    var body: some View {
        GeometryReader { geometry in
            let swapsAxes = abs(sin(rotation.radians)) > 0.999
            let available = swapsAxes
                ? CGSize(width: geometry.size.height, height: geometry.size.width)
                : geometry.size
            let sensorRatio = aspect.landscapeRatio(for: camera)
            let ratio = aspect.displayRatio(for: camera, screenLandscape: landscape, cropOrientation: cropOrientation)
            let width = max(0, max(available.width, available.height * ratio))
            let size = CGSize(width: width, height: width / ratio)
            DuoCameraSimulationAnimatedCard(camera: camera, aspect: aspect,
                                            landscapeRatio: sensorRatio, displayRatio: ratio,
                                            rotationDegrees: rotation.degrees, mirrored: mirrored,
                                            cropOrientation: cropOrientation, screenLandscape: landscape)
                .frame(width: size.width, height: size.height)
                .clipped()
                .contentShape(Rectangle())
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .rotationEffect(rotation)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Animation is confined to this child. It does not tick the camera root,
/// controller, exposure controls, or the orientation observation hierarchy.
private struct DuoCameraSimulationAnimatedCard: View {
    let camera: DuoCameraSimulationCamera
    let aspect: DuoCameraSimulationAspect
    let landscapeRatio: CGFloat
    let displayRatio: CGFloat
    let rotationDegrees: Double
    let mirrored: Bool
    let cropOrientation: DuoCameraSimulationCropOrientation
    let screenLandscape: Bool

    /// Coordinates within the same square scene, independent of output bounds.
    private var squareCrop: CGRect {
        displayRatio >= 1
            ? CGRect(x: 0, y: (1 - 1 / displayRatio) / 2, width: 1, height: 1 / displayRatio)
            : CGRect(x: (1 - displayRatio) / 2, y: 0, width: displayRatio, height: 1)
    }

    private var cropDescription: String {
        guard camera.isFront else { return "none" }
        let crop = squareCrop
        return String(format: "%.6f,%.6f,%.6f,%.6f", crop.minX, crop.minY, crop.width, crop.height)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { timeline in
            let tick = Int(timeline.date.timeIntervalSinceReferenceDate * 12) % 1_000_000
            ZStack {
                Canvas { context, size in
                    draw(in: &context, size: size, date: timeline.date, tick: tick)
                }
                .accessibilityHidden(true)
                DuoCameraSimulationAccessibilityOverlay(
                    label: "\(camera.title)本地模拟画面",
                    metadata: "camera=\(camera.rawValue);aspect=\(aspect.rawValue);landscapeRatio=\(landscapeRatio);displayRatio=\(displayRatio);rotation=\(rotationDegrees);mirrored=\(mirrored);cropOrientation=\(cropOrientation.rawValue);screenLandscape=\(screenLandscape);sensorCrop=\(cropDescription);presentation=aspectFill",
                    tick: tick)
            }
        }
    }

    private var accent: Color {
        switch camera {
        case .rearMain: .orange
        case .rearUltraWide: .cyan
        case .outerFront: .pink
        case .innerFront: .purple
        case .virtualFront: .mint
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, date: Date, tick: Int) {
        guard size.width > 0, size.height > 0 else { return }
        if camera.isFront {
            // Draw one fixed 1000×1000 scene, then center-crop it. A uniform
            // scale preserves circles and scene direction as the crop changes.
            let sensorSide = max(size.width, size.height)
            var sensorContext = context
            sensorContext.clip(to: Path(CGRect(origin: .zero, size: size)))
            sensorContext.translateBy(x: (size.width - sensorSide) / 2, y: (size.height - sensorSide) / 2)
            sensorContext.scaleBy(x: sensorSide / 1_000, y: sensorSide / 1_000)
            drawScene(in: &sensorContext, size: CGSize(width: 1_000, height: 1_000), date: date)
        } else {
            drawScene(in: &context, size: size, date: date)
        }
        drawOutputFrame(in: &context, size: size, tick: tick)
    }

    private func drawScene(in context: inout GraphicsContext, size: CGSize, date: Date) {
        let width = size.width, height = size.height, unit = min(width, height)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.09)))

        let bars: [Color] = [.white, .yellow, .cyan, .green, Color(red: 1, green: 0, blue: 1), .red, .blue]
        let barTop = height * 0.13, barHeight = height * 0.27
        for (index, color) in bars.enumerated() {
            let rect = CGRect(x: CGFloat(index) * width / 7, y: barTop,
                              width: width / 7 + 0.5, height: barHeight)
            context.fill(Path(rect), with: .color(color))
        }

        var grid = Path()
        let spacing = max(8, unit / 10)
        for x in stride(from: CGFloat.zero, through: width, by: spacing) {
            grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: height))
        }
        for y in stride(from: CGFloat.zero, through: height, by: spacing) {
            grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: width, y: y))
        }
        context.stroke(grid, with: .color(.white.opacity(0.18)), lineWidth: max(0.5, unit / 700))

        let center = CGPoint(x: width / 2, y: height * 0.59)
        let diameter = unit * 0.36
        let circle = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                            width: diameter, height: diameter)
        context.fill(Path(ellipseIn: circle), with: .color(.black.opacity(0.85)))
        context.stroke(Path(ellipseIn: circle), with: .color(accent), lineWidth: max(2, unit / 100))
        var crosshair = Path()
        crosshair.move(to: CGPoint(x: center.x - diameter * 0.65, y: center.y))
        crosshair.addLine(to: CGPoint(x: center.x + diameter * 0.65, y: center.y))
        crosshair.move(to: CGPoint(x: center.x, y: center.y - diameter * 0.65))
        crosshair.addLine(to: CGPoint(x: center.x, y: center.y + diameter * 0.65))
        context.stroke(crosshair, with: .color(accent.opacity(0.7)), lineWidth: max(1, unit / 300))

        // Distinct shapes and letters expose horizontal mirroring immediately.
        let marker = unit * 0.09
        let left = CGPoint(x: width * 0.12, y: height * 0.6)
        let right = CGPoint(x: width * 0.88, y: height * 0.6)
        var triangle = Path()
        triangle.move(to: CGPoint(x: left.x, y: left.y - marker))
        triangle.addLine(to: CGPoint(x: left.x - marker, y: left.y + marker))
        triangle.addLine(to: CGPoint(x: left.x + marker, y: left.y + marker))
        triangle.closeSubpath()
        context.fill(triangle, with: .color(.red))
        context.fill(Path(CGRect(x: right.x - marker, y: right.y - marker,
                                 width: marker * 2, height: marker * 2)), with: .color(.green))
        label("L", at: CGPoint(x: left.x, y: left.y + marker * 1.65),
              size: unit * 0.065, color: .white, context: &context)
        label("R", at: CGPoint(x: right.x, y: right.y + marker * 1.65),
              size: unit * 0.065, color: .white, context: &context)
        if camera.isFront {
            // These inner marks remain visible in narrow portrait crops while
            // the outer L/R objects visibly leave the cropped scene.
            label("L", at: CGPoint(x: width * 0.3, y: height * 0.45),
                  size: unit * 0.045, color: .red, context: &context)
            label("R", at: CGPoint(x: width * 0.7, y: height * 0.45),
                  size: unit * 0.045, color: .green, context: &context)
            label("↑ 场景上方", at: CGPoint(x: width / 2, y: height * 0.48),
                  size: unit * 0.035, color: .white, context: &context)
        }

        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4
        let moving = CGPoint(x: width * (0.08 + 0.84 * phase), y: height * 0.86)
        let dot = CGRect(x: moving.x - unit * 0.025, y: moving.y - unit * 0.025,
                         width: unit * 0.05, height: unit * 0.05)
        context.fill(Path(ellipseIn: dot), with: .color(accent))
        label(camera.shortTitle, at: center, size: unit * 0.045, color: accent, context: &context)
    }

    /// Output annotations describe the crop; they are not part of the scene.
    private func drawOutputFrame(in context: inout GraphicsContext, size: CGSize, tick: Int) {
        let width = size.width, height = size.height, unit = min(width, height)
        context.stroke(Path(CGRect(x: 1, y: 1, width: width - 2, height: height - 2)),
                       with: .color(accent), lineWidth: max(2, unit / 110))

        label("↑ UP · \(camera.title)", at: CGPoint(x: width / 2, y: height * 0.065),
              size: unit * 0.043, color: .white, context: &context)
        label("本地模拟测试信号 · 比例参考", at: CGPoint(x: width / 2, y: height * 0.92),
              size: unit * 0.032, color: .white, context: &context)
        let ratioLabel = displayRatio == 1 ? "1:1" : (landscapeRatio < 1.5
            ? (displayRatio > 1 ? "4:3" : "3:4") : (displayRatio > 1 ? "16:9" : "9:16"))
        label("\(ratioLabel) · \(aspect.title) · \(tick)",
              at: CGPoint(x: width / 2, y: height * 0.97),
              size: unit * 0.025, color: .white.opacity(0.8), context: &context)
    }

    private func label(_ text: String, at point: CGPoint, size: CGFloat, color: Color,
                       context: inout GraphicsContext) {
        context.draw(Text(text).font(.system(size: max(5, size), weight: .semibold, design: .monospaced))
            .foregroundStyle(color), at: point)
    }
}

/// The aspect-filled card can extend beyond the window. Report the UIKit
/// surface's real visible intersection rather than the oversized Canvas frame.
private struct DuoCameraSimulationAccessibilityOverlay: UIViewRepresentable {
    let label: String
    let metadata: String
    let tick: Int

    func makeUIView(context: Context) -> DuoCameraSimulationAccessibilityView {
        let view = DuoCameraSimulationAccessibilityView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: DuoCameraSimulationAccessibilityView, context: Context) {
        view.accessibilityLabel = label
        view.metadata = metadata
        view.tick = tick
    }
}

@MainActor
private final class DuoCameraSimulationAccessibilityView: UIView {
    var metadata = ""
    var tick = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "duo-camera-simulation-signal"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var visibleWindowFrame: CGRect {
        guard let window else { return .zero }
        let visible = convert(bounds, to: window).intersection(window.bounds)
        return visible.isNull || visible.isInfinite ? .zero : visible
    }

    override var accessibilityFrame: CGRect {
        get {
            guard let window else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(visibleWindowFrame, in: window)
        }
        set { }
    }

    override var accessibilityValue: String? {
        get {
            let visible = visibleWindowFrame
            let coordinates = String(format: "%.3f,%.3f,%.3f,%.3f", visible.minX, visible.minY,
                                     visible.width, visible.height)
            return "\(metadata);visibleWindow=\(coordinates);tick=\(tick)"
        }
        set { }
    }
}
#endif
