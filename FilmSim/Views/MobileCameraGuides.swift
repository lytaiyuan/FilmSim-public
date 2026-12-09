import SwiftUI
import UIKit
@preconcurrency import CoreMotion

/// Owns the device-motion samples for the horizon guide. It runs only while
/// the level switch is on and the live camera is on screen, so the rest of the
/// app never pays for a second motion feed.
@Observable @MainActor
final class MobileCameraLevelModel {
    private(set) var rollDegrees: Double?
    private(set) var isAvailable = false
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var active = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var smoothed: Double?

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        generation &+= 1
        if active { start() } else { stop() }
    }

    private func start() {
        #if targetEnvironment(simulator)
        // The Simulator has no motion hardware; the switch remains available
        // and its footer explains why no level line appears. An explicit DEBUG
        // fixture can drive the guide for layout screenshots and UI tests.
        #if DEBUG
        if let fixture = MobileCameraLevelModel.simulatorFixtureRollDegrees {
            isAvailable = true
            smoothed = fixture
            rollDegrees = fixture
            return
        }
        #endif
        isAvailable = false
        rollDegrees = nil
        return
        #else
        guard motion.isDeviceMotionAvailable else {
            isAvailable = false
            rollDegrees = nil
            return
        }
        isAvailable = true
        smoothed = nil
        rollDegrees = nil
        motion.deviceMotionUpdateInterval = 1.0 / 20
        let expected = generation
        motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, error in
            let x = sample?.gravity.x, y = sample?.gravity.y, z = sample?.gravity.z
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.active, self.generation == expected else { return }
                if failed || x == nil || y == nil || z == nil {
                    self.motion.stopDeviceMotionUpdates()
                    self.isAvailable = false
                    self.rollDegrees = nil
                    return
                }
                self.receive(x: x!, y: y!, z: z!)
            }
        }
        #endif
    }

    private func receive(x: Double, y: Double, z: Double) {
        guard let raw = MobileCameraLevelGuide.rollDegrees(
            gravityX: x, gravityY: y, gravityZ: z,
            windowRotationDegrees: MobileCameraLevelModel.windowRotationDegrees()) else {
            smoothed = nil
            rollDegrees = nil
            return
        }
        let value = MobileCameraLevelGuide.smoothedRollDegrees(previous: smoothed, sample: raw)
        smoothed = value
        rollDegrees = value
    }

    private func stop() {
        motion.stopDeviceMotionUpdates()
        smoothed = nil
        rollDegrees = nil
    }

    #if DEBUG && targetEnvironment(simulator)
    /// A labeled layout fixture only: no device-motion sample is invented on a
    /// real device, and the fixture is limited to a plausible horizon angle.
    private static var simulatorFixtureRollDegrees: Double? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--filmsim-camera-level-fixture"),
              index + 1 < arguments.count, let value = Double(arguments[index + 1]),
              value.isFinite, abs(value) <= 90 else { return nil }
        return value
    }
    #endif

    /// The interface orientation is the rotation the system applied to this
    /// window. A compact phone keeps a portrait window while its chrome follows
    /// gravity, and a tablet or expanded Duo uses the native window axes; in
    /// both cases the guide must be measured against the window's own axes.
    private static func windowRotationDegrees() -> Double {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.effectiveGeometry.interfaceOrientation.mobileCameraWindowRotationDegrees ?? 0
    }
}

extension UIInterfaceOrientation {
    /// Clockwise content rotation of this interface orientation relative to a
    /// portrait device. The level guide converts gravity into the window's
    /// axes with this rotation.
    var mobileCameraWindowRotationDegrees: Double {
        switch self {
        case .landscapeRight: return 90
        case .landscapeLeft: return -90
        case .portraitUpsideDown: return 180
        default: return 0
        }
    }
}

/// Non-interactive framing guides over the live image. The grid uses the photo
/// rectangle's thirds; the horizon line is aligned to the world, so it must not
/// inherit the gravity-driven chrome rotation.
struct MobileCameraGuideOverlay: View {
    let showsGrid: Bool
    let showsLevel: Bool
    let rollDegrees: Double?
    /// Chrome rotation inside the window: zero for native windows, ±90/180 for
    /// a compact phone whose controls follow gravity in a portrait window.
    let viewingRotationDegrees: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if showsGrid {
                    MobileCameraGridOverlay()
                }
                if showsLevel, let rollDegrees,
                   let viewingRoll = MobileCameraLevelGuide.viewingRollDegrees(
                       rollDegrees: rollDegrees, viewingRotationDegrees: viewingRotationDegrees) {
                    MobileCameraLevelBar(rollDegrees: rollDegrees, viewingRollDegrees: viewingRoll)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("水平仪")
                        .accessibilityValue(String(format: "%+.1f°", viewingRoll))
                        .accessibilityIdentifier("camera-level-indicator")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .allowsHitTesting(false)
    }
}

private struct MobileCameraGridOverlay: View {
    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            var path = Path()
            for index in 1...2 {
                let fraction = CGFloat(index) / 3
                path.move(to: CGPoint(x: size.width * fraction, y: 0))
                path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                path.move(to: CGPoint(x: 0, y: size.height * fraction))
                path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
            }
            // A dark under-stroke keeps the white thirds readable on bright
            // skies without adding another view or a gradient.
            context.stroke(path, with: .color(.black.opacity(0.32)), lineWidth: 1.6)
            context.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("九宫格")
        .accessibilityIdentifier("camera-grid-overlay")
    }
}

/// Two line segments form a broken horizon while tilted and join into one
/// accent line when level. The short center tick marks the optical center.
private struct MobileCameraLevelBar: View {
    /// Window-coordinate horizon angle; the line is drawn at `-rollDegrees`.
    let rollDegrees: Double
    /// Same horizon in the viewer's rotated frame; this one drives the level
    /// color and the spoken angle.
    let viewingRollDegrees: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = MobileCameraLevelGuide.isLevel(viewingRollDegrees)
        let color: Color = level ? MobileTheme.accent : .white.opacity(0.9)
        GeometryReader { geometry in
            let width = min(max(120, geometry.size.width * 0.58), 300)
            let segment = width / 2
            ZStack {
                HStack(spacing: level ? 0 : 10) {
                    Capsule().fill(color).frame(width: segment, height: 1.5)
                    Capsule().fill(color).frame(width: segment, height: 1.5)
                }
                .shadow(color: .black.opacity(level ? 0.2 : 0.55), radius: 2, y: 0.5)
                Capsule().fill(color).frame(width: 1.5, height: 9)
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 0.5)
            }
            .frame(width: width, height: 12)
            .rotationEffect(.degrees(-rollDegrees))
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            .animation(reduceMotion ? nil : .linear(duration: 0.06), value: rollDegrees)
        }
    }
}

/// Compact RGB + luma plot of the live viewfinder. The editor's developed
/// histogram keeps its own 256-bin model; this one is deliberately small.
struct MobileCameraLiveHistogramView: View {
    let histogram: MobileCameraLiveHistogram?
    let isAvailable: Bool

    var body: some View {
        ZStack {
            if !isAvailable {
                Text("直方图不可用").font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
            } else if let histogram {
                plot(histogram)
            } else {
                Text("直方图").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(width: 104, height: 58)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("实时直方图")
        .accessibilityValue(isAvailable ? (histogram == nil ? "正在计算" : "曝光与色彩分布") : "此设备不可用")
        .accessibilityIdentifier("camera-live-histogram")
        .allowsHitTesting(false)
    }

    private func plot(_ histogram: MobileCameraLiveHistogram) -> some View {
        Canvas { context, size in
            let maximum = max(1, Double(histogram.maximumBin))
            func path(_ bins: ArraySlice<UInt32>) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    let x = Double(index) / Double(MobileCameraLiveHistogram.binCount - 1) * size.width
                    let y = size.height * (1 - Double(value) / maximum)
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                return path
            }
            let luma = path(histogram.luma)
            context.fill(luma, with: .color(.white.opacity(0.22)))
            context.stroke(luma, with: .color(.white.opacity(0.55)), lineWidth: 0.6)
            context.blendMode = .screen
            for (bins, color) in [(histogram.red, Color.red), (histogram.green, Color.green),
                                  (histogram.blue, Color.blue)] {
                let path = path(bins)
                context.fill(path, with: .color(color.opacity(0.22)))
                context.stroke(path, with: .color(color.opacity(0.8)), lineWidth: 0.6)
            }
        }
        .padding(5)
    }
}
