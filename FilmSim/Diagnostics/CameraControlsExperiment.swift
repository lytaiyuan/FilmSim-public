#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import UIKit

/// Exercises production camera controls with an explicitly simulated controller.
/// No Session, library, camera permission, running capture session or Photos job
/// is constructed. A dedicated flag can exercise shutter readiness, ending
/// deliberately before any capture or handoff; it never substitutes RAW pixels.
@MainActor
struct CameraControlsExperimentView: View {
    @State private var controller: MobileCameraController
    @State private var closed = false
    @State private var physicalOrientation = UIDevice.current.orientation.rawValue
    @State private var handoffRequests = 0

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--filmsim-camera-controls-experiment"), index+1 < arguments.count else {
            preconditionFailure("Camera controls regression requires an isolated UUID name")
        }
        let prefix = "FilmSimCameraControlsExperiment-", name = arguments[index+1]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard documents.path.contains("CoreSimulator"), name.hasPrefix(prefix),
              UUID(uuidString: String(name.dropFirst(prefix.count))) != nil, !name.contains("/"), !name.contains("..") else {
            preconditionFailure("Camera controls regression is restricted to an isolated Simulator UUID")
        }
        let suiteName = "FilmSim.camera-controls-regression." + String(name.dropFirst(prefix.count))
        guard let preferences = UserDefaults(suiteName: suiteName) else { preconditionFailure("Cannot open isolated regression preferences") }
        preferences.removePersistentDomain(forName: suiteName)
        let readiness = arguments.contains("--filmsim-camera-capture-readiness")
        let delay: UInt64 = arguments.contains("--filmsim-camera-settings-overlap") || readiness ? 1_500_000_000 : 0
        // A local fixture feed replaces the empty Simulator preview layer; the
        // production camera UI and exposure readbacks stay in place.
        let fixture = arguments.contains("--filmsim-camera-fixture")
            ? UIImage(contentsOfFile: documents.appendingPathComponent("CameraFixture.jpg").path)
            : nil
        _controller = State(initialValue: MobileCameraController.controlsRegression(preferences: preferences,
            settingsDelayNanoseconds: delay, liveSettingsAudit: arguments.contains("--filmsim-camera-live-settings-audit"),
            nativeSettingsDelayNanoseconds: readiness ? 2_500_000_000 : 0, captureReadinessRegression: readiness,
            startupDelayNanoseconds: arguments.contains("--filmsim-camera-startup-readiness") ? 12_000_000_000 : 0,
            simulatedPreview: fixture))
    }

    var body: some View {
        Group {
            if closed {
                Text("相机控件回归已安全关闭")
                    .accessibilityIdentifier("camera-controls-closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MobileTheme.background).foregroundStyle(MobileTheme.text)
            } else {
                MobileCameraView(onCancel: { closed = true }, onCapture: { _ in
                    handoffRequests += 1
                    throw MobileFailure.message("模拟器控件回归不允许拍摄或交接原片。")
                }, controller: controller)
            }
        }
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("相机控件回归状态")
                .accessibilityValue(snapshot())
                .accessibilityIdentifier("camera-controls-state")
                .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            physicalOrientation = UIDevice.current.orientation.rawValue
        }
        .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
        .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
    }

    private func snapshot() -> String {
        struct Zoom: Encodable {
            let id: String
            let displayFactor: Double
            let lensID: String
            let framingZoomFactor: Double
            let nativeZoomFactor: Double
            let title: String
        }
        struct State: Encodable {
            let ready: Bool
            let closed: Bool
            let mode: String
            let whiteBalanceAuto: Bool
            let whiteBalanceSelection: String
            let actualWhiteBalanceTemperature: Float?
            let actualWhiteBalanceTint: Float?
            let temperature: Float
            let tint: Float
            let aperture: Float
            let actualAperture: Float
            let automaticISO: Bool
            let automaticAperture: Bool
            let requestedISO: Float
            let actualISO: Float
            let requestedShutterSeconds: Double
            let actualShutterSeconds: Double
            let exposureBias: Float
            let meteringOffset: Float
            let exposurePolicy: [String: Bool]
            let fixedISOSupport: [String: Bool]
            let zoomOptions: [Zoom]
            let selectedZoomID: String?
            let displayZoomFactor: Double
            let nativeZoomFactor: Double
            let framingZoomFactor: Double
            let rawFormat: String
            let selectedDimensionsID: String
            let actualRAWDimensionsID: String?
            let resolutionOptions: [String]
            let settingsRequestVersion: UInt64
            let settingsSubmittedVersion: UInt64
            let settingsAppliedVersion: UInt64
            let settingsCoalescedRequestCount: UInt64
            let isApplyingSettings: Bool
            let isApplyingNativeSettings: Bool
            let appliedSettingsRevision: UInt64
            let isUpdatingCaptureConfiguration: Bool
            let isWaitingForExposureStability: Bool
            let isCaptureInProgress: Bool
            let isPreparingCapture: Bool
            let capturePreparationMessage: String
            let captureAttempts: Int
            let capturePreparedCount: Int
            let captureCancelledCount: Int
            let frozenCaptureSettings: MobileCameraSettings?
            let preparedCaptureSettings: MobileCameraSettings?
            let frozenCaptureVersion: UInt64
            let preparedCaptureVersion: UInt64
            let controllerState: String
            let startupInFlight: Bool
            let startupCompletionCount: Int
            let startupPreviewProbe: Bool
            let liveSettingsInputCount: Int
            let liveSettingsAudit: [MobileCameraController.LiveSettingsAudit]
            let appliedRAWFormat: String
            let appliedPhotoDimensionsID: String?
            let physicalOrientation: Int
            let layoutOrientation: Int
            let gravityLandscape: Bool
            let controlRotationAngle: Double
            let interfaceOrientation: Int
            let windowFrame: [Double]
            let windowSafeInsets: [Double]
            let captureRotationAngle: Double
            let handoffRequests: Int
            let selectedLensID: String
            let lensOptions: [String]
            let error: String?
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
        let windowFrame = window?.frame ?? .zero
        let safe = window?.safeAreaInsets ?? .zero
        let policy = controller.exposurePolicy
        let state = State(ready: controller.state == .running, closed: closed, mode: controller.mode.rawValue,
            whiteBalanceAuto: controller.whiteBalanceAuto,
            whiteBalanceSelection: controller.whiteBalanceSelection.rawValue,
            actualWhiteBalanceTemperature: controller.actualWhiteBalanceTemperature,
            actualWhiteBalanceTint: controller.actualWhiteBalanceTint,
            temperature: controller.whiteBalanceTemperature,
            tint: controller.whiteBalanceTint, aperture: controller.aperture, actualAperture: controller.actualAperture,
            automaticISO: controller.automaticISO, automaticAperture: controller.automaticAperture,
            requestedISO: controller.iso, actualISO: controller.actualISO,
            requestedShutterSeconds: controller.shutterSeconds, actualShutterSeconds: controller.actualShutterSeconds,
            exposureBias: controller.exposureBias, meteringOffset: controller.actualMeteringOffset,
            exposurePolicy: [
                "canAdjustAperture": policy.canAdjustAperture, "canAdjustShutter": policy.canAdjustShutter,
                "canAdjustISO": policy.canAdjustISO, "canAdjustExposureBias": policy.canAdjustExposureBias,
                "canToggleISOAutomatic": policy.canToggleISOAutomatic,
                "canToggleApertureAutomatic": policy.canToggleApertureAutomatic,
                "automaticShutter": policy.automaticShutter, "automaticISO": policy.automaticISO,
                "automaticAperture": policy.automaticAperture, "fixedISOAvailable": policy.fixedISOAvailable,
                "automaticISOAvailable": policy.automaticISOAvailable,
                "fixedApertureAvailable": policy.fixedApertureAvailable,
                "automaticApertureAvailable": policy.automaticApertureAvailable,
                "isManualShutterPriority": policy.isManualShutterPriority
            ],
            fixedISOSupport: [
                "A-native": controller.capabilities.exposureSupport.aperturePriorityFixedISONative,
                "S-native": controller.capabilities.exposureSupport.shutterPriorityAutoApertureFixedISONative,
                "A-metered-shutter": controller.capabilities.exposureSupport.aperturePriorityMeteredShutter,
                "S-metered-aperture": controller.capabilities.exposureSupport.shutterPriorityMeteredAperture
            ],
            zoomOptions: controller.zoomOptions.map { Zoom(id: $0.id, displayFactor: $0.displayFactor, lensID: $0.lensID,
                framingZoomFactor: $0.framingZoomFactor, nativeZoomFactor: $0.nativeZoomFactor, title: $0.title) },
            selectedZoomID: controller.selectedZoomID, displayZoomFactor: controller.displayZoomFactor,
            nativeZoomFactor: controller.nativeZoomFactor, framingZoomFactor: controller.framingZoomFactor,
            rawFormat: controller.rawFormat.rawValue, selectedDimensionsID: controller.selectedPhotoDimensionsID,
            actualRAWDimensionsID: controller.actualRAWDimensions?.id,
            resolutionOptions: controller.capabilities.photoDimensions.map(\.id),
            settingsRequestVersion: controller.settingsRequestVersion,
            settingsSubmittedVersion: controller.settingsSubmittedVersion,
            settingsAppliedVersion: controller.settingsAppliedVersion,
            settingsCoalescedRequestCount: controller.settingsCoalescedRequestCount,
            isApplyingSettings: controller.isApplyingSettings,
            isApplyingNativeSettings: controller.isApplyingNativeSettings,
            appliedSettingsRevision: controller.appliedSettingsRevision,
            isUpdatingCaptureConfiguration: controller.isUpdatingCaptureConfiguration,
            isWaitingForExposureStability: controller.isWaitingForExposureStability,
            isCaptureInProgress: controller.isCaptureInProgress,
            isPreparingCapture: controller.isPreparingCapture,
            capturePreparationMessage: controller.capturePreparationMessage,
            captureAttempts: controller.regressionCaptureAttempts,
            capturePreparedCount: controller.regressionCapturePreparedCount,
            captureCancelledCount: controller.regressionCaptureCancelledCount,
            frozenCaptureSettings: controller.regressionFrozenCaptureSettings,
            preparedCaptureSettings: controller.regressionPreparedCaptureSettings,
            frozenCaptureVersion: controller.regressionFrozenCaptureVersion,
            preparedCaptureVersion: controller.regressionPreparedCaptureVersion,
            controllerState: controller.state.rawValue,
            startupInFlight: controller.regressionStartupInFlight,
            startupCompletionCount: controller.regressionStartupCompletionCount,
            startupPreviewProbe: controller.regressionStartupPreviewProbe,
            liveSettingsInputCount: controller.liveSettingsInputCount,
            liveSettingsAudit: controller.liveSettingsAudit,
            appliedRAWFormat: controller.appliedRAWFormat.rawValue,
            appliedPhotoDimensionsID: controller.appliedPhotoDimensionsID,
            physicalOrientation: physicalOrientation,
            layoutOrientation: MobileCameraOrientation.shared.layoutOrientation.rawValue,
            gravityLandscape: MobileCameraOrientation.shared.isLandscape,
            controlRotationAngle: MobileCameraOrientation.shared.controlRotation.degrees,
            interfaceOrientation: scene?.interfaceOrientation.rawValue ?? 0,
            windowFrame: [Double(windowFrame.minX), Double(windowFrame.minY), Double(windowFrame.width), Double(windowFrame.height)],
            windowSafeInsets: [Double(safe.top), Double(safe.left), Double(safe.bottom), Double(safe.right)],
            captureRotationAngle: Double(controller.captureRotationAngle), handoffRequests: handoffRequests,
            selectedLensID: controller.selectedLensID, lensOptions: controller.lenses.map(\.id),
            error: controller.errorMessage)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
#endif
