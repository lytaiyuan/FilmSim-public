@preconcurrency import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Actual same-shot Bayer proxy returned by AVCapturePhoto once a still has
/// been accepted. The CGImage is immutable, lives only in memory, and is keyed
/// to the staged capture so no older shot can be shown for a newer one.
struct MobileCaptureNativePreview: Sendable {
    /// The native request is bounded to 1600×1200; anything larger is not a
    /// display proxy we asked for and is rejected rather than retained.
    static let maximumDimension = 1_600
    let captureID: UUID
    let image: CGImage
    let orientation: CGImagePropertyOrientation
}

/// A staged original plus its optional same-shot preview. The durable capture
/// remains a MobileStagedCapture; the proxy is never written to metadata.
struct MobileCaptureResult: Sendable {
    let capture: MobileStagedCapture
    let nativePreview: MobileCaptureNativePreview?
}

struct MobileCameraUpdate: @unchecked Sendable {
    var state: MobileCameraState
    var device: AVCaptureDevice?
    var lenses: [MobileCameraLens]
    var capabilities: MobileCameraCapabilities
    var settings: MobileCameraSettings
    var settingsChanged = false
    var requestedSettings: MobileCameraSettings?
    var shutter: Double = 0
    var iso: Float = 0
    var aperture: Float = 0
    var bias: Float = 0
    var offset: Float = 0
    var focusExposureLocked = false
    var focusLocked = false
    var actualRAWDimensions: MobileCameraPhotoDimensions?
    var whiteBalanceTemperature: Float?
    var whiteBalanceTint: Float?
    var zoomOptions: [MobileCameraZoomOption] = []
    var selectedZoomID = ""
    var nativeZoomFactor: Double = 1
    var framingZoomFactor: Double = 1
    var isPreparingCaptureResources = false
    var isWaitingForExposureStability = false
    var exposureSnapshot: MobileCameraExposureSnapshot?
    var isApplyingNativeSettings = false
    var appliedSettingsRevision: UInt64 = 0
    var settingsRevision: UInt64 = 0
    var position: MobileCameraPosition = .rear
    var captureRoute: MobileCameraCaptureRoute = .rearRAW
    var histogramAvailable = true
    var message: String?
}

/// Every session/device mutation, delegate result and DNG write uses this queue.
/// The main actor only publishes bounded UI state and never starts AVCaptureSession.
final class MobileCameraBackend: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "FilmSim.camera.session", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private let frameOutput = AVCaptureVideoDataOutput()
    private let frameQueue = DispatchQueue(label: "FilmSim.camera.frame-timestamps", qos: .userInitiated)
    private var frameDelegate: MobileCameraFrameTimestampDelegate?
    /// Live-preview histogram guide. The output never changes RAW still
    /// capture; with the Photo preset it is a preview proxy and its connection
    /// stays disabled while the switch is off.
    private let histogramOutput = AVCaptureVideoDataOutput()
    private let histogramQueue = DispatchQueue(label: "FilmSim.camera.live-histogram", qos: .userInitiated)
    /// Confined to `queue`: every access is dispatched there before the lazy
    /// initialization can run.
    private lazy var histogramDelegate = MobileCameraHistogramDelegate { [weak self] histogram in
        self?.publishHistogram(histogram)
    }
    private var histogramEnabled = false
    private var histogramOutputAdded = false
    private var histogramSettingsConfigured = false
    private var histogramAvailable = true
    private var usesDeliveredFrameGate: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--filmsim-camera-experiment") && args.contains("--filmsim-camera-delivered-frame-gate")
        #else
        return false
        #endif
    }
    private var frameDeliveryState = MobileCameraFrameDeliveryState()
    private var frameDeliveryGeneration: UInt64 { frameDeliveryState.generation }
    private var deliveredFrameSessionTime: CMTime?
    private var deliveredFrameHostTime: CMTime?
    private var deliveredFrameWidth: Int?
    private var deliveredFrameHeight: Int?
    private var deliveredFrameCount: UInt64 { frameDeliveryState.count }
    private let captureRoot: URL
    private var input: AVCaptureDeviceInput?
    private var devices: [AVCaptureDevice] = []
    private var backDevices: [AVCaptureDevice] = []
    private var frontDevices: [AVCaptureDevice] = []
    private var position: MobileCameraPosition = .rear
    private var routePolicy = MobileCameraRoutePolicy.rawWhenAvailable
    private var captureRoute: MobileCameraCaptureRoute = .rearRAW
    private var lensIDByPosition: [MobileCameraPosition: String] = [:]
    private var zoomIDByPosition: [MobileCameraPosition: String] = [:]
    private var retainedZoomByPosition: [MobileCameraPosition: MobileCameraZoomOption] = [:]
    private var routeSwitchGeneration: UInt64 = 0
    private var displayZoomCalibration: [String: Double] = [:]
    private var selectedZoomID = ""
    private var retainedZoomOption: MobileCameraZoomOption?
    private var framingZoomFactor: Double = 1
    private var capabilities = MobileCameraCapabilities()
    private var settings = MobileCameraSettings()
    private var active = false
    private var state: MobileCameraState = .idle
    private var focusExposureLocked = false
    private var focusLocked = false
    private var timer: DispatchSourceTimer?
    private var observations: [NSObjectProtocol] = []
    private var captureDelegate: MobileCameraCaptureDelegate?
    private var captureContinuation: CheckedContinuation<MobileCaptureResult, Error>?
    /// A submitted shutter owns a watchdog; the generation invalidates stale timers.
    private var captureWatchdogGeneration: UInt64 = 0
    /// Set when the interruption ended while a RAW was still in flight, so the
    /// restart is not dropped and can run once the capture completion lands.
    private var restartAfterCapture = false
    private var captureID: UUID?
    private var captureDate = Date()
    private var captureSettings = MobileCameraSettings()
    private var capturedData: Data?
    private var capturedMetadata: MobileCaptureMetadata?
    private var capturedPreview: MobileCaptureNativePreview?
    private var stagedCapture: MobileStagedCapture?
    private var processingError: Error?
    private var captureSubmitted = false
    private var captureWhiteBalanceGains: AVCaptureDevice.WhiteBalanceGains?
    private var captureCommandedShutterSeconds: Double?
    private var captureCommandedISO: Float?
    private var captureCommandedAperture: Float?
    private var captureRequiredParameterFrameHostSeconds: Double?
    private var captureRejectsPreParameterFrame: Bool?
    private var captureParameterFrameDeltaSeconds: Double?
    private var captureShutterReadbackEvidence: MobileCaptureShutterReadbackEvidence?
    private var actualRAWDimensions: MobileCameraPhotoDimensions?
    private var settingsRevision: UInt64 = 0
    private var revisionCounter: UInt64 = 0
    private var desiredSettings: MobileCameraSettings?
    private var desiredSettingsRevision: UInt64 = 0
    private var appliedSettingsRevision: UInt64 = 0
    private var nativeSettingsBatches: [UInt64: MobileCameraNativeSettingsBatch] = [:]
    private var pendingSettingsBatch: MobileCameraNativeSettingsBatch?
    private var nativeSettingsWindow = MobileCameraNativeSettingsWindow()
    private var nativeAcknowledgementWaiters: [UInt64: CheckedContinuation<MobileCameraSettingsApplicationReceipt, Error>] = [:]
    private var latestNativeReceipt: MobileCameraSettingsApplicationReceipt?
    private var nativeSettingsRequireResynchronization = false
    private var nativeSettingsSubmissions: UInt64 = 0
    private var nativeSettingsAcknowledgements: UInt64 = 0
    private var lastNativeSubmissionRevision: UInt64 = 0
    private var lastNativeAcknowledgementRevision: UInt64 = 0
    private var lastNativeSubmissionUptime: Double?
    private var lastNativeAcknowledgementUptime: Double?
    private var priorityMeterInFlight = false
    private var priorityMeterGeneration: UInt64 = 0
    private var priorityMeterCommandID: UUID?
    private var priorityMeterRetirements: UInt64 = 0
    private var lastExposureSetter: String?
    private var lastNumericShutterCommand: Double?
    private var lastNumericISOCommand: Float?
    private var lastNumericApertureCommand: Float?
    private var hybridPreviewShutterSeconds: Double?
    private var hybridStillTarget: (revision: UInt64, deviceID: String, iso: Float, limited: Bool)?
    private var settingsSyncDeviceSeconds: Double?
    private var settingsSyncSessionSeconds: Double?
    private var settingsSyncHostTime: CMTime?
    private var settingsSyncFutureSeconds: Double?
    private var directSettingsFenceSessionSeconds: Double?
    private var directSettingsFenceHostTime: CMTime?
    private var settingsFrameWaitGeneration: UInt64 = 0
    private var meteredShutterSeconds: Double?
    private var meteredLensAperture: Float?
    private var meteredISO: Float?
    private var meterSampleGate = MobileCameraMeterSampleGate()
    private var meterObservation: NSKeyValueObservation?
    private var meterObservationGeneration: UInt64 = 0
    private var exposureSampleSequence: UInt64 = 0
    private var lastExposureSampleAt: Double?
    private var latestExposureSnapshot = MobileCameraExposureSnapshot()
    private var exposureStability = MobileCameraExposureStabilityTracker()
    private var nativeExposureCommands: Set<UUID> = []
    private enum CommandDomain: Equatable { case exposure, whiteBalance, bias }
    private var unbatchedCommandDomains: [UUID: CommandDomain] = [:]
    private var nativeCommandBatchOwners: [UUID: UInt64] = [:]
    private var issuingNativeBatchRevision: UInt64?
    private var unbatchedCommandRetirements: UInt64 = 0
    private var preferredFrameDuration: Double = 1.0 / 30
    private var lastReadoutPublication: Double = 0
    private var exposurePreparation: MobileCameraExposurePreparation?
    private var capturePreparationID: UUID?
    private let captureSubmissionGate = MobileCameraCaptureSubmissionGate()
    #if DEBUG
    private var captureTrace: MobileCameraCaptureTrace?
    #endif
    private var setterCounts = MobileCameraSettingsSetterCounts()
    private var preparedResourceKey: String?
    private var desiredResourceKey: String?
    private var preparationGeneration: UInt64 = 0
    private var preparationWork: DispatchWorkItem?
    private var isPreparingCaptureResources = false
    private var preparationError: Error?
    private var preparationCalls = 0
    private var lastPreparationMilliseconds: Double?
    private var preparationWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var captureResourceWaiterID: UUID?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private struct Startup {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
        let requested: MobileCameraSettings
        var opening: MobileCameraSettings
        var revision: UInt64 = 0
        var deviceID: String = ""
        var position: MobileCameraPosition = .rear
        var acknowledged = false
    }
    private var startup: Startup?
    private var startupStartedUptime: Double?
    private var startupStreamRunningUptime: Double?
    private var startupSettingsSubmittedUptime: Double?
    private var startupNativeAcknowledgementUptime: Double?
    private var startupReadyUptime: Double?
    private var startupSettingsRevision: UInt64?
    private let publish: @Sendable (MobileCameraUpdate) -> Void
    private let publishHistogram: @Sendable (MobileCameraLiveHistogram?) -> Void

    init(captureRoot: URL = MobileLibrary.folder,
         publish: @escaping @Sendable (MobileCameraUpdate) -> Void,
         publishHistogram: @escaping @Sendable (MobileCameraLiveHistogram?) -> Void = { _ in }) {
        self.captureRoot = captureRoot
        self.publish = publish
        self.publishHistogram = publishHistogram
    }

    deinit {
        timer?.cancel()
        observations.forEach(NotificationCenter.default.removeObserver)
    }

    func start(settings requested: MobileCameraSettings, preferredLensID: String?, preferredZoomID: String? = nil,
               preferredPosition: MobileCameraPosition = .rear,
               routePolicy: MobileCameraRoutePolicy = .rawWhenAvailable) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                self.routeSwitchGeneration &+= 1
                guard self.captureContinuation == nil else {
                    continuation.resume(throwing: MobileCameraError.notReady)
                    return
                }
                // Retired callbacks must never acknowledge this opening. In
                // particular, a superseded start owns just its continuation.
                self.cancelStartup(error: CancellationError())
                self.failNativeSettings(CancellationError(), publishError: false)
                self.retirePriorityMeterCommand()
                self.nativeExposureCommands.removeAll()
                self.unbatchedCommandDomains.removeAll()
                self.nativeCommandBatchOwners.removeAll()
                self.resetSettingsClock()
                self.timer?.cancel(); self.timer = nil
                let id = UUID()
                self.routePolicy = routePolicy
                self.startup = Startup(id: id, continuation: continuation, requested: requested, opening: requested,
                                       position: preferredPosition)
                self.startupStartedUptime = ProcessInfo.processInfo.systemUptime
                self.startupStreamRunningUptime = nil
                self.startupSettingsSubmittedUptime = nil
                self.startupNativeAcknowledgementUptime = nil
                self.startupReadyUptime = nil
                self.startupSettingsRevision = nil
                do {
                    self.active = true
                    self.resetFrameDelivery()
                    self.state = .configuring
                    self.emit()
                    if self.input == nil || self.position != preferredPosition {
                        try self.configure(preferredPosition: preferredPosition, preferredLensID: preferredLensID,
                                           preferredZoomID: preferredZoomID, requestedRAWFormat: requested.rawFormat)
                    }
                    else if self.usesDeliveredFrameGate { self.bindFrameTimestampDelegate() }
                    // A reused input skips configure()/replaceInput(); attach
                    // the opt-in histogram output before the stream starts so
                    // enabling it in App Settings survives a camera restart.
                    if self.histogramEnabled, !self.histogramOutputAdded {
                        self.session.beginConfiguration()
                        self.configureHistogramOutput()
                        self.session.commitConfiguration()
                        self.finalizeHistogramOutput()
                    }
                    var opening = self.settingsAdjustedForRoute(requested)
                    if opening.mode != .auto, self.disabledReason(for: opening.mode) != nil { opening.mode = .auto }
                    // Session startup alone does not acknowledge exposure. Apply
                    // on a running stream, then wait for this opening's native
                    // first-effective-buffer callbacks without blocking the queue.
                    if !self.session.isRunning { self.session.startRunning() }
                    guard self.session.isRunning else { throw MobileCameraError.setupFailed }
                    self.prepareHistogramForRunningSession()
                    self.startupStreamRunningUptime = ProcessInfo.processInfo.systemUptime
                    let group = DispatchGroup()
                    try self.apply(opening, synchronization: group, forceNative: true)
                    self.startup?.opening = opening
                    self.startup?.revision = self.settingsRevision
                    self.startup?.deviceID = self.input?.device.uniqueID ?? ""
                    self.startup?.position = self.position
                    self.startupSettingsRevision = self.settingsRevision
                    self.startupSettingsSubmittedUptime = ProcessInfo.processInfo.systemUptime
                    self.prepareCaptureResources()
                    group.notify(queue: self.queue) { [weak self] in
                        guard let self, self.startup?.id == id else { return }
                        self.startup?.acknowledged = true
                        self.startupNativeAcknowledgementUptime = ProcessInfo.processInfo.systemUptime
                        self.completeStartupIfReady()
                    }
                    self.queue.asyncAfter(deadline: .now() + max(8, MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: opening.shutterSeconds))) { [weak self] in
                        self?.failStartup(id, error: MobileCameraError.captureFailed("相机未能恢复拍摄参数，请重新打开相机。"))
                    }
                } catch {
                    self.failStartup(id, error: error)
                }
            }
        }
    }

    private func cancelStartup(error: Error) {
        guard let pending = startup else { return }
        startup = nil
        pending.continuation.resume(throwing: error)
    }

    private func failStartup(_ id: UUID, error: Error) {
        guard let pending = startup, pending.id == id else { return }
        startup = nil
        active = false
        stopSession()
        state = .failed
        emit(message: error.localizedDescription)
        pending.continuation.resume(throwing: error)
    }

    private func completeStartupIfReady() {
        guard let pending = startup, pending.acknowledged else { return }
        guard active, session.isRunning, state == .configuring,
              input?.device.uniqueID == pending.deviceID, position == pending.position,
              settingsRevision == pending.revision, desiredSettingsRevision == pending.revision else {
            failStartup(pending.id, error: MobileCameraError.settingsChanged)
            return
        }
        guard nativeExposureCommands.isEmpty, settingsFrameAvailable else { return }
        startup = nil
        startupReadyUptime = ProcessInfo.processInfo.systemUptime
        appliedSettingsRevision = pending.revision
        state = .running
        installTimer()
        let notice = pending.requested.rawFormat != pending.opening.rawFormat
            ? "此镜头不支持所选 RAW 格式，已恢复可用 RAW。" : nil
        emit(message: notice, settingsChanged: true, requestedSettings: pending.requested)
        pending.continuation.resume()
    }

    func stop() {
        captureSubmissionGate.invalidate()
        queue.async { [self] in
            self.routeSwitchGeneration &+= 1
            self.active = false
            self.cancelExposureWait(error: CancellationError())
            self.capturePreparationID = nil
            self.timer?.cancel()
            self.timer = nil
            // Once submitted, wait for the native photo result before stopping the session.
            if self.captureContinuation == nil { self.stopSession() }
        }
    }

    func stopAndWait() async {
        captureSubmissionGate.invalidate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                self.routeSwitchGeneration &+= 1
                self.active = false
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                self.timer?.cancel()
                self.timer = nil
                self.stopWaiters.append(continuation)
                if self.captureContinuation == nil { self.stopSession() }
            }
        }
    }

    /// The guide switch is independent of RAW capture. Enabling is opt-in: the
    /// optional video output is attached only while the guide is on and is
    /// removed again on disable, so the default RAW path keeps its original
    /// session configuration. All work runs on the session queue.
    func setHistogramEnabled(_ enabled: Bool) {
        queue.async { [self] in
            histogramDelegate.setEnabled(enabled)
            guard histogramEnabled != enabled else {
                if enabled { installHistogramOutputIfNeeded() }
                applyHistogramConnectionState()
                return
            }
            histogramEnabled = enabled
            if enabled {
                installHistogramOutputIfNeeded()
            } else {
                publishHistogram(nil)
                removeHistogramOutputIfNeeded()
            }
            applyHistogramConnectionState()
        }
    }

    func selectLens(_ id: String, settings requested: MobileCameraSettings) async throws {
        let zoomID: String? = await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: self.zoomOptions(for: requested.rawFormat).first {
                    $0.lensID == id && $0.nativeZoomFactor == 1 && $0.framingZoomFactor == 1
                }?.id)
            }
        }
        guard let zoomID else { throw MobileCameraError.noCamera }
        try await selectZoom(zoomID, settings: requested)
    }

    /// Switch the logical front/rear route. This is a device swap, not a zoom:
    /// the old input, pending exposure preparation and native settings are
    /// retired before the new physical device is configured.
    func selectPosition(_ newPosition: MobileCameraPosition, settings requested: MobileCameraSettings,
                        routePolicy newPolicy: MobileCameraRoutePolicy) async throws {
        captureSubmissionGate.invalidate()
        let epoch = captureSubmissionGate.current()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard self.active, self.session.isRunning, self.state == .running,
                      self.captureSubmissionGate.isCurrent(epoch), self.captureContinuation == nil else {
                    continuation.resume(throwing: MobileCameraError.notReady)
                    return
                }
                guard newPosition != self.position else { continuation.resume(); return }
                self.routeSwitchGeneration &+= 1
                let switchGeneration = self.routeSwitchGeneration
                let previousPosition = self.position
                let previousDevice = self.input?.device
                let previousSettings = self.settings
                let previousZoomID = self.selectedZoomID
                let previousZoomOption = self.retainedZoomOption
                let previousRoute = self.captureRoute
                let previousCapabilities = self.capabilities
                self.routePolicy = newPolicy
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                self.state = .configuring
                self.emit()
                do {
                    self.lensIDByPosition[previousPosition] = previousDevice?.uniqueID
                    self.zoomIDByPosition[previousPosition] = previousZoomID
                    self.retainedZoomByPosition[previousPosition] = previousZoomOption
                    self.position = newPosition
                    self.applyDevices(for: newPosition)
                    guard let device = self.selectedDevice(preferredLensID: self.lensIDByPosition[newPosition]) else {
                        throw MobileCameraError.noCamera
                    }
                    try self.replaceInput(with: device, position: newPosition)
                    self.actualRAWDimensions = nil
                    self.focusExposureLocked = false
                    self.focusLocked = false
                    let startupFormat: MobileCameraRAWFormat = self.captureRoute.isRAW
                        ? (self.capabilities.rawFormats.contains(requested.rawFormat) ? requested.rawFormat
                            : (self.capabilities.rawFormats.first ?? .bayer))
                        : .bayer
                    // A remembered non-destructive framing crop is offered only
                    // while it is the retained option; restore it before asking
                    // for the new position's option list.
                    self.retainedZoomOption = self.retainedZoomByPosition[newPosition]
                    let options = self.zoomOptions(for: startupFormat)
                    if let remembered = self.zoomIDByPosition[newPosition],
                       let option = options.first(where: { $0.id == remembered && $0.lensID == device.uniqueID }) {
                        self.selectedZoomID = option.id
                        self.retainedZoomOption = option
                    } else {
                        self.selectedZoomID = options.first {
                            $0.lensID == device.uniqueID && $0.nativeZoomFactor == 1 && $0.framingZoomFactor == 1
                        }?.id ?? options.first { $0.lensID == device.uniqueID }?.id ?? ""
                        self.retainedZoomOption = nil
                    }
                    let synchronized = DispatchGroup()
                    var effective = self.settingsAdjustedForRoute(requested)
                    effective = MobileCameraExposurePolicy.settingsAfterLensChange(effective, capabilities: self.capabilities)
                    let requestedMode = requested.mode
                    var modeNotice: String?
                    if effective.mode != requestedMode {
                        modeNotice = requestedMode == .aperturePriority && !self.capabilities.variableAperture
                            ? "此镜头为固定光圈，已切换为 AUTO。"
                            : "当前镜头不支持所选曝光档位，已切换为 AUTO。"
                    }
                    if effective.mode != .auto, self.disabledReason(for: effective.mode) != nil {
                        effective.mode = .auto
                        modeNotice = modeNotice ?? "当前镜头不支持所选曝光档位，已切换为 AUTO。"
                    }
                    do {
                        try self.apply(effective, synchronization: synchronized, forceNative: true)
                    } catch MobileCameraError.unsupportedMode(let reason) where effective.mode != .auto {
                        // The new physical camera may reject the full fixed
                        // shutter/ISO/WB tuple even though the coarse mode
                        // checks passed. Keep the route switch useful by
                        // falling back to AUTO, exactly as a lens change does.
                        effective.mode = .auto
                        modeNotice = "当前镜头不支持所选曝光设置，已切换为 AUTO。\(reason)"
                        try self.apply(effective, synchronization: synchronized, forceNative: true)
                    }
                    let notice = modeNotice
                    let switchRevision = self.settingsRevision
                    let deviceID = device.uniqueID
                    let acknowledgement = MobileCameraAcknowledgement()
                    synchronized.notify(queue: self.queue) {
                        guard !acknowledgement.completed else { return }
                        acknowledgement.completed = true
                        guard self.routeSwitchGeneration == switchGeneration, self.active,
                              self.position == newPosition, self.input?.device.uniqueID == deviceID,
                              self.settingsRevision == switchRevision else {
                            // The physical swap may be complete while a newer
                            // revision owns the control path. Release this
                            // waiter without claiming the switch acknowledgement.
                            if self.routeSwitchGeneration == switchGeneration, self.active,
                               self.position == newPosition, self.input?.device.uniqueID == deviceID {
                                self.state = self.session.isRunning ? .running : .idle
                                self.emit()
                            }
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        self.lensIDByPosition[newPosition] = deviceID
                        self.zoomIDByPosition[newPosition] = self.selectedZoomID
                        self.retainedZoomByPosition[newPosition] = self.retainedZoomOption
                        self.state = self.active ? .running : .idle
                        self.emit(message: notice, settingsChanged: true, requestedSettings: requested)
                        continuation.resume()
                    }
                    self.queue.asyncAfter(deadline: .now() + 8) {
                        guard !acknowledgement.completed else { return }
                        acknowledgement.completed = true
                        guard self.routeSwitchGeneration == switchGeneration, self.active,
                              self.position == newPosition, self.input?.device.uniqueID == deviceID,
                              self.settingsRevision == switchRevision else {
                            // The physical swap may be complete while a newer
                            // revision owns the control path. Release this
                            // waiter without claiming the switch acknowledgement.
                            if self.routeSwitchGeneration == switchGeneration, self.active,
                               self.position == newPosition, self.input?.device.uniqueID == deviceID {
                                self.state = self.session.isRunning ? .running : .idle
                                self.emit()
                            }
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        self.state = self.active ? .running : .idle
                        let error = MobileCameraError.captureFailed("镜头位置参数未能及时生效，请重试。")
                        self.emit(message: error.localizedDescription)
                        continuation.resume(throwing: error)
                    }
                } catch {
                    guard self.routeSwitchGeneration == switchGeneration else {
                        continuation.resume(throwing: error)
                        return
                    }
                    do {
                        self.position = previousPosition
                        self.applyDevices(for: previousPosition)
                        if let previousDevice, self.input?.device.uniqueID != previousDevice.uniqueID {
                            try self.replaceInput(with: previousDevice, position: previousPosition)
                        } else {
                            self.captureRoute = previousRoute
                            self.capabilities = previousCapabilities
                        }
                        self.selectedZoomID = previousZoomID
                        self.retainedZoomOption = previousZoomOption
                        self.zoomIDByPosition[previousPosition] = previousZoomID
                        self.retainedZoomByPosition[previousPosition] = previousZoomOption
                        try self.apply(previousSettings, forceNative: true)
                        self.state = self.active ? .running : .idle
                    } catch { self.state = .failed }
                    self.emit(message: error.localizedDescription, settingsChanged: true, requestedSettings: requested)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func selectZoom(_ id: String, settings requested: MobileCameraSettings) async throws {
        captureSubmissionGate.invalidate()
        let zoomEpoch = captureSubmissionGate.current()
        let current: MobileCameraSettings = await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: desiredSettings ?? settings) }
        }
        _ = try await prepareExposureForCapture(settings: current)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard self.active, self.session.isRunning, self.state == .running,
                      self.captureSubmissionGate.isCurrent(zoomEpoch), self.captureContinuation == nil else {
                    continuation.resume(throwing: MobileCameraError.notReady)
                    return
                }
                self.routeSwitchGeneration &+= 1
                let previousDevice = self.input?.device, previousSettings = self.settings
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                let previousZoomID = self.selectedZoomID
                let previousZoomOption = self.retainedZoomOption
                do {
                    guard let option = self.zoomOptions(for: requested.rawFormat).first(where: { $0.id == id }),
                          let device = self.devices.first(where: { $0.uniqueID == option.lensID }) else {
                        throw MobileCameraError.noCamera
                    }
                    self.state = .configuring
                    self.emit()
                    self.retainedZoomOption = option
                    let replacedInput = self.input?.device.uniqueID != device.uniqueID
                    if replacedInput { try self.replaceInput(with: device, position: self.position) }
                    self.selectedZoomID = id
                    self.actualRAWDimensions = nil
                    self.focusExposureLocked = false
                    self.focusLocked = false
                    let synchronized = DispatchGroup()
                    let effective = MobileCameraExposurePolicy.settingsAfterLensChange(requested, capabilities: self.capabilities)
                    let modeNotice = effective.mode != requested.mode ? "此镜头为固定光圈，已切换为 AUTO。" : nil
                    try self.apply(effective, synchronization: synchronized, forceNative: replacedInput)
                    if replacedInput { self.prepareCaptureResources() }
                    let acknowledgement = MobileCameraAcknowledgement()
                    synchronized.notify(queue: self.queue) {
                        guard !acknowledgement.completed else { return }
                        acknowledgement.completed = true
                        self.lensIDByPosition[self.position] = self.input?.device.uniqueID
                        self.zoomIDByPosition[self.position] = self.selectedZoomID
                        self.retainedZoomByPosition[self.position] = self.retainedZoomOption
                        self.state = self.active ? .running : .idle
                        self.emit(message: modeNotice, settingsChanged: true, requestedSettings: requested)
                        continuation.resume()
                    }
                    self.queue.asyncAfter(deadline: .now() + 8) {
                        guard !acknowledgement.completed else { return }
                        acknowledgement.completed = true
                        self.state = self.active ? .running : .idle
                        let error = MobileCameraError.captureFailed("倍率参数未能及时生效，请重试。")
                        self.emit(message: error.localizedDescription)
                        continuation.resume(throwing: error)
                    }
                } catch {
                    do {
                        if let previousDevice, self.input?.device.uniqueID != previousDevice.uniqueID {
                            try self.replaceInput(with: previousDevice, position: self.position)
                        }
                        self.selectedZoomID = previousZoomID
                        self.retainedZoomOption = previousZoomOption
                        try self.apply(previousSettings, forceNative: true)
                        self.state = self.active ? .running : .idle
                    } catch { self.state = .failed }
                    self.emit(message: error.localizedDescription, settingsChanged: true, requestedSettings: requested)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func applySettings(_ requested: MobileCameraSettings, legacyReplay: Bool = false) async throws -> MobileCameraSettingsApplicationReceipt {
        try await requestSettings(requested, legacyReplay: legacyReplay, waitForAcknowledgement: true)
    }

    /// Queue acceptance is deliberately independent of a sensor-frame ACK.
    /// A bounded native leading/trailing pair plus one replaceable pending
    /// snapshot prevents slider events from building a history of old targets.
    func submitSettings(_ requested: MobileCameraSettings) async throws -> MobileCameraSettingsApplicationReceipt {
        try await requestSettings(requested, legacyReplay: false, waitForAcknowledgement: false)
    }

    private func requestSettings(_ requested: MobileCameraSettings, legacyReplay: Bool,
                                 waitForAcknowledgement: Bool) async throws -> MobileCameraSettingsApplicationReceipt {
        let submittedAt = ProcessInfo.processInfo.systemUptime
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MobileCameraSettingsApplicationReceipt, Error>) in
            queue.async { [self] in
                guard self.active, self.session.isRunning, self.captureContinuation == nil, self.startup == nil,
                      self.state == .running || self.state == .configuring else {
                    continuation.resume(throwing: MobileCameraError.settingsChanged)
                    return
                }
                do {
                    let accepted = requested.clamped(to: capabilities)
                    var checkedCapabilities = capabilities
                    if let device = input?.device {
                        checkedCapabilities.exposureSupport = exposureSupport(device, settings: accepted, capabilities: capabilities)
                    }
                    if let reason = MobileCameraExposurePolicy(settings: accepted, capabilities: checkedCapabilities).validationError {
                        throw MobileCameraError.unsupportedMode(reason)
                    }
                    if captureRoute.isRAW {
                        guard capabilities.rawFormats.contains(accepted.rawFormat) else { throw MobileCameraError.rawUnavailable }
                    }
                    if accepted.flash != .off, input?.device.isFlashAvailable != true {
                        throw MobileCameraError.captureFailed("闪光灯暂时不可用，请关闭闪光灯或等待设备冷却。")
                    }
                    if !legacyReplay, desiredSettings == accepted,
                       let receipt = latestNativeReceipt, receipt.backendRevision == desiredSettingsRevision {
                        continuation.resume(returning: receipt)
                        return
                    }
                    if let superseded = pendingSettingsBatch {
                        nativeAcknowledgementWaiters.removeValue(forKey: superseded.revision)?.resume(throwing: CancellationError())
                    }
                    if desiredSettings != accepted {
                        captureSubmissionGate.invalidate()
                        capturePreparationID = nil
                        cancelExposureWait(error: CancellationError())
                    }
                    revisionCounter &+= 1
                    let batch = MobileCameraNativeSettingsBatch(revision: revisionCounter, settings: accepted,
                        requested: requested, submittedAt: submittedAt, deviceID: input?.device.uniqueID ?? "", legacyReplay: legacyReplay)
                    desiredSettings = accepted; desiredSettingsRevision = batch.revision
                    pendingSettingsBatch = batch
                    nativeSettingsWindow.enqueue(batch.revision)
                    capabilities.exposureSupport = checkedCapabilities.exposureSupport
                    if waitForAcknowledgement { nativeAcknowledgementWaiters[batch.revision] = continuation }
                    else { continuation.resume(returning: batch.receipt(nativeAcknowledged: false, now: ProcessInfo.processInfo.systemUptime)) }
                    launchPendingSettings()
                    emit(settingsChanged: true, requestedSettings: requested)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func launchPendingSettings() {
        guard active, session.isRunning, state == .running || state == .configuring,
              captureContinuation == nil,
              let batch = pendingSettingsBatch,
              nativeSettingsWindow.takeNext() == batch.revision else { return }
        pendingSettingsBatch = nil
        nativeSettingsBatches[batch.revision] = batch
        batch.startedAt = ProcessInfo.processInfo.systemUptime
        let before = setterCounts
        let synchronized = DispatchGroup()
        let previousOwner = issuingNativeBatchRevision
        issuingNativeBatchRevision = batch.revision
        defer { issuingNativeBatchRevision = previousOwner }
        do {
            try apply(batch.settings, synchronization: synchronized, forceNative: batch.legacyReplay || nativeSettingsRequireResynchronization,
                      legacyReplay: batch.legacyReplay, revision: batch.revision)
            nativeSettingsRequireResynchronization = false
            batch.counts = setterCounts.subtracting(before)
            batch.applyFinishedAt = ProcessInfo.processInfo.systemUptime
            nativeSettingsSubmissions &+= 1
            lastNativeSubmissionRevision = batch.revision
            lastNativeSubmissionUptime = batch.startedAt
            synchronized.notify(queue: queue) { [self] in
                guard nativeSettingsBatches[batch.revision] === batch else { return }
                batch.acknowledged = true
                nativeSettingsWindow.acknowledge(batch.revision)
                batch.acknowledgedAt = ProcessInfo.processInfo.systemUptime
                nativeSettingsAcknowledgements &+= 1
                lastNativeAcknowledgementRevision = batch.revision
                lastNativeAcknowledgementUptime = batch.acknowledgedAt
                advanceAcknowledgedSettings()
                launchPendingSettings()
                completeExposurePreparationIfReady()
                emit(settingsChanged: true, requestedSettings: desiredSettings)
            }
            queue.asyncAfter(deadline: .now() + max(3, MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: batch.settings.shutterSeconds))) { [self] in
                guard nativeSettingsBatches[batch.revision] === batch, !batch.acknowledged else { return }
                failNativeSettingsBatch(batch.revision, error: MobileCameraError.captureFailed("最新相机参数未能及时生效，请重试。"))
            }
        } catch {
            nativeSettingsRequireResynchronization = true
            latestNativeReceipt = nil
            nativeSettingsWindow.acknowledge(batch.revision)
            nativeSettingsBatches.removeValue(forKey: batch.revision)
            retireFailedBatchCommands([batch.revision])
            nativeAcknowledgementWaiters.removeValue(forKey: batch.revision)?.resume(throwing: error)
            if desiredSettingsRevision == batch.revision {
                desiredSettings = settings; desiredSettingsRevision = settingsRevision
            }
            cancelExposureWait(error: error)
            emit(message: error.localizedDescription, settingsChanged: true, requestedSettings: batch.requested)
            launchPendingSettings()
        }
    }

    private func advanceAcknowledgedSettings() {
        for revision in nativeSettingsBatches.keys.sorted() {
            guard let batch = nativeSettingsBatches[revision], batch.acknowledged else { break }
            appliedSettingsRevision = revision
            let receipt = batch.receipt(nativeAcknowledged: true, now: ProcessInfo.processInfo.systemUptime)
            latestNativeReceipt = receipt
            nativeAcknowledgementWaiters.removeValue(forKey: revision)?.resume(returning: receipt)
            nativeSettingsBatches.removeValue(forKey: revision)
        }
    }

    private func failNativeSettings(_ error: Error, publishError: Bool = true) {
        nativeSettingsRequireResynchronization = true
        latestNativeReceipt = nil
        retireFailedBatchCommands(Set(nativeSettingsBatches.keys))
        nativeSettingsBatches.removeAll(); pendingSettingsBatch = nil
        nativeSettingsWindow.reset()
        let waiters = Array(nativeAcknowledgementWaiters.values)
        nativeAcknowledgementWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
        cancelExposureWait(error: error)
        if publishError { emit(message: error.localizedDescription) }
    }

    private func retireFailedBatchCommands(_ revisions: Set<UInt64>) {
        let owned = MobileCameraExposureTiming.failedCommandIDs(owners: nativeCommandBatchOwners, failedRevisions: revisions)
        nativeExposureCommands.subtract(owned)
        owned.forEach { nativeCommandBatchOwners.removeValue(forKey: $0) }
    }

    private func failNativeSettingsBatch(_ revision: UInt64, error: Error) {
        guard nativeSettingsBatches.removeValue(forKey: revision) != nil else { return }
        retireFailedBatchCommands([revision])
        nativeSettingsWindow.acknowledge(revision)
        nativeAcknowledgementWaiters.removeValue(forKey: revision)?.resume(throwing: error)
        nativeSettingsRequireResynchronization = true
        latestNativeReceipt = nil
        if exposurePreparation?.revision == revision { cancelExposureWait(error: error) }
        advanceAcknowledgedSettings()
        launchPendingSettings()
        completeExposurePreparationIfReady()
        emit(message: desiredSettingsRevision == revision ? error.localizedDescription : nil)
    }

    func focusAndMeter(at point: CGPoint) async {
        captureSubmissionGate.invalidate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { continuation.resume() }
                guard self.captureContinuation == nil, let device = self.input?.device else { return }
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                self.exposureStability = .init()
                self.meterSampleGate.acknowledge(at: ProcessInfo.processInfo.systemUptime)
                do {
                    try self.resumeHybridPreviewAfterCancellation()
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    let position = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
                    if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = position }
                    if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                    if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = position }
                    // Changing the metering point must not erase A/S/M's parameter ownership.
                    self.focusExposureLocked = false
                    self.focusLocked = false
                    if self.settings.mode == .auto, device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                        self.recordDirectSettingsFence()
                    }
                    self.emit()
                } catch { self.emit(message: error.localizedDescription) }
            }
        }
    }

    func setFocusExposureLocked(_ locked: Bool) async {
        captureSubmissionGate.invalidate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { continuation.resume() }
                guard self.captureContinuation == nil, let device = self.input?.device else { return }
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                self.exposureStability = .init()
                do {
                    try self.resumeHybridPreviewAfterCancellation()
                    try device.lockForConfiguration()
                    if locked {
                        if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                        self.focusLocked = device.isFocusModeSupported(.locked)
                        // A/S/M keep their explicit parameter ownership. AE lock belongs to AUTO.
                        if self.settings.mode == .auto, device.isExposureModeSupported(.locked) {
                            device.exposureMode = .locked
                            self.recordDirectSettingsFence()
                            self.focusExposureLocked = true
                        }
                        device.unlockForConfiguration()
                    } else {
                        self.focusExposureLocked = false
                        self.focusLocked = false
                        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                        device.unlockForConfiguration()
                        try self.apply(self.settings, forceNative: true)
                    }
                    self.emit()
                } catch { self.emit(message: error.localizedDescription) }
            }
        }
    }

    /// Review uses `captureForReview` so the actual same-shot proxy travels with
    /// the accepted capture. Diagnostics project through the controller.
    func captureForReview(settings requested: MobileCameraSettings, saveToPhotos: Bool,
                          rotationAngle: CGFloat) async throws -> MobileCaptureResult {
        let preparationID = UUID()
        let enteredAt = ProcessInfo.processInfo.systemUptime
        let epoch = captureSubmissionGate.current()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await reserveCapturePreparation(preparationID, epoch: epoch, enteredAt: enteredAt)
            do {
                try Task.checkCancellation()
                do {
                    try await waitForCaptureResources(captureReservation: preparationID)
                } catch {
                    // A sticky preparation failure from an earlier attempt must not
                    // make every later shutter fail until the user changes a setting.
                    // Retry the preparation once before surfacing the error.
                    guard await retryCaptureResources(captureReservation: preparationID) else { throw error }
                    try await waitForCaptureResources(captureReservation: preparationID)
                }
                let ready = try await prepareExposureForCapture(settings: requested, captureReservation: preparationID, epoch: epoch)
                try Task.checkCancellation()
                return try await submitCapture(settings: requested, saveToPhotos: saveToPhotos, rotationAngle: rotationAngle,
                                               preparationID: preparationID, epoch: epoch, ready: ready)
            } catch {
                releaseCapturePreparation(preparationID)
                throw error
            }
        } onCancel: { [weak self] in
            self?.captureSubmissionGate.invalidate()
            self?.cancelExposurePreparation(id: preparationID)
        }
    }

    private func reserveCapturePreparation(_ id: UUID, epoch: UInt64, enteredAt: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard captureSubmissionGate.isCurrent(epoch) else { continuation.resume(throwing: CancellationError()); return }
                guard active, state == .running, captureContinuation == nil, capturePreparationID == nil,
                      exposurePreparation == nil else { continuation.resume(throwing: MobileCameraError.notReady); return }
                capturePreparationID = id
                #if DEBUG
                captureTrace = .init(id: id, entryUptime: enteredAt)
                #endif
                continuation.resume()
            }
        }
    }

    private func releaseCapturePreparation(_ id: UUID) {
        queue.async { [self] in
            if capturePreparationID == id {
                capturePreparationID = nil
                try? resumeHybridPreviewAfterCancellation()
            }
        }
    }

    private func submitCapture(settings requested: MobileCameraSettings, saveToPhotos: Bool, rotationAngle: CGFloat,
                               preparationID: UUID, epoch: UInt64, ready: MobileCameraExposureSnapshot) async throws -> MobileCaptureResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MobileCaptureResult, Error>) in
            queue.async { [self] in
                do {
                    guard self.active, self.session.isRunning, self.state == .running,
                          self.captureContinuation == nil else { throw MobileCameraError.notReady }
                    guard self.capturePreparationID == preparationID else { throw CancellationError() }
                    guard self.settingsRevision == ready.settingsRevision,
                          requested.clamped(to: self.capabilities) == self.settings else { throw CancellationError() }
                    guard self.makeExposureSnapshot().isReadyForCapture else {
                        throw MobileCameraError.captureFailed("最新相机参数仍在应用，请重试。")
                    }
                    let route = self.captureRoute
                    guard route.isRAW ? self.capabilities.supportsRAW : self.capabilities.supportsJPEG else {
                        throw route.isRAW ? MobileCameraError.rawUnavailable : MobileCameraError.jpegUnavailable
                    }
                    let accepted = requested.clamped(to: self.capabilities)
                    guard accepted.photoDimensionsID == self.settings.photoDimensionsID,
                          self.photoQuality(for: accepted) == self.photoQuality(for: self.settings) else {
                        throw MobileCameraError.settingsChanged
                    }
                    if route.isRAW {
                        guard accepted.rawFormat == self.settings.rawFormat else { throw MobileCameraError.settingsChanged }
                    }
                    // The requested revision is already acknowledged. Replaying
                    // the same AE/WB command here only delays the shutter.
                    if self.settings.flash != .off, self.input?.device.isFlashAvailable != true {
                        throw MobileCameraError.captureFailed("闪光灯暂时不可用，请关闭闪光灯或等待设备冷却。")
                    }
                    guard let selectedSize = self.selectedDimensions(for: self.settings) else {
                        throw route.isRAW ? MobileCameraError.rawUnavailable : MobileCameraError.jpegUnavailable
                    }
                    let freshDimensions = self.input?.device.activeFormat.supportedMaxPhotoDimensions ?? []
                    guard freshDimensions.contains(where: { Int($0.width) == selectedSize.width && Int($0.height) == selectedSize.height }),
                          selectedSize.width <= Int(self.output.maxPhotoDimensions.width),
                          selectedSize.height <= Int(self.output.maxPhotoDimensions.height) else {
                        throw MobileCameraError.settingsChanged
                    }
                    let raw: OSType?
                    if route.isRAW {
                        raw = self.rawPixelFormat(self.settings.rawFormat)
                        guard raw != nil, self.output.availableRawPhotoFileTypes.contains(.dng) else {
                            throw MobileCameraError.settingsChanged
                        }
                    } else {
                        raw = nil
                        guard self.discoveredJPEGAvailable() else { throw MobileCameraError.settingsChanged }
                    }
                    let id = UUID()
                    let date = Date()
                    let metadata = self.metadata(for: self.settings)
                    // Durable intent precedes the shutter. The same UUID owns every later retry.
                    let dimensions = selectedSize.videoDimensions
                    let estimatedBytes = Int64(dimensions.width) * Int64(dimensions.height) * 4 + 64 * 1_024 * 1_024
                    try MobileCaptureStore.prepareIntent(id: id, capturedAt: date, metadata: metadata,
                                                         saveToPhotos: saveToPhotos, estimatedBytes: estimatedBytes,
                                                         reviewDisposition: .awaitingConfirmation,
                                                         root: self.captureRoot)
                    let photoSettings: AVCapturePhotoSettings
                    if let raw {
                        #if DEBUG
                        let arguments = ProcessInfo.processInfo.arguments
                        let singleBracketProbe = arguments.contains("--filmsim-camera-experiment") &&
                            arguments.contains("--filmsim-camera-single-manual-bracket") &&
                            self.settings.rawFormat == .bayer && self.settings.mode != .auto &&
                            self.settings.flash == .off && self.output.maxBracketedCapturePhotoCount >= 1
                        self.captureTrace?.singleManualBracket = singleBracketProbe
                        if singleBracketProbe, let device = self.input?.device {
                            let fixedShutter = self.settings.mode == .manual || self.settings.mode == .shutterPriority
                            let fixedISO = self.settings.mode == .manual || !self.settings.automaticISO
                            let shutter = MobileCameraExposure.clamp(fixedShutter ? self.settings.shutterSeconds : CMTimeGetSeconds(device.exposureDuration),
                                to: self.capabilities.shutterRange)
                            let iso = MobileCameraExposure.clamp(fixedISO ? self.settings.iso : device.iso, to: self.capabilities.isoRange)
                            let manual = AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(exposureDuration: shutter.asCameraTime, iso: iso)
                            photoSettings = AVCapturePhotoBracketSettings(rawPixelFormatType: raw, processedFormat: nil, bracketedSettings: [manual])
                            self.captureTrace?.bracketShutterSeconds = shutter
                            self.captureTrace?.bracketISO = iso
                        } else { photoSettings = AVCapturePhotoSettings(rawPixelFormatType: raw) }
                        #else
                        photoSettings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                        #endif
                    } else {
                        photoSettings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                    }
                    photoSettings.photoQualityPrioritization = self.photoQuality(for: self.settings)
                    photoSettings.maxPhotoDimensions = dimensions
                    if let raw { self.configureNativePreview(photoSettings, rawPixelFormat: raw) }
                    if !(photoSettings is AVCapturePhotoBracketSettings) { photoSettings.flashMode = self.nativeFlash(self.settings.flash) }
                    if let connection = self.output.connection(with: .video),
                       connection.isVideoRotationAngleSupported(rotationAngle) {
                        connection.videoRotationAngle = rotationAngle
                    }
                    if let connection = self.output.connection(with: .video) { connection.videoScaleAndCropFactor = 1 }
                    if route.isRAW, self.settings.rawFormat == .bayer,
                       abs(Double(self.input?.device.videoZoomFactor ?? 1) - 1) > 0.0001 {
                        throw MobileCameraError.captureFailed("标准 RAW 要求原生镜头倍率为 1，未使用数字放大替代原片。")
                    }
                    // The storage preflight may take time. Recheck the physical
                    // tuple after IO, without restarting AE or bypassing a newly
                    // submitted software-meter setter between ready and shutter.
                    let readiness = self.makeExposureSnapshot()
                    guard readiness.isReadyForCapture,
                          readiness.settingsRevision == ready.settingsRevision,
                          self.settingsRevision == ready.settingsRevision,
                          self.appliedSettingsRevision == ready.settingsRevision else {
                        try? MobileCaptureStore.discardIncompleteIntent(id: id, root: self.captureRoot)
                        throw MobileCameraError.captureFailed("最新相机参数仍在应用，请重试。")
                    }
                    let submitted = self.captureSubmissionGate.submit(ifCurrent: epoch) {
                    #if DEBUG
                    self.captureTrace?.id = id
                    #endif
                    self.captureContinuation = continuation
                    let command = self.softwareExposureCommand()
                    self.captureCommandedShutterSeconds = command.shutter
                    self.captureCommandedISO = command.iso
                    self.captureCommandedAperture = command.aperture
                    self.captureShutterReadbackEvidence = self.shutterReadbackEvidence(
                        readiness: readiness, expectedRevision: ready.settingsRevision)
                    let frameRequirement = self.parameterFrameRequirement()
                    self.captureRequiredParameterFrameHostSeconds = frameRequirement.target
                    self.captureRejectsPreParameterFrame = frameRequirement.reject
                    self.captureParameterFrameDeltaSeconds = nil
                    self.capturePreparationID = nil
                    self.captureID = id
                    self.captureDate = date
                    self.captureSettings = self.settings
                    self.capturedData = nil
                    self.capturedMetadata = nil
                    self.capturedPreview = nil
                    self.stagedCapture = nil
                    self.processingError = nil
                    self.captureSubmitted = false
                    self.state = .capturing
                    let delegate = MobileCameraCaptureDelegate(
                        processed: { [weak self] photo, error in
                            let receivedAt = ProcessInfo.processInfo.systemUptime
                            self?.queue.async { [weak self] in
                                guard self?.captureID == id else { return }
                                self?.process(photo, error: error, saveToPhotos: saveToPhotos, receivedAt: receivedAt)
                            }
                        }, finished: { [weak self] error in
                            #if DEBUG
                            let receivedAt = ProcessInfo.processInfo.systemUptime
                            #endif
                            self?.queue.async { [weak self] in
                                guard self?.captureID == id else { return }
                                #if DEBUG
                                self?.captureTrace?.finalCallbackUptime = receivedAt
                                self?.captureTrace?.finalError = error?.localizedDescription
                                #endif
                                self?.finishCapture(error: error)
                            }
                        })
                    self.captureDelegate = delegate // Own the delegate through the final capture callback.
                    self.emit()
                    self.captureWhiteBalanceGains = self.input.flatMap { self.validWhiteBalanceGains(for: $0.device) }
                    self.captureSubmitted = true
                    #if DEBUG
                    self.captureTrace?.nativeSubmitUptime = ProcessInfo.processInfo.systemUptime
                    self.captureTrace?.nativeSubmitHostSeconds = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                    self.captureTrace?.zeroShutterLagEnabled = self.output.isZeroShutterLagEnabled
                    self.captureTrace?.responsiveCaptureEnabled = self.output.isResponsiveCaptureEnabled
                    self.captureTrace?.fastCapturePrioritizationEnabled = self.output.isFastCapturePrioritizationEnabled
                    self.captureTrace?.requestedPhotoQualityPrioritization = photoSettings.photoQualityPrioritization == .quality ? "quality" :
                        (photoSettings.photoQualityPrioritization == .balanced ? "balanced" : "speed")
                    #endif
                    self.output.capturePhoto(with: photoSettings, delegate: delegate)
                    self.scheduleCaptureWatchdog(id: id)
                    }
                    if !submitted {
                        try? MobileCaptureStore.discardIncompleteIntent(id: id, root: self.captureRoot)
                        throw CancellationError()
                    }
                } catch {
                    self.emit(message: error.localizedDescription)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Wait for the already submitted legal target, without restarting AE/WB or
    /// requiring preview metering to converge. Diagnostics never take a photo.
    func prepareExposureForCapture(settings requested: MobileCameraSettings) async throws -> MobileCameraExposureSnapshot {
        try await prepareExposureForCapture(settings: requested, captureReservation: nil, epoch: captureSubmissionGate.current())
    }

    private func prepareExposureForCapture(settings requested: MobileCameraSettings,
                                            captureReservation: UUID?, epoch: UInt64) async throws -> MobileCameraExposureSnapshot {
        let id = UUID()
        let cancellation = MobileCameraExposureCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    do {
                        if cancellation.isCancelled || !captureSubmissionGate.isCurrent(epoch) { throw CancellationError() }
                        guard active, session.isRunning, state == .running, captureContinuation == nil,
                              exposurePreparation == nil, capturePreparationID == captureReservation else {
                            throw MobileCameraError.notReady
                        }
                        guard requested.clamped(to: capabilities) == (desiredSettings ?? settings) else { throw MobileCameraError.settingsChanged }
                        if let preparationError { throw preparationError }
                        let startedAt = ProcessInfo.processInfo.systemUptime
                        if MobileCameraExposureTiming.shouldRetryCaptureSettings(
                            requiresResynchronization: nativeSettingsRequireResynchronization,
                            hasNativeBatch: !nativeSettingsBatches.isEmpty,
                            hasPendingBatch: pendingSettingsBatch != nil,
                            matchesDesired: requested.clamped(to: capabilities) == (desiredSettings ?? settings)) {
                            // One explicit retry of the same failed legal target.
                            // Reuse its revision/epoch; normal shutter requests
                            // never replay AE/WB, and a second failure returns.
                            let retry = MobileCameraNativeSettingsBatch(revision: desiredSettingsRevision,
                                settings: desiredSettings ?? settings, requested: requested, submittedAt: startedAt,
                                deviceID: input?.device.uniqueID ?? "", legacyReplay: false)
                            pendingSettingsBatch = retry
                            nativeSettingsWindow.enqueue(retry.revision)
                        }
                        let exposure = max(requested.shutterSeconds, CMTimeGetSeconds(input!.device.exposureDuration))
                        let preparation = MobileCameraExposurePreparation(id: id, revision: desiredSettingsRevision, epoch: epoch,
                            startedAt: startedAt, deadline: startedAt + MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: exposure),
                            continuation: continuation)
                        exposurePreparation = preparation
                        emit()
                        launchPendingSettings()
                        completeExposurePreparationIfReady()
                        scheduleExposureTimeout(id: id)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { [weak self] in
            cancellation.cancel()
            self?.queue.async { [weak self] in
                guard let self, self.exposurePreparation?.id == id else { return }
                self.cancelExposureWait(error: CancellationError())
                self.emit()
            }
        }
    }

    /// Invalidates only pre-submission work. A native photo that was already
    /// submitted must still be staged and delivered as an immutable DNG.
    func cancelExposurePreparation() {
        captureSubmissionGate.invalidate()
        queue.async { [self] in
            capturePreparationID = nil
            cancelExposureWait(error: CancellationError())
            try? resumeHybridPreviewAfterCancellation()
            emit()
        }
    }

    private func cancelExposurePreparation(id: UUID) {
        queue.async { [self] in
            guard capturePreparationID == id else { return }
            capturePreparationID = nil
            cancelExposureWait(error: CancellationError())
            try? resumeHybridPreviewAfterCancellation()
            emit()
        }
    }

    private func cancelExposureWait(error: Error) {
        if let waiter = captureResourceWaiterID {
            captureResourceWaiterID = nil
            preparationWaiters.removeValue(forKey: waiter)?.resume(throwing: error)
        }
        guard let preparation = exposurePreparation else { return }
        exposurePreparation = nil
        preparation.continuation.resume(throwing: error)
    }

    private func scheduleExposureTimeout(id: UUID) {
        guard let preparation = exposurePreparation, preparation.id == id else { return }
        let remaining = max(0, preparation.deadline - ProcessInfo.processInfo.systemUptime)
        queue.asyncAfter(deadline: .now() + remaining) { [self] in
            guard let current = exposurePreparation, current.id == id else { return }
            if ProcessInfo.processInfo.systemUptime < current.deadline {
                scheduleExposureTimeout(id: id)
                return
            }
            cancelExposureWait(error: MobileCameraError.captureFailed("最新相机参数未能及时生效，请重试。"))
            emit(message: "最新相机参数未能及时生效，请重试。")
        }
    }

    private func completeExposurePreparationIfReady() {
        guard let preparation = exposurePreparation else { return }
        guard active, state == .running, captureSubmissionGate.isCurrent(preparation.epoch),
              preparation.revision == desiredSettingsRevision else { cancelExposureWait(error: CancellationError()); return }
        let snapshot = makeExposureSnapshot()
        if appliedSettingsRevision == desiredSettingsRevision, !snapshot.pendingSetter, isPreparingCaptureResources {
            preparation.deadline = max(preparation.deadline, preparation.startedAt + 8)
        }
        guard snapshot.isReadyForCapture else { return }
        if capturePreparationID != nil, hybridPreviewShutterSeconds != nil, currentHybridStillTarget == nil {
            do { try freezeHybridStillExposure() }
            catch { cancelExposureWait(error: error); emit(message: error.localizedDescription) }
            return
        }
        #if DEBUG
        if capturePreparationID != nil {
            captureTrace?.parametersReadyUptime = ProcessInfo.processInfo.systemUptime
            captureTrace?.requestedSettingsRevision = desiredSettingsRevision
            captureTrace?.settingsSyncDeviceSeconds = settingsSyncDeviceSeconds
            captureTrace?.settingsSyncSessionSeconds = settingsSyncSessionSeconds
            captureTrace?.settingsSyncHostSeconds = settingsSyncHostTime.map(CMTimeGetSeconds)
            captureTrace?.settingsSyncFutureSeconds = settingsSyncFutureSeconds
            captureTrace?.directSettingsFenceSessionSeconds = directSettingsFenceSessionSeconds
            captureTrace?.directSettingsFenceHostSeconds = directSettingsFenceHostTime.map(CMTimeGetSeconds)
            captureTrace?.deliveredFrameSessionSeconds = deliveredFrameSessionTime.map(CMTimeGetSeconds)
            captureTrace?.deliveredFrameHostSeconds = deliveredFrameHostTime.map(CMTimeGetSeconds)
            captureTrace?.deliveredFrameWidth = deliveredFrameWidth
            captureTrace?.deliveredFrameHeight = deliveredFrameHeight
            captureTrace?.deliveredFrameCount = deliveredFrameCount
            captureTrace?.frameDeliveryGeneration = frameDeliveryGeneration
            captureTrace?.previewSizedFrameOutput = frameOutput.deliversPreviewSizedOutputBuffers
            captureTrace?.deliveredFrameGateEnabled = usesDeliveredFrameGate
            captureTrace?.exposureSetter = lastExposureSetter
        }
        #endif
        exposurePreparation = nil
        preparation.continuation.resume(returning: snapshot)
        emit()
    }

    func exposureSnapshot() async -> MobileCameraExposureSnapshot {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: makeExposureSnapshot()) }
        }
    }

    #if DEBUG
    func lastCaptureTrace() async -> MobileCameraCaptureTrace? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: captureTrace) }
        }
    }
    #endif

    func confirmCapture(_ capture: MobileStagedCapture) async throws -> MobileStagedCapture {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try MobileCaptureStore.confirmReview(capture, root: captureRoot)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func discardCapture(_ capture: MobileStagedCapture) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do { try MobileCaptureStore.discardReview(capture, root: captureRoot); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func configure(preferredPosition: MobileCameraPosition,
                           preferredLensID: String?, preferredZoomID: String?,
                           requestedRAWFormat: MobileCameraRAWFormat) throws {
        discoverDevices()
        calibrateDisplayZoom()
        position = preferredPosition
        applyDevices(for: preferredPosition)
        guard let selected = selectedDevice(preferredLensID: preferredLensID) else {
            // Do not silently open the rear camera when the requested logical
            // front has no physical device; that would mislabel the route.
            throw MobileCameraError.noCamera
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if !session.outputs.contains(where: { $0 === output }) {
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                throw MobileCameraError.setupFailed
            }
            session.addOutput(output)
        }
        if usesDeliveredFrameGate, !session.outputs.contains(where: { $0 === frameOutput }) {
            frameOutput.alwaysDiscardsLateVideoFrames = true
            frameOutput.automaticallyConfiguresOutputBufferDimensions = false
            frameOutput.deliversPreviewSizedOutputBuffers = true
            frameOutput.videoSettings = [:]
            guard session.canAddOutput(frameOutput) else {
                session.commitConfiguration()
                throw MobileCameraError.setupFailed
            }
            session.addOutput(frameOutput)
        }
        // Prepare high-quality output capability; each Bayer request still uses
        // .speed, which the RAW contract requires. ProRAW may request .quality.
        output.maxPhotoQualityPrioritization = .quality
        if output.isAppleProRAWSupported { output.isAppleProRAWEnabled = false }
        session.commitConfiguration()
        try replaceInput(with: selected, position: preferredPosition)
        lensIDByPosition[preferredPosition] = input?.device.uniqueID
        let startupFormat: MobileCameraRAWFormat = captureRoute.isRAW
            ? (capabilities.rawFormats.contains(requestedRAWFormat) ? requestedRAWFormat
                : (capabilities.rawFormats.first ?? .bayer))
            : .bayer
        if let preferredZoomID, let option = zoomOptions(for: startupFormat).first(where: {
            $0.id == preferredZoomID && $0.lensID == input?.device.uniqueID
        }) {
            selectedZoomID = preferredZoomID
            retainedZoomOption = option
            zoomIDByPosition[preferredPosition] = preferredZoomID
            retainedZoomByPosition[preferredPosition] = option
        }
        if observations.isEmpty { installNotifications() }
    }

    /// Adds the optional live-histogram output once. A failure only disables
    /// the guide; it never prevents the photo session from opening. The Photo
    /// preset treats this output as a preview proxy, so it never requests a
    /// full-resolution video stream. Apple documents the combination as
    /// supported, but RAW/ProRAW coexistence and resolution still need device
    /// evidence; the output is attached only while this opt-in guide is on.
    ///
    /// Format selection is deliberately split from the attachment: the output's
    /// supported pixel formats describe the source connection, which is only
    /// dependable after the configuration containing the new output commits.
    private func configureHistogramOutput() {
        guard histogramEnabled else { return }
        guard !histogramOutputAdded else { return }
        guard session.canAddOutput(histogramOutput) else {
            histogramAvailable = false
            return
        }
        session.addOutput(histogramOutput)
        histogramOutputAdded = true
        histogramSettingsConfigured = false
        histogramOutput.alwaysDiscardsLateVideoFrames = true
    }

    /// Attaches the guide output on demand while a session is already running.
    /// The view calls this only when the user turns the histogram on; a session
    /// that never enables the guide never receives the extra output.
    private func installHistogramOutputIfNeeded() {
        guard histogramEnabled, !histogramOutputAdded, active, session.isRunning else { return }
        session.beginConfiguration()
        configureHistogramOutput()
        session.commitConfiguration()
        finalizeHistogramOutput()
        if active { emit() }
    }

    /// Removes the optional output so the RAW session returns to its original
    /// configuration as soon as the guide is switched off.
    private func removeHistogramOutputIfNeeded() {
        guard histogramOutputAdded else { return }
        session.beginConfiguration()
        session.removeOutput(histogramOutput)
        session.commitConfiguration()
        histogramOutput.setSampleBufferDelegate(nil, queue: nil)
        histogramOutputAdded = false
        histogramSettingsConfigured = false
        histogramAvailable = true
        if active { emit() }
    }

    /// Runs after the configuration that attached the output has committed.
    /// Re-check the formats on every lens/route swap and remove the optional
    /// output rather than letting an unsupported format reach the delegate.
    private func finalizeHistogramOutput() {
        guard histogramOutputAdded else { return }
        let formats = histogramOutput.availableVideoPixelFormatTypes
        guard formats.contains(kCVPixelFormatType_32BGRA) else {
            session.beginConfiguration()
            session.removeOutput(histogramOutput)
            session.commitConfiguration()
            histogramOutput.setSampleBufferDelegate(nil, queue: nil)
            histogramOutputAdded = false
            histogramSettingsConfigured = false
            histogramAvailable = false
            return
        }
        if !histogramSettingsConfigured {
            session.beginConfiguration()
            histogramOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            session.commitConfiguration()
            histogramOutput.setSampleBufferDelegate(histogramDelegate, queue: histogramQueue)
            histogramSettingsConfigured = true
        }
        histogramAvailable = true
        applyHistogramConnectionState()
    }

    /// Called after a session is known to be running. It retries the opt-in
    /// output (an interruption or a capture may have ended after the switch was
    /// turned on) and reapplies the connection state.
    private func prepareHistogramForRunningSession() {
        guard session.isRunning else { return }
        if histogramEnabled, !histogramOutputAdded {
            session.beginConfiguration()
            configureHistogramOutput()
            session.commitConfiguration()
            finalizeHistogramOutput()
        }
        applyHistogramConnectionState()
    }

    private func applyHistogramConnectionState() {
        guard let connection = histogramOutput.connection(with: .video) else { return }
        let enabled = histogramEnabled && histogramAvailable
        if connection.isEnabled != enabled { connection.isEnabled = enabled }
    }

    private func discoverDevices() {
        // Discovery is physical, not logical: the rear group keeps its existing
        // lens order and the front group is independent of the Duo's hinge.
        var back = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back).devices
        var front = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInTrueDepthCamera, .builtInUltraWideCamera],
            mediaType: .video, position: .front).devices
        // Some SDKs return a camera through more than one type. Unique IDs are
        // authoritative for "one physical device".
        var seen = Set<String>()
        back = back.filter { seen.insert($0.uniqueID).inserted }
        seen.removeAll()
        front = front.filter { seen.insert($0.uniqueID).inserted }
        backDevices = back.sorted { lensOrder($0) < lensOrder($1) || (lensOrder($0) == lensOrder($1) && $0.uniqueID < $1.uniqueID) }
        frontDevices = front.sorted { frontOrder($0) < frontOrder($1) || (frontOrder($0) == frontOrder($1) && $0.uniqueID < $1.uniqueID) }
    }

    private func applyDevices(for position: MobileCameraPosition) {
        devices = position == .rear ? backDevices : frontDevices
    }

    private func selectedDevice(preferredLensID: String?) -> AVCaptureDevice? {
        let remembered = lensIDByPosition[position]
        return devices.first { $0.uniqueID == preferredLensID }
            ?? devices.first { $0.uniqueID == remembered }
            ?? devices.first
    }

    private func frontOrder(_ device: AVCaptureDevice) -> Int {
        // Apple's Center Stage front-camera guidance prefers the ultra-wide
        // front, then the wide front, then TrueDepth. The same order is used
        // for the Duo's logical front and its zoom baseline.
        switch device.deviceType {
        case .builtInUltraWideCamera: 0
        case .builtInWideAngleCamera: 1
        case .builtInTrueDepthCamera: 2
        default: 3
        }
    }

    private func calibrateDisplayZoom() {
        let virtual = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera],
            mediaType: .video, position: .back).devices.max { $0.constituentDevices.count < $1.constituentDevices.count }
        if let virtual {
            let factors = [1.0] + virtual.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            let constituents = virtual.constituentDevices
            if factors.count == constituents.count {
                let multiplier: Double?
                if #available(iOS 18.0, *) { multiplier = Double(virtual.displayVideoZoomFactorMultiplier) }
                else { multiplier = nil }
                let calibrated = MobileCameraZoom.calibratedDisplayFactors(nativeFactors: factors,
                    wideIndex: constituents.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }), displayMultiplier: multiplier)
                for (device, factor) in zip(constituents, calibrated) { displayZoomCalibration[device.uniqueID] = factor }
            }
        }
        let wide = backDevices.first { $0.deviceType == .builtInWideAngleCamera }
        let wideFOV = Double(wide?.activeFormat.videoFieldOfView ?? 60) * .pi / 360
        for device in backDevices where displayZoomCalibration[device.uniqueID] == nil {
            let field = Double(device.activeFormat.videoFieldOfView) * .pi / 360
            displayZoomCalibration[device.uniqueID] = device.deviceType == .builtInWideAngleCamera ? 1 : tan(wideFOV) / tan(field)
        }
        // Front hardware may expose more than one physical camera. Calibrate it
        // against its own wide-angle baseline rather than the rear field of view.
        if let frontBaseline = frontDevices.first {
            let frontBaselineFOV = Double(frontBaseline.activeFormat.videoFieldOfView) * .pi / 360
            for device in frontDevices where displayZoomCalibration[device.uniqueID] == nil {
                let field = Double(device.activeFormat.videoFieldOfView) * .pi / 360
                displayZoomCalibration[device.uniqueID] =
                    device.uniqueID == frontBaseline.uniqueID ? 1 : tan(frontBaselineFOV) / tan(field)
            }
        }
    }

    private func zoomOptions(for format: MobileCameraRAWFormat) -> [MobileCameraZoomOption] {
        var options = MobileCameraZoom.options(devices: devices.map { device in
            MobileCameraZoomDevice(id: device.uniqueID, displayFactor: displayZoomCalibration[device.uniqueID] ?? 1,
                isMain: position == .rear && device.deviceType == .builtInWideAngleCamera,
                secondaryNativeFactors: device.activeFormat.secondaryNativeResolutionZoomFactors.map { Double($0) },
                canUseNativeZoom: device.uniqueID == input?.device.uniqueID && capabilities.rawFormats.contains(.appleProRAW))
        }, format: format)
        // A .photo format change can remove a secondary native sampling mode.
        // Preserve an explicitly selected field of view as a framing crop,
        // rather than silently returning to the physical lens's full view.
        if let retained = retainedZoomOption, MobileCameraZoom.shouldOffer(displayFactor: retained.displayFactor, isPhysicalBase: false),
           !options.contains(where: { $0.id == retained.id }),
           devices.contains(where: { $0.uniqueID == retained.lensID }),
           let base = displayZoomCalibration[retained.lensID], base > 0 {
            let framing = retained.displayFactor / base
            if framing >= 1, framing <= 16 {
                options.append(.init(id: retained.id, displayFactor: retained.displayFactor, lensID: retained.lensID,
                    framingZoomFactor: framing, nativeZoomFactor: 1, detail: "非破坏裁切取景；DNG 保留完整原始像素。"))
            }
        }
        return options.sorted { $0.displayFactor < $1.displayFactor }
    }

    private func applyZoom(_ device: AVCaptureDevice, format: MobileCameraRAWFormat, forceNative: Bool = false) throws {
        let options = zoomOptions(for: format)
        let selected = options.first { $0.id == selectedZoomID && $0.lensID == device.uniqueID }
            ?? options.first { $0.lensID == device.uniqueID && $0.nativeZoomFactor == 1 && $0.framingZoomFactor == 1 }
        guard let selected else { throw MobileCameraError.rawUnavailable }
        let native = format == .bayer ? 1 : selected.nativeZoomFactor
        guard native >= Double(device.minAvailableVideoZoomFactor), native <= Double(device.maxAvailableVideoZoomFactor) else {
            throw MobileCameraError.unsupportedMode("当前拍摄配置不支持此原生倍率，未改变取景。")
        }
        if forceNative || abs(Double(device.videoZoomFactor) - native) > 0.0001 {
            setterCounts.zoom += 1
            device.videoZoomFactor = CGFloat(native)
        }
        selectedZoomID = selected.id
        framingZoomFactor = selected.framingZoomFactor
        histogramDelegate.setCropFraction(1 / max(1, selected.framingZoomFactor))
    }

    private func replaceInput(with device: AVCaptureDevice, position newPosition: MobileCameraPosition) throws {
        position = newPosition
        applyDevices(for: newPosition)
        resetFrameDelivery()
        failNativeSettings(CancellationError(), publishError: false)
        desiredSettings = nil
        latestNativeReceipt = nil
        cancelExposureWait(error: CancellationError())
        capturePreparationID = nil
        meterObservationGeneration &+= 1
        meterObservation = nil
        retirePriorityMeterCommand()
        resetSettingsClock()
        invalidateCaptureResources(clearPrepared: true, error: MobileCameraError.settingsChanged)
        let replacement = try AVCaptureDeviceInput(device: device)
        let old = input
        session.beginConfiguration()
        if let old { session.removeInput(old) }
        guard session.canAddInput(replacement) else {
            if let old, session.canAddInput(old) { session.addInput(old) }
            session.commitConfiguration()
            throw MobileCameraError.setupFailed
        }
        session.addInput(replacement)
        input = replacement
        // Keep .photo: manually assigning activeFormat changes the session to
        // .inputPriority and removes the platform's 24/48MP photo path.
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        if output.isZeroShutterLagSupported { output.isZeroShutterLagEnabled = false }
        session.commitConfiguration()
        // Startup deliberately disables ProRAW while probing. Enable every
        // supported RAW format before asking what this physical camera can
        // actually deliver; otherwise a ProRAW-only camera looks JPEG-only.
        let jpegBeforeRAWProbe = discoveredJPEGAvailable()
        session.beginConfiguration()
        output.isAppleProRAWEnabled = output.isAppleProRAWSupported
        session.commitConfiguration()
        let rawFormats = discoveredRAWFormats()
        // Enabling ProRAW must not hide a real JPEG codec. Keep the codec that
        // was advertised before the probe as well as after it.
        let jpegAvailable = jpegBeforeRAWProbe || discoveredJPEGAvailable()
        var route = routePolicy.route(position: newPosition, availableRAWFormats: rawFormats,
                                      jpegAvailable: jpegAvailable)
        if route == nil, newPosition == .front, output.isAppleProRAWEnabled {
            // A ProRAW probe may temporarily replace the processed pipeline.
            // Ask once with ProRAW disabled before declaring JPEG unavailable.
            session.beginConfiguration()
            output.isAppleProRAWEnabled = false
            session.commitConfiguration()
            if discoveredJPEGAvailable() {
                route = MobileCameraCaptureRoute(position: .front, sourceFormat: .jpeg)
            }
        }
        guard let route else {
            let frontNeedsJPEG = newPosition == .front && (routePolicy.frontSource == .jpeg || rawFormats.isEmpty)
            throw frontNeedsJPEG ? MobileCameraError.jpegUnavailable : MobileCameraError.rawUnavailable
        }
        captureRoute = route
        // Final pipeline configuration: a forced JPEG front must not leave the
        // ProRAW path enabled, while a RAW route keeps supported ProRAW on.
        session.beginConfiguration()
        output.isAppleProRAWEnabled = route.isRAW && output.isAppleProRAWSupported
        if let dimensions = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) { output.maxPhotoDimensions = dimensions }
        session.commitConfiguration()
        // ProRAW/format configuration can rebuild the photo pipeline. Establish
        // the manual-capture buffering policy after that final configuration.
        session.beginConfiguration()
        if output.isFastCapturePrioritizationEnabled { output.isFastCapturePrioritizationEnabled = false }
        if output.isResponsiveCaptureEnabled { output.isResponsiveCaptureEnabled = false }
        if output.isZeroShutterLagEnabled { output.isZeroShutterLagEnabled = false }
        // The live-histogram output is configured only after a real input is
        // attached: its supported pixel formats are derived from the active
        // format, which is unknown before the input exists.
        configureHistogramOutput()
        session.commitConfiguration()
        finalizeHistogramOutput()
        // Re-query after the final pipeline change so the advertised RAW list
        // reflects the configuration that capture will actually use.
        let finalRawFormats = discoveredRAWFormats()
        let baseline = CMTimeGetSeconds(device.activeVideoMaxFrameDuration)
        preferredFrameDuration = baseline.isFinite && baseline > 0 ? baseline : 1.0 / 30
        meterSampleGate.reset()
        nativeExposureCommands.removeAll()
        unbatchedCommandDomains.removeAll()
        nativeCommandBatchOwners.removeAll()
        lastNumericShutterCommand = nil; lastNumericISOCommand = nil; lastNumericApertureCommand = nil
        hybridPreviewShutterSeconds = nil; hybridStillTarget = nil
        lastExposureSampleAt = nil
        let observationGeneration = meterObservationGeneration
        meterObservation = device.observe(\.exposureTargetOffset, options: [.new]) { [weak self] _, _ in
            self?.queue.async { [weak self] in
                guard let self, self.meterObservationGeneration == observationGeneration,
                      self.input?.device.uniqueID == device.uniqueID else { return }
                self.observeExposure()
            }
        }
        actualRAWDimensions = nil
        capabilities = readCapabilities(device, route: route, availableRAWFormats: finalRawFormats)
        bindFrameTimestampDelegate()
        applyHistogramConnectionState()
    }

    private func discoveredRAWFormats() -> [MobileCameraRAWFormat] {
        guard output.availableRawPhotoFileTypes.contains(.dng) else { return [] }
        var result: [MobileCameraRAWFormat] = []
        if rawPixelFormat(.bayer) != nil { result.append(.bayer) }
        if rawPixelFormat(.appleProRAW) != nil { result.append(.appleProRAW) }
        return result
    }

    private func discoveredJPEGAvailable() -> Bool {
        // JPEG must be a real output codec. A BGRA pixel format or a filename
        // type alone does not establish that AVCapturePhotoOutput can encode JPEG.
        output.availablePhotoCodecTypes.contains(.jpeg)
    }

    private func settingsAdjustedForRoute(_ requested: MobileCameraSettings) -> MobileCameraSettings {
        var value = requested.clamped(to: capabilities)
        if captureRoute.isRAW {
            if !capabilities.rawFormats.contains(value.rawFormat) {
                value.rawFormat = capabilities.rawFormats.first ?? .bayer
            }
            let dimensions = capabilities.rawFormatDimensions[value.rawFormat] ?? []
            value.photoDimensionsID = MobileCameraCaptureSelection.dimensionsID(
                currentID: value.photoDimensionsID, supported: dimensions, rememberedID: nil)
        } else {
            let dimensions = capabilities.jpegDimensions
            value.photoDimensionsID = MobileCameraCaptureSelection.dimensionsID(
                currentID: value.photoDimensionsID, supported: dimensions, rememberedID: nil)
        }
        return value
    }

    private func resetFrameDelivery() {
        frameDeliveryState.reset()
        deliveredFrameSessionTime = nil
        deliveredFrameHostTime = nil
        deliveredFrameWidth = nil; deliveredFrameHeight = nil
    }

    private func bindFrameTimestampDelegate() {
        guard usesDeliveredFrameGate else { return }
        let generation = frameDeliveryGeneration
        let deviceID = input?.device.uniqueID
        let delegate = MobileCameraFrameTimestampDelegate { [weak self] timestamp, width, height in
            self?.queue.async { [weak self] in
                guard let self, self.active, self.session.isRunning,
                      self.frameDeliveryGeneration == generation, self.input?.device.uniqueID == deviceID,
                      timestamp.isValid, CMTimeGetSeconds(timestamp).isFinite else { return }
                guard self.frameDeliveryState.observe(seconds: CMTimeGetSeconds(timestamp), generation: generation) else { return }
                self.deliveredFrameSessionTime = timestamp
                self.deliveredFrameWidth = width; self.deliveredFrameHeight = height
                if let clock = self.session.synchronizationClock {
                    let host = CMSyncConvertTime(timestamp, from: clock, to: CMClockGetHostTimeClock())
                    if host.isValid, CMTimeGetSeconds(host).isFinite { self.deliveredFrameHostTime = host }
                }
                self.completeExposurePreparationIfReady()
                self.completeStartupIfReady()
            }
        }
        frameDelegate = delegate
        frameOutput.setSampleBufferDelegate(delegate, queue: frameQueue)
    }

    private func readCapabilities(_ device: AVCaptureDevice, route: MobileCameraCaptureRoute,
                                  availableRAWFormats: [MobileCameraRAWFormat]) -> MobileCameraCapabilities {
        let format = device.activeFormat
        var result = MobileCameraCapabilities()
        result.rawPixelFormats = output.availableRawPhotoPixelFormatTypes.filter(AVCapturePhotoOutput.isBayerRAWPixelFormat)
        result.rawFileTypes = output.availableRawPhotoFileTypes.map(\.rawValue)
        result.supportsJPEG = discoveredJPEGAvailable()
        let advertised = MobileCameraPhotoDimensions.ordered(format.supportedMaxPhotoDimensions.map {
            MobileCameraPhotoDimensions(width: Int($0.width), height: Int($0.height))
        })
        result.jpegDimensions = advertised
        if route.isRAW {
            result.rawFormats = availableRAWFormats
            result.supportsRAW = !result.rawFormats.isEmpty
            // Bayer is an unprocessed sensor buffer. The platform's larger processed
            // photo ceilings do not establish additional Bayer sensor resolutions.
            if result.rawFormats.contains(.bayer), let native = advertised.last {
                result.rawFormatDimensions[.bayer] = [native]
            }
            if result.rawFormats.contains(.appleProRAW) {
                // 5712x4284 (24MP) is only serviced through deferred processed-photo
                // delivery; RAW cannot use deferred processing.
                result.rawFormatDimensions[.appleProRAW] = advertised.filter {
                    Set([$0.width, $0.height]) != Set([5_712, 4_284])
                }
            }
            result.photoDimensions = result.rawFormatDimensions[settings.rawFormat] ?? []
            result.resolutionNotice = settings.rawFormat == .bayer
                ? "标准 RAW 保留系统提供的原始传感器数据；更高像素可选 Apple ProRAW（如支持）。"
                : "所选尺寸为请求上限；实际 RAW 尺寸以拍摄结果为准。手动拍摄优先保持参数，不保证返回最高像素。"
        } else {
            // A JPEG route deliberately advertises no RAW formats. The UI must
            // not offer RAW-specific controls or imply the JPEG is a RAW file.
            result.supportsRAW = false
            result.rawFormats = []
            result.rawFormatDimensions = [:]
            result.photoDimensions = advertised
            result.resolutionNotice = "前置相机使用 JPEG 原片；不会将 JPEG 标记为 RAW。"
        }
        result.supportsCustomExposure = device.isExposureModeSupported(.custom)
        result.shutterRange = max(0.000001, CMTimeGetSeconds(format.minExposureDuration))...max(0.000001, CMTimeGetSeconds(format.maxExposureDuration))
        result.isoRange = format.minISO...format.maxISO
        result.exposureBiasRange = device.minExposureTargetBias...device.maxExposureTargetBias
        result.manualWhiteBalance = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        result.flashAvailable = device.isFlashAvailable
        result.apertureStops = [device.lensAperture]
        result.apertureRange = device.lensAperture...device.lensAperture
        result.supportedFlashModes = [.off]
        if device.hasFlash {
            if output.supportedFlashModes.contains(.auto) { result.supportedFlashModes.append(.auto) }
            if output.supportedFlashModes.contains(.on) { result.supportedFlashModes.append(.on) }
        }
        if #available(iOS 27.0, *) {
            result.variableAperture = format.maxLensAperture > format.minLensAperture + 0.01
            result.apertureRange = format.minLensAperture...format.maxLensAperture
            if result.variableAperture {
                let stops = format.recommendedLensApertureStops
                result.apertureStops = stops.isEmpty ? [format.minLensAperture, format.maxLensAperture] : stops
            }
            result.nativeShutterPriority = format.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.currentLensAperture,
                duration: MobileCameraExposure.clamp(1.0 / 125, to: result.shutterRange).asCameraTime,
                iso: AVCaptureDevice.autoISO)
            result.nativeAperturePriority = result.variableAperture && format.supportsExposureModeCustom(
                lensAperture: MobileCameraExposure.apertureCapabilityProbe(readback: device.lensAperture, range: result.apertureRange),
                duration: AVCaptureDevice.autoExposureDuration,
                iso: AVCaptureDevice.autoISO)
            if result.variableAperture, !result.nativeAperturePriority {
                result.nativeAperturePriority = format.supportsExposureModeCustom(
                    lensAperture: MobileCameraExposure.apertureCapabilityProbe(readback: device.lensAperture, range: result.apertureRange),
                    duration: AVCaptureDevice.autoExposureDuration,
                    iso: MobileCameraExposure.clamp(settings.iso, to: result.isoRange))
            }
        }
        result.exposureSupport = exposureSupport(device, settings: settings.clamped(to: result), capabilities: result)
        return result
    }

    private func exposureSupport(_ device: AVCaptureDevice, settings value: MobileCameraSettings,
                                 capabilities c: MobileCameraCapabilities) -> MobileCameraExposureSupport {
        var support = MobileCameraExposureSupport()
        guard c.supportsCustomExposure else { return support }
        if #available(iOS 27.0, *) {
            let format = device.activeFormat
            let aperture = MobileCameraExposure.clamp(value.aperture, to: c.apertureRange)
            let duration = MobileCameraExposure.clamp(value.shutterSeconds, to: c.shutterRange).asCameraTime
            let iso = MobileCameraExposure.clamp(value.iso, to: c.isoRange)
            support.manual = format.supportsExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso)
            support.aperturePriorityAutoISO = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: aperture, duration: AVCaptureDevice.autoExposureDuration, iso: AVCaptureDevice.autoISO)
            support.aperturePriorityFixedISONative = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: aperture, duration: AVCaptureDevice.autoExposureDuration, iso: iso)
            support.aperturePriorityMeteredShutter = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: aperture, duration: AVCaptureDevice.currentExposureDuration, iso: iso)
            support.aperturePriorityFixedISO = support.aperturePriorityFixedISONative || support.aperturePriorityMeteredShutter
            support.shutterPriorityAutoApertureAutoISO = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.autoLensAperture, duration: duration, iso: AVCaptureDevice.autoISO)
            support.shutterPriorityAutoApertureFixedISONative = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.autoLensAperture, duration: duration, iso: iso)
            support.shutterPriorityMeteredAperture = c.variableAperture && format.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.currentLensAperture, duration: duration, iso: iso)
            support.shutterPriorityAutoApertureFixedISO = support.shutterPriorityAutoApertureFixedISONative || support.shutterPriorityMeteredAperture
            support.shutterPriorityFixedApertureAutoISO = support.manual || format.supportsExposureModeCustom(
                lensAperture: aperture, duration: duration, iso: AVCaptureDevice.autoISO)
        } else {
            support.manual = true
            support.shutterPriorityFixedApertureAutoISO = true
        }
        return support
    }

    private func apply(_ requested: MobileCameraSettings, synchronization: DispatchGroup? = nil,
                       forceNative: Bool = false, legacyReplay: Bool = false, revision: UInt64? = nil) throws {
        guard let device = input?.device else { throw MobileCameraError.notReady }
        let accepted = requested.clamped(to: capabilities)
        if accepted != settings, revision == nil {
            captureSubmissionGate.invalidate()
            cancelExposureWait(error: CancellationError())
            capturePreparationID = nil
        }
        guard capabilities.rawFormats.isEmpty || capabilities.rawFormats.contains(accepted.rawFormat) else {
            throw MobileCameraError.unsupportedMode("当前镜头不支持所选 RAW 格式，请重新选择。")
        }
        let resumeHybridPreview = hybridStillTarget != nil && accepted != settings
        let changes = MobileCameraSettingsChangePlan(previous: settings, next: accepted, forceNative: forceNative || resumeHybridPreview)
        if forceNative || accepted != settings {
            hybridStillTarget = nil
            if changes.applyExposure { hybridPreviewShutterSeconds = nil }
        }
        if changes.applyExposure { capabilities.exposureSupport = exposureSupport(device, settings: accepted, capabilities: capabilities) }
        if let reason = MobileCameraExposurePolicy(settings: accepted, capabilities: capabilities).validationError {
            throw MobileCameraError.unsupportedMode(reason)
        }
        if accepted.mode != settings.mode || accepted.iso != settings.iso || accepted.aperture != settings.aperture ||
           accepted.shutterSeconds != settings.shutterSeconds || accepted.automaticISO != settings.automaticISO ||
           accepted.automaticAperture != settings.automaticAperture || accepted.exposureBias != settings.exposureBias {
            retirePriorityMeterCommand()
            meteredShutterSeconds = nil; meteredLensAperture = nil; meteredISO = nil
        }
        if accepted.mode != settings.mode { focusExposureLocked = false }
        let policy = MobileCameraExposurePolicy(settings: accepted, capabilities: capabilities)
        let bias: Float = policy.canAdjustExposureBias ? accepted.exposureBias : 0
        let zoomTarget = zoomOptions(for: accepted.rawFormat).first { $0.id == selectedZoomID && $0.lensID == device.uniqueID }
        let zoomChanges = legacyReplay || (zoomTarget.map { abs($0.nativeZoomFactor - Double(device.videoZoomFactor)) > 0.0001 } ?? true)
        let needsLock = changes.applyExposure || changes.applyWhiteBalance || zoomChanges || abs(device.exposureTargetBias - bias) > 0.0001
        if needsLock { try device.lockForConfiguration(); setterCounts.configurationLocks += 1 }
        defer { if needsLock { device.unlockForConfiguration() } }
        try applyZoom(device, format: accepted.rawFormat, forceNative: legacyReplay)
        if changes.applyExposure && !focusExposureLocked {
            switch accepted.mode {
            case .auto:
                guard device.isExposureModeSupported(.continuousAutoExposure) else { throw MobileCameraError.setupFailed }
                retireUnbatchedCommands(in: .exposure)
                setterCounts.exposure += 1
                device.exposureMode = .continuousAutoExposure
                lastExposureSetter = "continuous-auto"
                recordDirectSettingsFence()
                meterSampleGate.acknowledge(at: ProcessInfo.processInfo.systemUptime)
            case .manual:
                if #available(iOS 27.0, *) {
                    try applyNative(device, aperture: accepted.aperture, duration: accepted.shutterSeconds.asCameraTime, iso: accepted.iso, synchronization: synchronization)
                } else {
                    setLegacyExposure(device, duration: accepted.shutterSeconds.asCameraTime, iso: accepted.iso, synchronization: synchronization)
                }
            case .aperturePriority:
                if #available(iOS 27.0, *) {
                    if accepted.automaticISO || capabilities.exposureSupport.aperturePriorityFixedISONative {
                        try applyNative(device, aperture: accepted.aperture, duration: AVCaptureDevice.autoExposureDuration,
                                        iso: accepted.automaticISO ? AVCaptureDevice.autoISO : accepted.iso, synchronization: synchronization)
                    } else {
                        let duration = MobileCameraExposure.clamp(meteredShutterSeconds ?? CMTimeGetSeconds(device.exposureDuration), to: capabilities.shutterRange)
                        try applyNative(device, aperture: accepted.aperture, duration: duration.asCameraTime,
                                        iso: accepted.iso, synchronization: synchronization)
                    }
                } else { throw MobileCameraError.unsupportedMode("此系统不支持可变光圈优先，请升级系统。") }
            case .shutterPriority:
                if #available(iOS 27.0, *) {
                    let lens = capabilities.variableAperture && accepted.automaticAperture ? AVCaptureDevice.autoLensAperture : accepted.aperture
                    let nativeISO = accepted.automaticISO ? AVCaptureDevice.autoISO : accepted.iso
                    let softwareLongShutter = MobileCameraExposureTiming.usesSoftwareISO(settings: accepted,
                        activeMaximum: CMTimeGetSeconds(device.activeMaxExposureDuration), baselineFrame: preferredFrameDuration)
                    let previewShutter = MobileCameraExposureTiming.hybridPreviewShutter(settings: accepted,
                        activeMaximum: CMTimeGetSeconds(device.activeMaxExposureDuration), baselineFrame: preferredFrameDuration,
                        range: capabilities.shutterRange)
                    if let previewShutter, device.activeFormat.supportsExposureModeCustom(
                        lensAperture: lens, duration: previewShutter.asCameraTime, iso: AVCaptureDevice.autoISO) {
                        // The live stream meters at a legal short integration;
                        // a still reservation converts this exposure product
                        // once to the user's unchanged long integration.
                        hybridPreviewShutterSeconds = previewShutter
                        retireUnbatchedCommands(in: .exposure)
                        try applyNative(device, aperture: lens, duration: previewShutter.asCameraTime,
                                        iso: AVCaptureDevice.autoISO, synchronization: synchronization)
                    } else if !softwareLongShutter, device.activeFormat.supportsExposureModeCustom(lensAperture: lens, duration: accepted.shutterSeconds.asCameraTime, iso: nativeISO) {
                        try applyNative(device, aperture: lens, duration: accepted.shutterSeconds.asCameraTime, iso: nativeISO, synchronization: synchronization)
                    } else if accepted.automaticISO && !accepted.automaticAperture {
                        // The fallback owns only ISO and preserves the selected shutter and aperture.
                        try applyNative(device, aperture: accepted.aperture, duration: accepted.shutterSeconds.asCameraTime,
                                        iso: MobileCameraExposure.clamp(meteredISO ?? device.iso, to: capabilities.isoRange), synchronization: synchronization)
                    } else if !accepted.automaticISO && accepted.automaticAperture && capabilities.exposureSupport.shutterPriorityMeteredAperture {
                        let aperture = MobileCameraExposure.clamp(meteredLensAperture ?? device.lensAperture, to: capabilities.apertureRange)
                        try applyNative(device, aperture: aperture, duration: accepted.shutterSeconds.asCameraTime,
                                        iso: accepted.iso, synchronization: synchronization)
                    } else { throw MobileCameraError.unsupportedMode("当前镜头不支持这组 S 档参数。") }
                } else {
                    setLegacyExposure(device, duration: accepted.shutterSeconds.asCameraTime,
                        iso: accepted.automaticISO ? (meteredISO ?? device.iso) : accepted.iso, synchronization: synchronization)
                }
            }
        }
        // M's fixed tuple uses a neutral metering target after leaving A/S.
        if abs(device.exposureTargetBias - bias) > 0.0001 {
            setterCounts.bias += 1
            synchronization?.enter()
            let command = beginExposureCommand(domain: .bias, grouped: synchronization != nil)
            let clocks = exposureClockContext()
            device.setExposureTargetBias(bias) { [weak self] syncTime in
                self?.queue.async { [weak self] in self?.finishExposureCommand(command, syncTime: syncTime, clocks: clocks) }
                synchronization?.leave()
            }
        }
        if changes.applyWhiteBalance, accepted.whiteBalanceAuto {
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                retireUnbatchedCommands(in: .whiteBalance)
                setterCounts.whiteBalance += 1
                device.whiteBalanceMode = .continuousAutoWhiteBalance
                recordDirectSettingsFence()
            }
        } else if changes.applyWhiteBalance {
            let temperature = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: accepted.whiteBalanceTemperature, tint: accepted.whiteBalanceTint)
            let maximum = device.maxWhiteBalanceGain
            guard MobileCameraWhiteBalanceGainValidation.accepts(red: 1, green: 1, blue: 1, maximum: maximum) else {
                throw MobileCameraError.unsupportedMode("相机白平衡暂时不可用，请稍后重试。")
            }
            var gains = device.deviceWhiteBalanceGains(for: temperature)
            guard gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite else {
                throw MobileCameraError.unsupportedMode("相机未返回有效白平衡增益，请稍后重试。")
            }
            let range: ClosedRange<Float> = 1...maximum
            gains.redGain = MobileCameraExposure.clamp(gains.redGain, to: range)
            gains.greenGain = MobileCameraExposure.clamp(gains.greenGain, to: range)
            gains.blueGain = MobileCameraExposure.clamp(gains.blueGain, to: range)
            synchronization?.enter()
            setterCounts.whiteBalance += 1
            let command = beginExposureCommand(domain: .whiteBalance, grouped: synchronization != nil)
            let clocks = exposureClockContext()
            device.setWhiteBalanceModeLocked(with: gains) { [weak self] syncTime in
                self?.queue.async { [weak self] in self?.finishExposureCommand(command, syncTime: syncTime, clocks: clocks) }
                synchronization?.leave()
            }
        }
        let captureConfigurationChanged = settings.rawFormat != accepted.rawFormat || settings.photoDimensionsID != accepted.photoDimensionsID ||
            photoQuality(for: settings) != photoQuality(for: accepted)
        settings = accepted
        capabilities.photoDimensions = captureRoute.isRAW
            ? (capabilities.rawFormatDimensions[settings.rawFormat] ?? [])
            : capabilities.jpegDimensions
        capabilities.resolutionNotice = captureRoute.isRAW
            ? (settings.rawFormat == .bayer
                ? "标准 RAW 保留系统提供的原始传感器数据；更高像素可选 Apple ProRAW（如支持）。"
                : "所选尺寸为请求上限；实际 RAW 尺寸以拍摄结果为准。手动拍摄优先保持参数，不保证返回最高像素。")
            : "前置相机使用 JPEG 原片；不会将 JPEG 标记为 RAW。"
        if captureConfigurationChanged { actualRAWDimensions = nil }
        if captureConfigurationChanged || preparationError != nil || desiredResourceKey == nil {
            prepareCaptureResources(immediate: legacyReplay, force: legacyReplay)
        }
        if let revision { settingsRevision = revision }
        else {
            revisionCounter &+= 1; settingsRevision = revisionCounter
            desiredSettings = settings; desiredSettingsRevision = settingsRevision
            if nativeExposureCommands.isEmpty { appliedSettingsRevision = settingsRevision }
            if forceNative { nativeSettingsRequireResynchronization = false }
        }
    }

    private func rawPixelFormat(_ kind: MobileCameraRAWFormat) -> OSType? {
        output.availableRawPhotoPixelFormatTypes.first {
            kind == .bayer ? AVCapturePhotoOutput.isBayerRAWPixelFormat($0) : AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
        }
    }

    /// The preview is an actual still proxy, not a live frame. Request the
    /// smallest native display-sized Bayer proxy once per prepared and actual
    /// settings object. JPEG and ProRAW settings are left untouched.
    private func configureNativePreview(_ settings: AVCapturePhotoSettings, rawPixelFormat: OSType) {
        guard !(settings is AVCapturePhotoBracketSettings),
              AVCapturePhotoOutput.isBayerRAWPixelFormat(rawPixelFormat),
              let previewFormat = settings.availablePreviewPhotoPixelFormatTypes.first else { return }
        settings.previewPhotoFormat = [
            kCVPixelBufferPixelFormatTypeKey as String: previewFormat,
            kCVPixelBufferWidthKey as String: 1_600,
            kCVPixelBufferHeightKey as String: 1_200
        ]
    }

    private func selectedDimensions(for settings: MobileCameraSettings) -> MobileCameraPhotoDimensions? {
        let available = captureRoute.isRAW
            ? (capabilities.rawFormatDimensions[settings.rawFormat] ?? [])
            : capabilities.jpegDimensions
        return available.first(where: { $0.id == settings.photoDimensionsID }) ?? available.first
    }

    private func prepareCaptureResources(immediate: Bool = false, force: Bool = false) {
        guard captureRoute.isRAW,
              let raw = rawPixelFormat(settings.rawFormat),
              let dimensions = selectedDimensions(for: settings) else { return }
        let key = "\(input?.device.uniqueID ?? ""):\(raw):\(dimensions.id):\(photoQuality(for: settings).rawValue)"
        if !force, preparedResourceKey == key {
            preparationGeneration &+= 1
            preparationWork?.cancel(); preparationWork = nil
            desiredResourceKey = key; isPreparingCaptureResources = false; preparationError = nil
            finishPreparationWaiters(error: nil)
            emit()
            return
        }
        if !force, desiredResourceKey == key, isPreparingCaptureResources { return }
        preparationGeneration &+= 1
        let generation = preparationGeneration
        preparationWork?.cancel()
        desiredResourceKey = key; isPreparingCaptureResources = true; preparationError = nil
        let prepared = AVCapturePhotoSettings(rawPixelFormatType: raw)
        prepared.maxPhotoDimensions = dimensions.videoDimensions
        prepared.photoQualityPrioritization = photoQuality(for: settings)
        configureNativePreview(prepared, rawPixelFormat: raw)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active, self.preparationGeneration == generation, self.desiredResourceKey == key else { return }
            self.preparationWork = nil
            self.preparedResourceKey = nil
            self.preparationCalls += 1
            let startedAt = ProcessInfo.processInfo.systemUptime
            self.output.setPreparedPhotoSettingsArray([prepared]) { [weak self] success, error in
                self?.queue.async { [weak self] in
                    guard let self, self.preparationGeneration == generation, self.desiredResourceKey == key else { return }
                    self.lastPreparationMilliseconds = (ProcessInfo.processInfo.systemUptime-startedAt)*1_000
                    self.isPreparingCaptureResources = false
                    self.preparedResourceKey = success ? key : nil
                    self.preparationError = success ? nil : (error ?? MobileCameraError.captureFailed("拍摄资源未准备完成，请重试选择格式。"))
                    self.finishPreparationWaiters(error: self.preparationError)
                    if let error = self.preparationError { self.cancelExposureWait(error: error) }
                    self.completeExposurePreparationIfReady()
                    self.emit(message: self.preparationError?.localizedDescription)
                }
            }
            self.queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.preparationGeneration == generation, self.isPreparingCaptureResources else { return }
                self.preparationGeneration &+= 1
                self.isPreparingCaptureResources = false
                let error = MobileCameraError.captureFailed("拍摄资源准备超时，请重试选择格式。")
                self.preparationError = error
                self.finishPreparationWaiters(error: error)
                self.emit(message: error.localizedDescription)
            }
        }
        preparationWork = work
        emit()
        if immediate { work.perform() }
        else { queue.async(execute: work) }
    }

    func waitForCaptureResources() async throws {
        try await waitForCaptureResources(captureReservation: nil)
    }

    private func waitForCaptureResources(captureReservation: UUID?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard self.active, self.session.isRunning else { continuation.resume(throwing: MobileCameraError.notReady); return }
                // Processed JPEG has no RAW resource tuple to prepare.
                guard self.captureRoute.isRAW else { continuation.resume(); return }
                if let captureReservation, self.capturePreparationID != captureReservation {
                    continuation.resume(throwing: CancellationError()); return
                }
                if let error = self.preparationError { continuation.resume(throwing: error); return }
                if !self.isPreparingCaptureResources { continuation.resume(); return }
                let id = UUID()
                self.preparationWaiters[id] = continuation
                if captureReservation != nil { self.captureResourceWaiterID = id }
                self.queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let waiting = self?.preparationWaiters.removeValue(forKey: id) else { return }
                    if self?.captureResourceWaiterID == id { self?.captureResourceWaiterID = nil }
                    waiting.resume(throwing: MobileCameraError.captureFailed("拍摄资源准备超时，请重新连接相机。"))
                }
            }
        }
    }

    /// One fresh resource preparation after a sticky failure. Returns false when
    /// the shot reservation is gone or nothing actually needs a retry.
    private func retryCaptureResources(captureReservation: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard active, session.isRunning, capturePreparationID == captureReservation else {
                    continuation.resume(returning: false); return
                }
                guard captureRoute.isRAW else { continuation.resume(returning: false); return }
                let needsRetry = preparationError != nil || preparedResourceKey == nil ||
                    preparedResourceKey != desiredResourceKey
                guard needsRetry else { continuation.resume(returning: false); return }
                preparationError = nil
                prepareCaptureResources(force: true)
                continuation.resume(returning: true)
            }
        }
    }

    private func finishPreparationWaiters(error: Error?) {
        let waiting = Array(preparationWaiters.values)
        preparationWaiters.removeAll()
        captureResourceWaiterID = nil
        for continuation in waiting {
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    private func invalidateCaptureResources(clearPrepared: Bool, error: Error) {
        preparationGeneration &+= 1
        preparationWork?.cancel(); preparationWork = nil
        isPreparingCaptureResources = false
        preparationError = nil
        if clearPrepared { preparedResourceKey = nil; desiredResourceKey = nil }
        finishPreparationWaiters(error: error)
    }

    func resourcePreparationMetrics() async -> (calls: Int, milliseconds: Double?, preparedCount: Int) {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: (preparationCalls, lastPreparationMilliseconds, output.preparedPhotoSettingsArray.count))
            }
        }
    }

    @available(iOS 27.0, *)
    private func applyNative(_ device: AVCaptureDevice, aperture: Float, duration: CMTime, iso: Float, synchronization: DispatchGroup? = nil) throws {
        guard device.activeFormat.supportsExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) else {
            throw MobileCameraError.unsupportedMode("当前镜头不支持这组曝光参数，请调整光圈、快门或 ISO。")
        }
        if MobileCameraExposure.usesTwoParameterSetter(aperture: aperture, currentAperture: device.lensAperture,
            variableAperture: capabilities.variableAperture, irisAutomaticallyAdjusted: device.automaticallyAdjustsLensAperture,
            durationSeconds: CMTimeGetSeconds(duration), iso: iso) {
            guard device.isExposureModeSupported(.custom), device.activeFormat.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.currentLensAperture, duration: duration, iso: iso) else {
                throw MobileCameraError.unsupportedMode("当前镜头不接受这组快门与 ISO，未将未生效的目标作为已应用。")
            }
            setLegacyExposure(device, duration: duration, iso: iso, synchronization: synchronization)
            return
        }
        synchronization?.enter()
        setterCounts.exposure += 1
        lastExposureSetter = "lens-aperture-duration-ISO"
        rememberNumericExposure(duration: duration, iso: iso, aperture: aperture)
        let command = beginExposureCommand(exposureSeconds: CMTimeGetSeconds(duration), grouped: synchronization != nil)
        let clocks = exposureClockContext()
        device.setExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) { [weak self] syncTime in
            self?.queue.async { [weak self] in self?.finishExposureCommand(command, syncTime: syncTime, clocks: clocks) }
            synchronization?.leave()
        }
    }

    private func setLegacyExposure(_ device: AVCaptureDevice, duration: CMTime, iso: Float, synchronization: DispatchGroup?) {
        synchronization?.enter()
        setterCounts.exposure += 1
        lastExposureSetter = "duration-ISO"
        rememberNumericExposure(duration: duration, iso: iso, aperture: device.lensAperture)
        let command = beginExposureCommand(exposureSeconds: CMTimeGetSeconds(duration), grouped: synchronization != nil)
        let clocks = exposureClockContext()
        device.setExposureModeCustom(duration: duration, iso: iso) { [weak self] syncTime in
            self?.queue.async { [weak self] in self?.finishExposureCommand(command, syncTime: syncTime, clocks: clocks) }
            synchronization?.leave()
        }
    }

    private func beginExposureCommand(exposureSeconds: Double = 0, domain: CommandDomain = .exposure, grouped: Bool = false) -> UUID {
        let id = UUID()
        nativeExposureCommands.insert(id)
        if let owner = issuingNativeBatchRevision { nativeCommandBatchOwners[id] = owner }
        if !grouped { unbatchedCommandDomains[id] = domain }
        queue.asyncAfter(deadline: .now() + max(8, MobileCameraExposureTiming.timeout(exposureSeconds: exposureSeconds))) { [weak self] in
            guard let self, self.nativeExposureCommands.remove(id) != nil else { return }
            self.unbatchedCommandDomains.removeValue(forKey: id)
            self.nativeCommandBatchOwners.removeValue(forKey: id)
            self.nativeSettingsRequireResynchronization = true
            self.latestNativeReceipt = nil
            self.cancelExposureWait(error: MobileCameraError.captureFailed("曝光参数未能及时生效，请重试。"))
            self.meterSampleGate.acknowledge(at: ProcessInfo.processInfo.systemUptime)
        }
        return id
    }

    private func rememberNumericExposure(duration: CMTime, iso: Float, aperture: Float) {
        let seconds = CMTimeGetSeconds(duration)
        lastNumericShutterCommand = seconds.isFinite && seconds > 0 ? seconds : nil
        lastNumericISOCommand = iso.isFinite && iso > 0 ? iso : nil
        lastNumericApertureCommand = aperture.isFinite && aperture > 0 ? aperture : nil
    }

    private func finishExposureCommand(_ id: UUID, syncTime: CMTime? = nil, clocks: MobileCameraClockContext? = nil) {
        guard nativeExposureCommands.remove(id) != nil else { return }
        unbatchedCommandDomains.removeValue(forKey: id)
        nativeCommandBatchOwners.removeValue(forKey: id)
        if let syncTime, let clocks { recordSettingsSyncTime(syncTime, clocks: clocks) }
        meterSampleGate.acknowledge(at: ProcessInfo.processInfo.systemUptime)
        if nativeExposureCommands.isEmpty, active, session.isRunning, let device = input?.device {
            try? restoreFrameDuration(device)
            if nativeSettingsBatches.isEmpty, pendingSettingsBatch == nil, settingsRevision == desiredSettingsRevision {
                appliedSettingsRevision = settingsRevision
            }
            completeExposurePreparationIfReady()
        }
    }

    private func exposureClockContext() -> MobileCameraClockContext {
        .init(deviceID: input?.device.uniqueID,
              deviceClock: input?.ports.first(where: { $0.mediaType == .video })?.clock,
              sessionClock: session.synchronizationClock)
    }

    private func recordSettingsSyncTime(_ time: CMTime, clocks: MobileCameraClockContext) {
        guard clocks.deviceID == input?.device.uniqueID, let native = clocks.deviceClock,
              time.isValid, CMTimeGetSeconds(time).isFinite else { return }
        let host = CMSyncConvertTime(time, from: native, to: CMClockGetHostTimeClock())
        guard host.isValid, CMTimeGetSeconds(host).isFinite else { return }
        if let previous = settingsSyncHostTime, CMTimeCompare(host, previous) < 0 { return }
        settingsSyncDeviceSeconds = CMTimeGetSeconds(time)
        settingsSyncSessionSeconds = clocks.sessionClock.map { CMSyncConvertTime(time, from: native, to: $0) }
            .map(CMTimeGetSeconds).flatMap { $0.isFinite ? $0 : nil }
        settingsSyncHostTime = host
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let remaining = CMTimeGetSeconds(CMTimeSubtract(host, now))
        settingsSyncFutureSeconds = remaining
        settingsFrameWaitGeneration &+= 1
        let generation = settingsFrameWaitGeneration
        if remaining > 0 {
            // This is the SDK's first-effective-frame time, not a fixed settle
            // delay. A callback can precede that time on the device clock.
            queue.asyncAfter(deadline: .now() + remaining) { [weak self] in
                guard let self, self.settingsFrameWaitGeneration == generation else { return }
                self.completeExposurePreparationIfReady()
                self.completeStartupIfReady()
                self.emit()
            }
        }
    }

    private var settingsFrameAvailable: Bool {
        if !usesDeliveredFrameGate {
            let target = [settingsSyncHostTime, directSettingsFenceHostTime].compactMap { $0 }.map(CMTimeGetSeconds).max()
            return MobileCameraExposureTiming.frameTimeAvailable(syncHostSeconds: target,
                nowHostSeconds: CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())))
        }
        let sessionTarget = [settingsSyncSessionSeconds, directSettingsFenceSessionSeconds].compactMap { $0 }.max()
        let hostTarget = [settingsSyncHostTime, directSettingsFenceHostTime].compactMap { $0 }.map(CMTimeGetSeconds).max()
        return MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: sessionTarget,
            deliveredSessionSeconds: deliveredFrameSessionTime.map(CMTimeGetSeconds)) &&
            MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: hostTarget,
                deliveredSessionSeconds: deliveredFrameHostTime.map(CMTimeGetSeconds))
    }

    /// JPEG skips RAW resource preparation. Allow one frame after the latest
    /// settings fence before submitting so the photo can still pass the timestamp check.
    private var jpegCaptureFrameFenceAvailable: Bool {
        let target = [settingsSyncHostTime, directSettingsFenceHostTime]
            .compactMap { $0 }.map(CMTimeGetSeconds).filter(\.isFinite).max()
        guard let target, preferredFrameDuration.isFinite, preferredFrameDuration > 0 else { return true }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        return now.isFinite && now >= target + preferredFrameDuration
    }

    private func recordDirectSettingsFence() {
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        directSettingsFenceHostTime = host
        directSettingsFenceSessionSeconds = session.synchronizationClock.map {
            CMTimeGetSeconds(CMSyncConvertTime(host, from: CMClockGetHostTimeClock(), to: $0))
        }.flatMap { $0.isFinite ? $0 : nil }
    }

    private func retirePriorityMeterCommand() {
        priorityMeterGeneration &+= 1
        if MobileCameraExposureTiming.retireSoftwareMeter(priorityMeterCommandID, pending: &nativeExposureCommands) {
            priorityMeterRetirements &+= 1
        }
        if let command = priorityMeterCommandID { unbatchedCommandDomains.removeValue(forKey: command) }
        priorityMeterCommandID = nil
        priorityMeterInFlight = false
    }

    private func retireUnbatchedCommands(in domain: CommandDomain) {
        let owners = Set(unbatchedCommandDomains.compactMap { $0.value == domain ? $0.key : nil })
        unbatchedCommandRetirements &+= UInt64(MobileCameraExposureTiming.retireUnbatchedCommands(owners, pending: &nativeExposureCommands))
        owners.forEach { unbatchedCommandDomains.removeValue(forKey: $0) }
    }

    private func resetSettingsClock() {
        settingsSyncDeviceSeconds = nil
        settingsSyncSessionSeconds = nil
        settingsSyncHostTime = nil
        settingsSyncFutureSeconds = nil
        directSettingsFenceSessionSeconds = nil
        directSettingsFenceHostTime = nil
        settingsFrameWaitGeneration &+= 1
    }

    private func restoreFrameDuration(_ device: AVCaptureDevice) throws {
        var automatic = false
        if #available(iOS 18.0, *) { automatic = device.isAutoVideoFrameRateEnabled }
        let supported = device.activeFormat.videoSupportedFrameRateRanges.map {
            CMTimeGetSeconds($0.minFrameDuration)...CMTimeGetSeconds($0.maxFrameDuration)
        }
        guard let target = MobileCameraExposureTiming.restoredFrameDuration(
            current: CMTimeGetSeconds(device.activeVideoMaxFrameDuration),
            minimum: CMTimeGetSeconds(device.activeVideoMinFrameDuration),
            exposure: CMTimeGetSeconds(device.exposureDuration), preferred: preferredFrameDuration,
            supported: supported, automatic: automatic) else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        // Recheck under the lock: a shorter maximum would otherwise shorten a
        // legitimate long custom exposure, which belongs to the user/meter.
        if #available(iOS 18.0, *), device.isAutoVideoFrameRateEnabled { return }
        let exposure = device.exposureDuration, minimum = device.activeVideoMinFrameDuration
        let required = CMTimeCompare(exposure, minimum) > 0 ? exposure : minimum
        let candidates = device.activeFormat.videoSupportedFrameRateRanges.compactMap { range -> CMTime? in
            guard target >= CMTimeGetSeconds(range.minFrameDuration) - 0.000_000_1,
                  target <= CMTimeGetSeconds(range.maxFrameDuration) + 0.000_000_1 else { return nil }
            var duration = target.asCameraTime
            // Preserve exact SDK rational endpoints. Rounding 1/30 to a fixed
            // timescale can otherwise place it just outside a supported range.
            if CMTimeCompare(duration, range.minFrameDuration) < 0 { duration = range.minFrameDuration }
            if CMTimeCompare(duration, range.maxFrameDuration) > 0 { duration = range.maxFrameDuration }
            if CMTimeCompare(duration, required) < 0 { duration = required }
            guard CMTimeCompare(duration, range.minFrameDuration) >= 0,
                  CMTimeCompare(duration, range.maxFrameDuration) <= 0,
                  CMTimeCompare(duration, required) >= 0 else { return nil }
            return duration
        }
        guard let duration = candidates.min(by: { CMTimeCompare($0, $1) < 0 }),
              CMTimeCompare(duration, device.activeVideoMaxFrameDuration) < 0 else { return }
        device.activeVideoMaxFrameDuration = duration
    }

    private func disabledReason(for mode: MobileCameraMode) -> String? {
        MobileCameraExposurePolicy.disabledReason(for: mode, capabilities: capabilities)
    }

    private func photoQuality(for value: MobileCameraSettings) -> AVCapturePhotoOutput.QualityPrioritization {
        captureRoute.isRAW && value.rawFormat == .appleProRAW && value.mode == .auto && value.whiteBalanceAuto
            ? .quality : .speed
    }

    private func installTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(40))
        source.setEventHandler { [weak self] in
            self?.observeExposure()
        }
        timer = source
        source.resume()
    }

    private func observeExposure() {
        guard active, session.isRunning, state == .running, let device = input?.device else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let frame = effectiveExposureFrameDuration(device)
        // Fixed exposure already has a first-buffer ACK. Its readback stability
        // does not require waiting several more long integrations or target EV0.
        let observationFrame = makeExposureSnapshot().strategy == .fixed ? min(frame, 0.1) : frame
        guard meterSampleGate.consume(now: now, frameDuration: observationFrame,
                                      pendingSetter: !nativeExposureCommands.isEmpty || priorityMeterInFlight) else {
            if now - lastReadoutPublication >= 0.1 { lastReadoutPublication = now; emit() }
            return
        }
        exposureSampleSequence &+= 1
        lastExposureSampleAt = now
        do {
            try restoreFrameDuration(device)
            let before = makeExposureSnapshot()
            if !focusExposureLocked, exposurePreparation == nil, capturePreparationID == nil,
               nativeSettingsBatches.isEmpty, pendingSettingsBatch == nil,
               !(before.atLimit && before.fixedParametersMatch) { try updatePriorityMeter(device) }
        } catch {
            cancelExposureWait(error: error)
            emit(message: error.localizedDescription)
        }
        var snapshot = makeExposureSnapshot()
        snapshot.isStable = exposureStability.observe(snapshot, now: now, frameDuration: observationFrame)
        latestExposureSnapshot = snapshot
        completeExposurePreparationIfReady()
        if now - lastReadoutPublication >= 0.1 { lastReadoutPublication = now; emit() }
    }

    private func effectiveExposureFrameDuration(_ device: AVCaptureDevice) -> Double {
        let values = [CMTimeGetSeconds(device.activeVideoMaxFrameDuration), CMTimeGetSeconds(device.exposureDuration)]
            .filter { $0.isFinite && $0 > 0 }
        return max(1.0 / 60, values.max() ?? 1.0 / 30)
    }

    private func makeExposureSnapshot() -> MobileCameraExposureSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let visible = desiredSettings ?? settings
        var value = MobileCameraExposureSnapshot()
        value.mode = visible.mode
        value.startupStartedUptime = startupStartedUptime
        value.startupStreamRunningUptime = startupStreamRunningUptime
        value.startupSettingsSubmittedUptime = startupSettingsSubmittedUptime
        value.startupNativeAcknowledgementUptime = startupNativeAcknowledgementUptime
        value.startupReadyUptime = startupReadyUptime
        value.startupSettingsRevision = startupSettingsRevision
        value.settingsRevision = desiredSettingsRevision
        value.sampleSequence = exposureSampleSequence
        value.sampleAgeSeconds = lastExposureSampleAt.map { max(0, now - $0) }
        value.elapsedSeconds = exposurePreparation.map { max(0, now - $0.startedAt) } ?? 0
        value.pendingSetter = !nativeExposureCommands.isEmpty || priorityMeterInFlight ||
            !nativeSettingsBatches.isEmpty || pendingSettingsBatch != nil
        value.nativeSettingsSubmissions = nativeSettingsSubmissions
        value.nativeSettingsAcknowledgements = nativeSettingsAcknowledgements
        value.lastNativeSubmissionRevision = lastNativeSubmissionRevision
        value.lastNativeAcknowledgementRevision = lastNativeAcknowledgementRevision
        value.lastNativeSubmissionUptime = lastNativeSubmissionUptime
        value.lastNativeAcknowledgementUptime = lastNativeAcknowledgementUptime
        value.pendingNativeSettingsCount = nativeSettingsBatches.values.filter { !$0.acknowledged }.count + (pendingSettingsBatch == nil ? 0 : 1)
        value.settingsSyncDeviceSeconds = settingsSyncDeviceSeconds
        value.settingsSyncSessionSeconds = settingsSyncSessionSeconds
        value.settingsSyncHostSeconds = settingsSyncHostTime.map(CMTimeGetSeconds)
        value.settingsSyncFutureSeconds = settingsSyncFutureSeconds
        value.settingsFramePending = !settingsFrameAvailable
        value.softwareMeterCommandID = priorityMeterCommandID?.uuidString
        value.softwareMeterGeneration = priorityMeterGeneration
        value.softwareMeterRetirements = priorityMeterRetirements
        value.unbatchedExposureCommandCount = unbatchedCommandDomains.values.filter { $0 == .exposure }.count
        value.unbatchedWhiteBalanceCommandCount = unbatchedCommandDomains.values.filter { $0 == .whiteBalance }.count
        value.unbatchedCommandRetirements = unbatchedCommandRetirements
        value.directSettingsFenceSessionSeconds = directSettingsFenceSessionSeconds
        value.directSettingsFenceHostSeconds = directSettingsFenceHostTime.map(CMTimeGetSeconds)
        value.deliveredFrameSessionSeconds = deliveredFrameSessionTime.map(CMTimeGetSeconds)
        value.deliveredFrameHostSeconds = deliveredFrameHostTime.map(CMTimeGetSeconds)
        value.deliveredFrameWidth = deliveredFrameWidth
        value.deliveredFrameHeight = deliveredFrameHeight
        value.deliveredFrameCount = deliveredFrameCount
        value.frameDeliveryGeneration = frameDeliveryGeneration
        value.previewSizedFrameOutput = frameOutput.deliversPreviewSizedOutputBuffers
        value.deliveredFrameGateEnabled = usesDeliveredFrameGate
        value.lastExposureSetter = lastExposureSetter
        guard let device = input?.device else { return value }
        func positive(_ number: Double) -> Double? { number.isFinite && number > 0 ? number : nil }
        func positive(_ number: Float) -> Float? { number.isFinite && number > 0 ? number : nil }
        func close(_ actual: Double?, _ target: Double) -> Bool {
            guard let actual, target.isFinite, target > 0 else { return false }
            return abs(log2(actual / target)) <= 0.08
        }
        let policy = MobileCameraExposurePolicy(settings: visible, capabilities: capabilities)
        var nativeISOAutomatic = false
        if #available(iOS 27.0, *) { nativeISOAutomatic = device.automaticallyAdjustsISO }
        let softwareLongShutter = MobileCameraExposureTiming.usesSoftwareISO(settings: visible,
            activeMaximum: CMTimeGetSeconds(device.activeMaxExposureDuration), baselineFrame: preferredFrameDuration)
        let hybridFrozen = currentHybridStillTarget
        let hybrid = hybridPreviewShutterSeconds != nil
        value.strategy = focusExposureLocked ? .fixed :
            (hybrid ? (hybridFrozen == nil ? .nativeAutomatic : .softwareISO) :
                (softwareLongShutter ? .softwareISO : policy.strategy(nativeISOAutomatic: nativeISOAutomatic)))
        value.actualShutterSeconds = positive(CMTimeGetSeconds(device.exposureDuration))
        value.actualISO = positive(device.iso)
        value.actualAperture = positive(device.lensAperture)
        value.exposureBias = device.exposureTargetBias.isFinite ? device.exposureTargetBias : nil
        value.targetOffset = device.exposureTargetOffset.isFinite ? device.exposureTargetOffset : nil
        value.activeMaxExposureDuration = positive(CMTimeGetSeconds(device.activeMaxExposureDuration))
        value.activeVideoMinFrameDuration = positive(CMTimeGetSeconds(device.activeVideoMinFrameDuration))
        value.activeVideoMaxFrameDuration = positive(CMTimeGetSeconds(device.activeVideoMaxFrameDuration))
        value.isAdjustingExposure = device.isAdjustingExposure
        if #available(iOS 18.0, *) { value.autoVideoFrameRateEnabled = device.isAutoVideoFrameRateEnabled }
        if #available(iOS 27.0, *) {
            value.nativeAutomaticISO = device.automaticallyAdjustsISO
            value.nativeAutomaticShutter = device.automaticallyAdjustsExposureDuration
            value.nativeAutomaticAperture = device.automaticallyAdjustsLensAperture
        }
        let hasNativeAuto = value.strategy == .nativeAutomatic
        let nativeFreedom = value.nativeAutomaticISO == true || value.nativeAutomaticShutter == true || value.nativeAutomaticAperture == true
        value.usesHybridLongShutter = hybrid
        value.hybridStillISOFrozen = hybridFrozen != nil
        value.previewNativeISO = hybrid ? value.actualISO : nil
        let hybridPrediction = hybridFrozen.map { (iso: $0.iso, limited: $0.limited) } ?? hybridStillPrediction()
        value.predictedStillISO = hybrid ? hybridPrediction?.iso : nil
        value.previewExposureLimited = (hybrid && hybridFrozen == nil) ||
            (visible.mode == .shutterPriority && hasNativeAuto && nativeFreedom &&
                visible.shutterSeconds > (value.activeMaxExposureDuration ?? .infinity) * 1.01)
        let duration = hybrid && hybridFrozen == nil ? (hybridPreviewShutterSeconds ?? visible.shutterSeconds) :
            (value.previewExposureLimited ? min(visible.shutterSeconds, value.activeMaxExposureDuration ?? visible.shutterSeconds) : visible.shutterSeconds)
        let shutterMatches = policy.automaticShutter || close(value.actualShutterSeconds, duration) ||
            (value.previewExposureLimited && close(value.actualShutterSeconds, visible.shutterSeconds))
        let isoMatches = policy.automaticISO || close(value.actualISO.map(Double.init), Double(visible.iso))
        let apertureMatches = policy.automaticAperture || !capabilities.variableAperture ||
            close(value.actualAperture.map { Double($0 * $0) }, Double(visible.aperture * visible.aperture))
        let freedomsMatch = !hasNativeAuto || (value.nativeAutomaticShutter.map { !policy.automaticShutter || $0 } ?? true) &&
            (value.nativeAutomaticISO.map { !policy.automaticISO || $0 } ?? true) &&
            (value.nativeAutomaticAperture.map { !policy.automaticAperture || $0 } ?? true)
        value.fixedParametersMatch = shutterMatches && isoMatches && apertureMatches && freedomsMatch
        if let offset = value.targetOffset, abs(offset) > 0.15 {
            func bound(_ actual: Double?, range: ClosedRange<Double>, inverse: Bool = false) -> Bool {
                MobileCameraExposure.isAtLimit(current: actual, offset: offset, range: range, inverse: inverse)
            }
            switch value.strategy {
            case .softwareShutter:
                value.atLimit = bound(value.actualShutterSeconds, range: capabilities.shutterRange)
            case .softwareISO:
                value.atLimit = bound(value.actualISO.map(Double.init), range: Double(capabilities.isoRange.lowerBound)...Double(capabilities.isoRange.upperBound))
            case .softwareAperture:
                value.atLimit = bound(value.actualAperture.map(Double.init), range: Double(capabilities.apertureRange.lowerBound)...Double(capabilities.apertureRange.upperBound), inverse: true)
            case .nativeAutomatic:
                var limits: [Bool] = []
                if policy.automaticShutter {
                    let upper = min(capabilities.shutterRange.upperBound, value.activeMaxExposureDuration ?? capabilities.shutterRange.upperBound)
                    limits.append(bound(value.actualShutterSeconds, range: capabilities.shutterRange.lowerBound...max(capabilities.shutterRange.lowerBound, upper)))
                }
                if policy.automaticISO { limits.append(bound(value.actualISO.map(Double.init), range: Double(capabilities.isoRange.lowerBound)...Double(capabilities.isoRange.upperBound))) }
                if policy.automaticAperture { limits.append(bound(value.actualAperture.map(Double.init), range: Double(capabilities.apertureRange.lowerBound)...Double(capabilities.apertureRange.upperBound), inverse: true)) }
                value.atLimit = !limits.isEmpty && limits.allSatisfy { $0 }
            case .fixed: break
            }
        }
        if hybrid, hybridPrediction?.limited == true { value.atLimit = true }
        if value.atLimit { value.notice = "已达到当前镜头的曝光调节边界；原片按实际曝光保存。" }
        else if value.previewExposureLimited { value.notice = "长快门以短积分实时测光；ISO 显示换算后的拍摄预测值，原片保留所选快门。" }
        let metered = value.strategy == .fixed || value.targetOffset.map { abs($0) <= 0.15 || value.atLimit } == true
        let recentTuple = close(value.actualShutterSeconds, latestExposureSnapshot.actualShutterSeconds ?? 0) &&
            close(value.actualISO.map(Double.init), latestExposureSnapshot.actualISO.map(Double.init) ?? 0) &&
            close(value.actualAperture.map { Double($0 * $0) }, latestExposureSnapshot.actualAperture.map { Double($0 * $0) } ?? 0)
        value.isStable = latestExposureSnapshot.settingsRevision == desiredSettingsRevision && latestExposureSnapshot.isStable &&
            !value.pendingSetter && value.fixedParametersMatch && metered && recentTuple &&
            !(value.strategy == .nativeAutomatic && value.isAdjustingExposure)
        let resourcesReady = captureRoute.isRAW
            ? (!isPreparingCaptureResources && preparationError == nil &&
                preparedResourceKey != nil && preparedResourceKey == desiredResourceKey)
            : (capabilities.supportsJPEG && selectedDimensions(for: visible) != nil)
        let captureFrameAvailable = settingsFrameAvailable && (captureRoute.isRAW || jpegCaptureFrameFenceAvailable) &&
            quantizedFixedShutterFrameReady(value, device: device)
        value.isReadyForCapture = active && session.isRunning && state == .running && resourcesReady && captureFrameAvailable &&
            MobileCameraExposureTiming.captureReady(settings: visible,
                latestAcknowledged: desiredSettingsRevision > 0 && appliedSettingsRevision == desiredSettingsRevision,
                pendingCommand: value.pendingSetter || nativeSettingsRequireResynchronization,
                shutter: value.actualShutterSeconds, iso: value.actualISO, aperture: value.actualAperture)
        value.readinessReason = value.isReadyForCapture ? "latest-legal-settings-acknowledged" :
            (value.pendingSetter || appliedSettingsRevision != desiredSettingsRevision ? "latest-settings-awaiting-acknowledgement" :
                (!resourcesReady ? "capture-resources-preparing" : (!captureFrameAvailable ? "waiting-for-delivered-settings-frame" : "device-readback-unavailable")))
        return value
    }

    private func updatePriorityMeter(_ device: AVCaptureDevice) throws {
        guard hybridPreviewShutterSeconds == nil else { return }
        enum Parameter { case shutter, aperture, iso }
        let parameter: Parameter
        let value = settings, support = capabilities.exposureSupport
        let offset = device.exposureTargetOffset
        guard offset.isFinite, device.iso.isFinite, device.iso > 0, device.lensAperture.isFinite,
              device.lensAperture > 0, CMTimeGetSeconds(device.exposureDuration).isFinite,
              CMTimeGetSeconds(device.exposureDuration) > 0 else { return }
        var aperture = value.aperture
        var duration = value.shutterSeconds
        var iso = value.iso
        if value.mode == .aperturePriority, !value.automaticISO,
           !support.aperturePriorityFixedISONative, support.aperturePriorityMeteredShutter {
            let current = MobileCameraExposure.clamp(CMTimeGetSeconds(device.exposureDuration), to: capabilities.shutterRange)
            duration = MobileCameraExposure.meteredShutter(current: current, offset: offset, range: capabilities.shutterRange)
            guard abs(log2(duration / current)) > 0.0001 else { return }
            parameter = .shutter
        } else if value.mode == .shutterPriority, !value.automaticISO, value.automaticAperture,
                  !support.shutterPriorityAutoApertureFixedISONative, support.shutterPriorityMeteredAperture {
            let current = MobileCameraExposure.clamp(device.lensAperture, to: capabilities.apertureRange)
            aperture = MobileCameraExposure.meteredAperture(current: current, offset: offset, range: capabilities.apertureRange)
            guard abs(aperture - current) > 0.0001 else { return }
            parameter = .aperture
        } else if value.mode == .shutterPriority, value.automaticISO, !value.automaticAperture {
            if #available(iOS 27.0, *), device.automaticallyAdjustsISO { return }
            iso = MobileCameraExposure.meteredISO(current: device.iso, offset: offset, range: capabilities.isoRange)
            guard abs(iso - device.iso) > 0.01 else { return }
            parameter = .iso
        } else { return }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        var usesLegacyNumeric = false
        if #available(iOS 27.0, *) {
            guard device.activeFormat.supportsExposureModeCustom(lensAperture: aperture, duration: duration.asCameraTime, iso: iso) else {
                throw MobileCameraError.unsupportedMode("当前镜头不接受这一步测光参数，已保留用户固定的 ISO 和优先参数。")
            }
            usesLegacyNumeric = MobileCameraExposure.usesTwoParameterSetter(aperture: aperture, currentAperture: device.lensAperture,
                variableAperture: capabilities.variableAperture, irisAutomaticallyAdjusted: device.automaticallyAdjustsLensAperture,
                durationSeconds: duration, iso: iso)
            if usesLegacyNumeric, !device.activeFormat.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.currentLensAperture, duration: duration.asCameraTime, iso: iso) {
                throw MobileCameraError.unsupportedMode("当前镜头不接受这一步数值快门与 ISO，已保留原参数。")
            }
        }
        switch parameter {
        case .shutter: meteredShutterSeconds = duration
        case .aperture: meteredLensAperture = aperture
        case .iso: meteredISO = iso
        }
        let generation = priorityMeterGeneration
        let command = beginExposureCommand(exposureSeconds: duration)
        priorityMeterCommandID = command
        let acknowledgement = MobileCameraAcknowledgement()
        priorityMeterInFlight = true
        let clocks = exposureClockContext()
        let completion: (CMTime) -> Void = { [weak self] syncTime in
            self?.queue.async { [weak self] in
                guard let self else { return }
                if self.priorityMeterGeneration == generation, !acknowledgement.completed {
                    acknowledgement.completed = true
                    self.priorityMeterInFlight = false
                    self.priorityMeterCommandID = nil
                }
                // Clear the software-controller flag before completing the
                // command so an awaiting shutter resumes at ACK, not after the
                // next meter quiet window.
                self.finishExposureCommand(command, syncTime: syncTime, clocks: clocks)
            }
        }
        if #available(iOS 27.0, *) {
            if usesLegacyNumeric {
                lastExposureSetter = "duration-ISO"
                rememberNumericExposure(duration: duration.asCameraTime, iso: iso, aperture: device.lensAperture)
                device.setExposureModeCustom(duration: duration.asCameraTime, iso: iso, completionHandler: completion)
            } else {
                lastExposureSetter = "lens-aperture-duration-ISO"
                rememberNumericExposure(duration: duration.asCameraTime, iso: iso, aperture: aperture)
                device.setExposureModeCustom(lensAperture: aperture, duration: duration.asCameraTime, iso: iso, completionHandler: completion)
            }
        } else {
            lastExposureSetter = "duration-ISO"
            rememberNumericExposure(duration: duration.asCameraTime, iso: iso, aperture: device.lensAperture)
            device.setExposureModeCustom(duration: duration.asCameraTime, iso: iso, completionHandler: completion)
        }
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.priorityMeterGeneration == generation, !acknowledgement.completed else { return }
            acknowledgement.completed = true
            self.priorityMeterInFlight = false
            self.emit(message: "相机测光参数未能及时生效，请重新连接相机。")
        }
    }

    private func installNotifications() {
        guard observations.isEmpty else { return }
        let center = NotificationCenter.default
        observations.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                                object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.cancelExposureWait(error: CancellationError())
                self.capturePreparationID = nil
                self.restartAfterCapture = false
                self.cancelStartup(error: MobileCameraError.setupFailed)
                self.state = .interrupted
                self.emit(message: "相机暂时被系统中断，请返回前台后重试。")
            }
        })
        observations.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                                object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.active else { return }
                // A RAW submitted before the interruption still owns the session
                // restart. Remember the notification and let the capture
                // completion run it, instead of dropping it on the floor.
                guard self.captureContinuation == nil else {
                    self.restartAfterCapture = true
                    return
                }
                self.restartAfterInterruption()
            }
        })
        observations.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                                object: session, queue: nil) { [weak self] notification in
            let message = (notification.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "相机发生错误，请重试。"
            self?.queue.async { [weak self] in
                self?.cancelExposureWait(error: MobileCameraError.setupFailed)
                self?.capturePreparationID = nil
                self?.restartAfterCapture = false
                self?.cancelStartup(error: MobileCameraError.setupFailed)
                self?.state = .failed
                self?.emit(message: message)
            }
        })
    }

    private func stopSession() {
        cancelStartup(error: CancellationError())
        resetFrameDelivery()
        frameOutput.setSampleBufferDelegate(nil, queue: nil)
        frameDelegate = nil
        publishHistogram(nil)
        failNativeSettings(CancellationError(), publishError: false)
        latestNativeReceipt = nil
        cancelExposureWait(error: CancellationError())
        capturePreparationID = nil
        restartAfterCapture = false
        nativeExposureCommands.removeAll()
        unbatchedCommandDomains.removeAll()
        nativeCommandBatchOwners.removeAll()
        lastNumericShutterCommand = nil; lastNumericISOCommand = nil; lastNumericApertureCommand = nil
        hybridPreviewShutterSeconds = nil; hybridStillTarget = nil
        meterSampleGate.reset()
        exposureStability = .init()
        latestExposureSnapshot.isStable = false
        invalidateCaptureResources(clearPrepared: false, error: MobileCameraError.notReady)
        retirePriorityMeterCommand()
        resetSettingsClock()
        meteredShutterSeconds = nil; meteredLensAperture = nil; meteredISO = nil
        if session.isRunning { session.stopRunning() }
        state = .idle
        emit()
        let waiting = stopWaiters
        stopWaiters.removeAll()
        waiting.forEach { $0.resume() }
    }

    private func process(_ photo: AVCapturePhoto?, error: Error?, saveToPhotos: Bool, receivedAt: Double) {
        guard captureContinuation != nil else { return }
        #if DEBUG
        captureTrace?.rawCallbackUptime = receivedAt
        captureTrace?.rawIsRAW = photo?.isRawPhoto
        captureTrace?.rawError = error?.localizedDescription
        #endif
        if let error { processingError = error; emit(message: error.localizedDescription); return }
        guard let photo, let data = photo.fileDataRepresentation(), !data.isEmpty else { return }
        // The route is physical. A JPEG is never accepted as a RAW result and a
        // RAW result is never stored under a JPEG source label.
        let sourceFormat: MobileCaptureSourceFormat
        if photo.isRawPhoto {
            sourceFormat = .raw
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let identifier = CGImageSourceGetType(source),
                  identifier as String == "public.jpeg" || (UTType(identifier as String)?.conforms(to: .jpeg) ?? false) else {
                processingError = MobileCameraError.invalidJPEG
                emit(message: processingError?.localizedDescription)
                return
            }
            sourceFormat = .jpeg
        }
        capturedData = data
        var photoHostSeconds: Double?
        if let clock = session.synchronizationClock, photo.timestamp.isValid {
            let host = CMSyncConvertTime(photo.timestamp, from: clock, to: CMClockGetHostTimeClock())
            if host.isValid, CMTimeGetSeconds(host).isFinite { photoHostSeconds = CMTimeGetSeconds(host) }
        }
        if let target = captureRequiredParameterFrameHostSeconds, let photoHostSeconds {
            captureParameterFrameDeltaSeconds = photoHostSeconds - target
        }
        #if DEBUG
        captureTrace?.rawDataBytes = data.count
        captureTrace?.photoTimestampSeconds = photo.timestamp.isValid ? CMTimeGetSeconds(photo.timestamp) : nil
        captureTrace?.resolvedFastCapturePrioritizationEnabled = photo.resolvedSettings.isFastCapturePrioritizationEnabled
        if let photoHostSeconds {
            captureTrace?.photoHostSeconds = photoHostSeconds
            if let target = captureTrace?.settingsSyncHostSeconds {
                captureTrace?.photoAfterSettingsSyncSeconds = photoHostSeconds - target
            }
        }
        #endif
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let actualISO = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.floatValue
        let duration = MobileCameraExposure.preciseShutter(
            exposureTime: (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
            apex: (exif[kCGImagePropertyExifShutterSpeedValue as String] as? NSNumber)?.doubleValue)
        let aperture = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.floatValue
        let pixelWidth: Int
        let pixelHeight: Int
        if sourceFormat.isRAW {
            let dimensions = photo.resolvedSettings.rawPhotoDimensions
            pixelWidth = Int(dimensions.width); pixelHeight = Int(dimensions.height)
            actualRAWDimensions = MobileCameraPhotoDimensions(width: pixelWidth, height: pixelHeight)
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.intValue > 0, height.intValue > 0 else {
                processingError = MobileCameraError.invalidJPEG
                emit(message: processingError?.localizedDescription)
                return
            }
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let swap = orientation >= 5 && orientation <= 8
            pixelWidth = swap ? height.intValue : width.intValue
            pixelHeight = swap ? width.intValue : height.intValue
            actualRAWDimensions = nil
        }
        capturedMetadata = metadata(for: captureSettings, actualShutter: duration, actualISO: actualISO,
                                    actualAperture: aperture, flashFired: photo.resolvedSettings.isFlashEnabled,
                                    width: pixelWidth, height: pixelHeight, sourceFormat: sourceFormat)
        if var evidence = capturedMetadata?.shutterReadbackEvidence, let photoHostSeconds {
            evidence.photoTimestampDeltaSeconds = photoHostSeconds - evidence.acknowledgementHostSeconds
            capturedMetadata?.shutterReadbackEvidence = evidence
        }
        if sourceFormat.isRAW, let pixelBuffer = photo.pixelBuffer {
            let type = CVPixelBufferGetPixelFormatType(pixelBuffer)
            if AVCapturePhotoOutput.isAppleProRAWPixelFormat(type) {
                capturedMetadata?.rawFormat = MobileCameraRAWFormat.appleProRAW.rawValue
            } else if AVCapturePhotoOutput.isBayerRAWPixelFormat(type) {
                capturedMetadata?.rawFormat = MobileCameraRAWFormat.bayer.rawValue
            }
        }
        if sourceFormat.isRAW, let actual = actualRAWDimensions,
           let requested = selectedDimensions(for: captureSettings), actual.pixelCount != requested.pixelCount {
            capabilities.resolutionNotice = "请求尺寸：\(requested.title)；本次实际 RAW：\(actual.title)。原片按实际像素保存，未插值放大。"
        }
        emit()
        // Publish the complete source immediately. A later final-capture error must not discard it.
        do {
            guard let id = captureID, let metadata = capturedMetadata else {
                throw sourceFormat.isRAW ? MobileCameraError.invalidRAW : MobileCameraError.invalidJPEG
            }
            stagedCapture = try MobileCaptureStore.stage(data: data, id: id, capturedAt: captureDate,
                                                        metadata: metadata, saveToPhotos: saveToPhotos,
                                                        sourceFormat: sourceFormat,
                                                        reviewDisposition: .awaitingConfirmation, root: captureRoot)
            // The original is accepted and staged first. Only then retain the
            // optional proxy from this same photo, keyed to the accepted UUID.
            capturedPreview = nativePreview(for: photo, captureID: id)
            capturedData = nil
            #if DEBUG
            captureTrace?.stagedUptime = ProcessInfo.processInfo.systemUptime
            #endif
        } catch {
            processingError = error
            emit(message: error.localizedDescription)
        }
    }

    /// The preview CGImage is the actual Bayer still proxy delivered with this
    /// photo. EXIF orientation is carried separately because AVFoundation has
    /// not applied it; the review view applies it exactly once. The proxy was
    /// only requested for Bayer, so the raw pixel buffer is not inspected here.
    private func nativePreview(for photo: AVCapturePhoto, captureID id: UUID) -> MobileCaptureNativePreview? {
        guard photo.isRawPhoto, captureSettings.rawFormat == .bayer,
              let image = photo.previewCGImageRepresentation(),
              image.width > 0, image.height > 0,
              max(image.width, image.height) <= MobileCaptureNativePreview.maximumDimension else { return nil }
        let rawOrientation = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value
        let orientation = rawOrientation.flatMap { CGImagePropertyOrientation(rawValue: $0) } ?? .up
        return MobileCaptureNativePreview(captureID: id, image: image, orientation: orientation)
    }

    private func finishCapture(error: Error?) {
        guard let continuation = captureContinuation else { return }
        let staged = stagedCapture
        let preview = capturedPreview
        let processError = processingError
        resetCaptureState()
        restoreCaptureStateAfterCapture()
        if let staged {
            if let error { emit(message: "原始文件已保留，拍摄收尾提示：\(error.localizedDescription)") }
            let result = MobileCaptureResult(capture: staged,
                                             nativePreview: preview.flatMap { $0.captureID == staged.id ? $0 : nil })
            continuation.resume(returning: result)
            return
        }
        let failure: Error
        if let processError { failure = processError }
        else if let error { failure = MobileCameraError.captureFailed(error.localizedDescription) }
        else { failure = captureRoute.isRAW ? MobileCameraError.invalidRAW : MobileCameraError.invalidJPEG }
        emit(message: failure.localizedDescription)
        continuation.resume(throwing: failure)
    }

    /// A submitted shutter must not leave the camera busy forever when the
    /// framework never delivers its final callback. This watchdog is a last
    /// resort only; it never deletes or rewrites a staged original.
    private func scheduleCaptureWatchdog(id: UUID) {
        captureWatchdogGeneration &+= 1
        let generation = captureWatchdogGeneration
        let exposure = max(captureCommandedShutterSeconds ?? captureSettings.shutterSeconds,
                           CMTimeGetSeconds(input?.device.exposureDuration ?? .zero))
        let timeout = MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: exposure)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.captureWatchdogGeneration == generation,
                  self.captureID == id, self.captureContinuation != nil else { return }
            self.finishCaptureAfterTimeout(id: id)
        }
    }

    private func finishCaptureAfterTimeout(id: UUID) {
        guard captureID == id, let continuation = captureContinuation else { return }
        let staged = stagedCapture
        let preview = capturedPreview
        resetCaptureState()
        restoreCaptureStateAfterCapture()
        if let staged {
            // The RAW is already durable; only the framework's final callback was
            // late. Hand the complete result to the caller instead of failing.
            emit(message: "拍摄完成回执迟到，原片已保留。")
            let result = MobileCaptureResult(capture: staged,
                                             nativePreview: preview.flatMap { $0.captureID == staged.id ? $0 : nil })
            continuation.resume(returning: result)
            return
        }
        let error = MobileCameraError.captureFailed("相机长时间没有返回原片，本次拍摄已中止。")
        emit(message: error.localizedDescription)
        continuation.resume(throwing: error)
    }

    private func resetCaptureState() {
        captureWatchdogGeneration &+= 1
        captureContinuation = nil
        captureDelegate = nil
        captureID = nil
        capturedData = nil
        capturedMetadata = nil
        capturedPreview = nil
        stagedCapture = nil
        processingError = nil
        captureSubmitted = false
        captureWhiteBalanceGains = nil
        captureCommandedShutterSeconds = nil
        captureCommandedISO = nil
        captureCommandedAperture = nil
        captureRequiredParameterFrameHostSeconds = nil
        captureRejectsPreParameterFrame = nil
        captureParameterFrameDeltaSeconds = nil
        captureShutterReadbackEvidence = nil
    }

    private func restoreCaptureStateAfterCapture() {
        guard active else { stopSession(); return }
        // runtimeError/interruption are terminal for this session visit. Do not
        // publish `.running` for a session that is no longer running.
        if !session.isRunning {
            if state != .failed { state = .interrupted }
            emit()
            return
        }
        if restartAfterCapture {
            restartAfterCapture = false
            restartAfterInterruption()
            return
        }
        prepareHistogramForRunningSession()
        guard state != .failed, state != .interrupted else { emit(); return }
        state = .running
        emit()
    }

    private func restartAfterInterruption() {
        guard active else { return }
        if !session.isRunning { session.startRunning() }
        prepareHistogramForRunningSession()
        state = session.isRunning ? .running : .failed
        if state == .running {
            launchPendingSettings()
            if nativeSettingsRequireResynchronization, nativeSettingsBatches.isEmpty, pendingSettingsBatch == nil {
                try? apply(desiredSettings ?? settings, forceNative: true)
            }
        }
        emit()
    }

    private func metadata(for requested: MobileCameraSettings, actualShutter: Double? = nil,
                          actualISO: Float? = nil, actualAperture: Float? = nil,
                          flashFired: Bool? = nil, width: Int? = nil, height: Int? = nil,
                          sourceFormat: MobileCaptureSourceFormat? = nil) -> MobileCaptureMetadata {
        let device = input?.device
        let gains = device.flatMap { validWhiteBalanceGains(for: $0, snapshot: captureWhiteBalanceGains) }
        let balance = device.flatMap { device in
            gains.flatMap { whiteBalanceValues(for: device, snapshot: $0, requiresRunningSession: false) }
        }
        var result = MobileCaptureMetadata(
            mode: requested.mode.rawValue, lensID: device?.uniqueID ?? "", lensName: device.map(lensName) ?? "",
            requestedShutterSeconds: requested.mode == .auto || requested.mode == .aperturePriority ? nil : requested.shutterSeconds,
            requestedISO: requested.mode == .manual || (!requested.automaticISO && requested.mode != .auto) ? requested.iso : nil,
            requestedAperture: requested.mode == .aperturePriority || requested.mode == .manual ||
                (requested.mode == .shutterPriority && !requested.automaticAperture) ? requested.aperture : nil,
            whiteBalanceTemperature: requested.whiteBalanceAuto ? nil : requested.whiteBalanceTemperature,
            whiteBalanceTint: requested.whiteBalanceAuto ? nil : requested.whiteBalanceTint,
            flashMode: requested.flash.rawValue, actualShutterSeconds: actualShutter, actualISO: actualISO,
            actualAperture: actualAperture, flashFired: flashFired, pixelWidth: width, pixelHeight: height,
            actualWhiteBalanceTemperature: balance?.temperature, actualWhiteBalanceTint: balance?.tint,
            actualWhiteBalanceRedGain: gains?.redGain, actualWhiteBalanceGreenGain: gains?.greenGain,
            actualWhiteBalanceBlueGain: gains?.blueGain)
        if captureContinuation != nil {
            result.commandedShutterSeconds = captureCommandedShutterSeconds
            result.commandedISO = captureCommandedISO
            result.commandedAperture = captureCommandedAperture
            result.rejectsPreParameterFrame = captureRejectsPreParameterFrame
            result.parameterFrameDeltaSeconds = captureParameterFrameDeltaSeconds
            result.shutterReadbackEvidence = captureShutterReadbackEvidence
        } else {
            let command = softwareExposureCommand()
            result.commandedShutterSeconds = command.shutter
            result.commandedISO = command.iso
            result.commandedAperture = command.aperture
            result.rejectsPreParameterFrame = parameterFrameRequirement().reject
        }
        let format = sourceFormat ?? captureRoute.sourceFormat
        result.sourceFormat = format
        result.rawFormat = format.isRAW ? requested.rawFormat.rawValue : nil
        result.displayZoomFactor = zoomOptions(for: requested.rawFormat).first { $0.id == selectedZoomID }?.displayFactor
        result.nativeZoomFactor = Double(device?.videoZoomFactor ?? 1)
        result.framingZoomFactor = framingZoomFactor
        if let dimensions = selectedDimensions(for: requested) {
            result.requestedPixelWidth = dimensions.width
            result.requestedPixelHeight = dimensions.height
        }
        return result
    }

    /// Freeze detached evidence only when the final post-IO readiness check
    /// already belonged to the exact revision and settings being submitted.
    /// The allowance is restricted to fixed explicit M/S shutters; automatic,
    /// hybrid and stream-limited exposure routes keep the strict contract.
    private func shutterReadbackEvidence(readiness: MobileCameraExposureSnapshot,
                                         expectedRevision: UInt64) -> MobileCaptureShutterReadbackEvidence? {
        guard expectedRevision == desiredSettingsRevision,
              readiness.settingsRevision == desiredSettingsRevision,
              appliedSettingsRevision == desiredSettingsRevision,
              !readiness.pendingSetter,
              !readiness.usesHybridLongShutter, !readiness.previewExposureLimited,
              currentHybridStillTarget == nil,
              let device = input?.device else { return nil }
        let requested = settings
        let policy = MobileCameraExposurePolicy(settings: requested, capabilities: capabilities)
        guard requested.mode == .manual || requested.mode == .shutterPriority,
              !policy.automaticShutter else { return nil }
        if #available(iOS 27.0, *) {
            guard !device.automaticallyAdjustsExposureDuration else { return nil }
        }
        let shutter = requested.shutterSeconds
        guard shutter.isFinite, shutter > 0,
              let numeric = lastNumericShutterCommand, numeric.isFinite, numeric > 0 else { return nil }
        // The explicit request and the last native numeric command must be the
        // same CMTime clock value; a nearby different command is not evidence.
        let requestedTime = shutter.asCameraTime
        let numericTime = numeric.asCameraTime
        guard CMTimeCompare(requestedTime, numericTime) == 0 ||
                abs(CMTimeGetSeconds(requestedTime) - CMTimeGetSeconds(numericTime)) <= 1e-9 else { return nil }
        let native = device.exposureDuration
        let readback = CMTimeGetSeconds(native)
        let minimum = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        guard native.isValid, readback.isFinite, readback > 0,
              minimum.isFinite, minimum > 0,
              abs(readback - shutter) <= minimum else { return nil }
        // Only a readback outside the normal band needs (and gets) evidence.
        guard abs(log2(readback / shutter)) > 0.08 + 1e-9 else { return nil }
        // settingsSyncHostTime is the exposure setter's own first-effective
        // frame ACK. A direct fence can only move that ACK later, never invent it.
        guard let sync = settingsSyncHostTime,
              CMTimeGetSeconds(sync).isFinite, CMTimeGetSeconds(sync) > 0 else { return nil }
        let acknowledgement = [sync, directSettingsFenceHostTime]
            .compactMap { $0 }.map(CMTimeGetSeconds).filter { $0.isFinite && $0 > 0 }.max()
        guard let acknowledgement else { return nil }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        guard now.isFinite, acknowledgement <= now + 1e-6 else { return nil }
        return MobileCaptureShutterReadbackEvidence(nativeShutterSeconds: readback,
            requestedShutterSeconds: shutter, minimumShutterSeconds: minimum,
            acknowledgementHostSeconds: acknowledgement, photoTimestampDeltaSeconds: nil)
    }

    /// At a quantized M/S shutter, the still pipeline can return a previous
    /// frame immediately after an ACK. Allow three active frame intervals for
    /// the new settings to reach it before pressing the native shutter.
    private func quantizedFixedShutterFrameReady(_ readiness: MobileCameraExposureSnapshot,
                                                 device: AVCaptureDevice) -> Bool {
        guard let evidence = shutterReadbackEvidence(readiness: readiness,
            expectedRevision: desiredSettingsRevision) else { return true }
        let baseline = [preferredFrameDuration, CMTimeGetSeconds(device.activeVideoMaxFrameDuration)]
            .filter { $0.isFinite && $0 > 0 }.max()
        guard let baseline else { return false }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        return now.isFinite && now >= evidence.acknowledgementHostSeconds + 3 * baseline
    }

    private func softwareExposureCommand() -> (shutter: Double?, iso: Float?, aperture: Float?) {
        if let frozen = currentHybridStillTarget { return (nil, frozen.iso, nil) }
        switch makeExposureSnapshot().strategy {
        case .softwareShutter:
            return (lastNumericShutterCommand, nil, nil)
        case .softwareISO:
            return (nil, lastNumericISOCommand, nil)
        case .softwareAperture:
            return (nil, nil, lastNumericApertureCommand)
        case .fixed, .nativeAutomatic:
            return (nil, nil, nil)
        }
    }

    private var currentHybridStillTarget: (revision: UInt64, deviceID: String, iso: Float, limited: Bool)? {
        guard let target = hybridStillTarget, target.revision == desiredSettingsRevision,
              target.deviceID == input?.device.uniqueID else { return nil }
        return target
    }

    private func hybridStillPrediction() -> (iso: Float, limited: Bool)? {
        guard hybridPreviewShutterSeconds != nil, let device = input?.device else { return nil }
        return MobileCameraExposureTiming.hybridStillISO(previewISO: device.iso,
            previewShutter: CMTimeGetSeconds(device.exposureDuration), requestedShutter: (desiredSettings ?? settings).shutterSeconds,
            range: capabilities.isoRange)
    }

    private func freezeHybridStillExposure() throws {
        guard #available(iOS 27.0, *), let device = input?.device,
              hybridPreviewShutterSeconds != nil, currentHybridStillTarget == nil else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        guard let prediction = hybridStillPrediction() else { throw MobileCameraError.notReady }
        // This value is the issued numeric command, never an invented EXIF
        // measurement. A same-intent RAW retry reuses it without rescaling.
        try applyNative(device, aperture: settings.aperture, duration: settings.shutterSeconds.asCameraTime,
                        iso: prediction.iso)
        hybridStillTarget = (desiredSettingsRevision, device.uniqueID, prediction.iso, prediction.limited)
    }

    /// Return a frozen hybrid still exposure to live metering after an attempt
    /// ended without the normal success handoff. No-op when idle or when another
    /// preparation still owns the session.
    func resumeHybridPreviewAfterCaptureFailure() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard captureContinuation == nil, capturePreparationID == nil,
                      exposurePreparation == nil else { continuation.resume(); return }
                try? resumeHybridPreviewAfterCancellation()
                continuation.resume()
            }
        }
    }

    private func resumeHybridPreviewAfterCancellation() throws {
        guard #available(iOS 27.0, *), active, session.isRunning, state == .running,
              captureContinuation == nil, capturePreparationID == nil, exposurePreparation == nil,
              hybridStillTarget != nil, let duration = hybridPreviewShutterSeconds,
              let device = input?.device else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        retireUnbatchedCommands(in: .exposure)
        try applyNative(device, aperture: settings.aperture, duration: duration.asCameraTime, iso: AVCaptureDevice.autoISO)
        hybridStillTarget = nil
    }

    private func parameterFrameRequirement() -> (target: Double?, reject: Bool?) {
        let target = [settingsSyncHostTime, directSettingsFenceHostTime].compactMap { $0 }
            .map(CMTimeGetSeconds).filter { $0.isFinite }.max()
        let strategy = makeExposureSnapshot().strategy
        let required = strategy == .nativeAutomatic || !(desiredSettings ?? settings).whiteBalanceAuto
        return required && target != nil ? (target, true) : (nil, nil)
    }

    private func validWhiteBalanceGains(for device: AVCaptureDevice,
                                       snapshot: AVCaptureDevice.WhiteBalanceGains? = nil) -> AVCaptureDevice.WhiteBalanceGains? {
        let gains = snapshot ?? device.deviceWhiteBalanceGains
        guard MobileCameraWhiteBalanceGainValidation.accepts(red: gains.redGain, green: gains.greenGain,
            blue: gains.blueGain, maximum: device.maxWhiteBalanceGain) else { return nil }
        return gains
    }

    private func whiteBalanceValues(for device: AVCaptureDevice, snapshot: AVCaptureDevice.WhiteBalanceGains? = nil,
                                    requiresRunningSession: Bool = true) -> AVCaptureDevice.WhiteBalanceTemperatureAndTintValues? {
        if requiresRunningSession {
            guard session.isRunning, state == .running || state == .capturing else { return nil }
        }
        guard let gains = validWhiteBalanceGains(for: device, snapshot: snapshot) else { return nil }
        let values = device.temperatureAndTintValues(for: gains)
        guard values.temperature.isFinite, values.temperature > 0, values.tint.isFinite else { return nil }
        return values
    }

    private func emit(message: String? = nil, settingsChanged: Bool = false, requestedSettings: MobileCameraSettings? = nil) {
        let device = input?.device
        let visible = desiredSettings ?? settings
        let balance = device.flatMap { whiteBalanceValues(for: $0) }
        let exposure = makeExposureSnapshot()
        capabilities.flashAvailable = device?.isFlashAvailable ?? false
        publish(MobileCameraUpdate(
            state: state, device: device, lenses: devices.map { .init(id: $0.uniqueID, name: lensName($0)) },
            capabilities: capabilities, settings: visible, settingsChanged: settingsChanged, requestedSettings: requestedSettings,
            shutter: device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0,
            iso: exposure.predictedStillISO ?? device?.iso ?? 0, aperture: device?.lensAperture ?? 0,
            bias: device?.exposureTargetBias ?? 0, offset: device?.exposureTargetOffset ?? 0,
            focusExposureLocked: focusExposureLocked, focusLocked: focusLocked,
            actualRAWDimensions: actualRAWDimensions,
            whiteBalanceTemperature: balance?.temperature,
            whiteBalanceTint: balance?.tint,
            zoomOptions: zoomOptions(for: settings.rawFormat), selectedZoomID: selectedZoomID,
            nativeZoomFactor: Double(device?.videoZoomFactor ?? 1), framingZoomFactor: framingZoomFactor,
            isPreparingCaptureResources: isPreparingCaptureResources,
            isWaitingForExposureStability: exposurePreparation != nil,
            exposureSnapshot: exposure,
            isApplyingNativeSettings: active && appliedSettingsRevision != desiredSettingsRevision,
            appliedSettingsRevision: appliedSettingsRevision, settingsRevision: desiredSettingsRevision,
            position: position, captureRoute: captureRoute, histogramAvailable: histogramAvailable,
            message: message))
    }

    private func nativeFlash(_ flash: MobileCameraFlash) -> AVCaptureDevice.FlashMode {
        guard let device = input?.device, device.isFlashAvailable,
              settings.mode == .auto, settings.whiteBalanceAuto else { return .off }
        switch flash {
        case .off: return .off
        case .auto: return output.supportedFlashModes.contains(.auto) ? .auto : .off
        case .on: return output.supportedFlashModes.contains(.on) ? .on : .off
        }
    }

    private func lensOrder(_ device: AVCaptureDevice) -> Int {
        switch device.deviceType {
        case .builtInWideAngleCamera: 0
        case .builtInUltraWideCamera: 1
        case .builtInTelephotoCamera: 2
        default: 3
        }
    }

    private func lensName(_ device: AVCaptureDevice) -> String {
        if position == .front {
            switch device.deviceType {
            case .builtInWideAngleCamera, .builtInTrueDepthCamera: return "前置相机"
            case .builtInUltraWideCamera: return "前置超广角"
            default: return device.localizedName
            }
        }
        switch device.deviceType {
        case .builtInWideAngleCamera: return "主摄"
        case .builtInUltraWideCamera: return "超广角"
        case .builtInTelephotoCamera: return "长焦"
        default: return device.localizedName
        }
    }
}

private final class MobileCameraAcknowledgement: @unchecked Sendable {
    // Accessed exclusively on the backend serial queue.
    var completed = false
}

private final class MobileCameraExposurePreparation {
    let id: UUID
    let revision: UInt64
    let epoch: UInt64
    let startedAt: Double
    var deadline: Double
    let continuation: CheckedContinuation<MobileCameraExposureSnapshot, Error>
    init(id: UUID, revision: UInt64, epoch: UInt64, startedAt: Double, deadline: Double,
         continuation: CheckedContinuation<MobileCameraExposureSnapshot, Error>) {
        self.id = id; self.revision = revision; self.epoch = epoch; self.startedAt = startedAt
        self.deadline = deadline; self.continuation = continuation
    }
}

private final class MobileCameraNativeSettingsBatch: @unchecked Sendable {
    // Mutable bookkeeping is confined to the backend serial queue.
    let revision: UInt64
    let settings: MobileCameraSettings
    let requested: MobileCameraSettings
    let submittedAt: Double
    let deviceID: String
    let legacyReplay: Bool
    var startedAt: Double?
    var applyFinishedAt: Double?
    var acknowledgedAt: Double?
    var acknowledged = false
    var counts = MobileCameraSettingsSetterCounts()
    init(revision: UInt64, settings: MobileCameraSettings, requested: MobileCameraSettings,
         submittedAt: Double, deviceID: String, legacyReplay: Bool) {
        self.revision = revision; self.settings = settings; self.requested = requested
        self.submittedAt = submittedAt; self.deviceID = deviceID; self.legacyReplay = legacyReplay
    }
    func receipt(nativeAcknowledged: Bool, now: Double) -> MobileCameraSettingsApplicationReceipt {
        .init(settings: settings, backendRevision: revision, deviceID: deviceID,
            metrics: .init(rawFormat: settings.rawFormat.rawValue, dimensionsID: settings.photoDimensionsID,
                quality: settings.rawFormat == .appleProRAW && settings.mode == .auto && settings.whiteBalanceAuto ? "quality" : "speed",
                legacyReplay: legacyReplay, queueMilliseconds: ((startedAt ?? now) - submittedAt) * 1_000,
                applyMilliseconds: max(0, (applyFinishedAt ?? now) - (startedAt ?? now)) * 1_000,
                acknowledgementMilliseconds: nativeAcknowledged ? ((acknowledgedAt ?? now) - submittedAt) * 1_000 : 0,
                setters: counts), nativeAcknowledged: nativeAcknowledged)
    }
}

private final class MobileCameraHistogramDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Ten updates per second is plenty for a small exposure/hue display and
    /// keeps the main actor free while the still pipeline is under load.
    private static let minimumInterval: TimeInterval = 0.1
    private let delivery: @Sendable (MobileCameraLiveHistogram) -> Void
    private let lock = NSLock()
    private var enabled = false
    private var cropFraction = 1.0
    private var lastSampleUptime: TimeInterval = 0

    init(delivery: @escaping @Sendable (MobileCameraLiveHistogram) -> Void) {
        self.delivery = delivery
    }

    func setEnabled(_ value: Bool) {
        lock.lock(); enabled = value; lock.unlock()
    }

    /// The preview applies the non-destructive framing crop as a centered
    /// zoom; the histogram must measure the same visible region.
    func setCropFraction(_ value: Double) {
        let clamped = value.isFinite ? min(1, max(0.05, value)) : 1
        lock.lock(); cropFraction = clamped; lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let active = enabled && now - lastSampleUptime >= Self.minimumInterval
        if active { lastSampleUptime = now }
        let fraction = cropFraction
        lock.unlock()
        guard active, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        guard let histogram = MobileCameraHistogramSampler.histogram(
            baseAddress: base.assumingMemoryBound(to: UInt8.self),
            rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer),
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer),
            cropFraction: fraction) else { return }
        delivery(histogram)
    }
}

private final class MobileCameraExposureCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

private struct MobileCameraClockContext: @unchecked Sendable {
    let deviceID: String?
    let deviceClock: CMClock?
    let sessionClock: CMClock?
}

private final class MobileCameraFrameTimestampDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let delivered: @Sendable (CMTime, Int, Int) -> Void
    init(delivered: @escaping @Sendable (CMTime, Int, Int) -> Void) { self.delivered = delivered }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        // No image buffer access, copying, processing, or sample retention.
        delivered(time, Int(dimensions.width), Int(dimensions.height))
    }
}

private extension Double {
    var asCameraTime: CMTime { CMTime(seconds: self, preferredTimescale: 1_000_000_000) }
}

private extension MobileCameraPhotoDimensions {
    var videoDimensions: CMVideoDimensions { CMVideoDimensions(width: Int32(width), height: Int32(height)) }
}

private final class MobileCameraCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let processed: @Sendable (AVCapturePhoto?, Error?) -> Void
    let finished: @Sendable (Error?) -> Void

    init(processed: @escaping @Sendable (AVCapturePhoto?, Error?) -> Void,
         finished: @escaping @Sendable (Error?) -> Void) {
        self.processed = processed
        self.finished = finished
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        processed(photo, error)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        finished(error)
    }
}
