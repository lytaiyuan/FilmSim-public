@preconcurrency import AVFoundation
import Foundation
import Observation
#if DEBUG && targetEnvironment(simulator)
import UIKit
#endif

@Observable @MainActor
final class MobileCameraController {
    private(set) var state: MobileCameraState = .idle
    var errorMessage: String?
    private(set) var lenses: [MobileCameraLens] = []
    private(set) var selectedLensID = ""
    private(set) var position: MobileCameraPosition = .rear
    private(set) var captureRoute: MobileCameraCaptureRoute = .rearRAW
    @ObservationIgnored private var routePolicy = MobileCameraRoutePolicy.rawWhenAvailable
    private(set) var zoomOptions: [MobileCameraZoomOption] = []
    private(set) var selectedZoomID = ""
    private(set) var nativeZoomFactor: Double = 1
    private(set) var framingZoomFactor: Double = 1
    var selectedZoom: MobileCameraZoomOption? { zoomOptions.first { $0.id == selectedZoomID } }
    var displayZoomFactor: Double { selectedZoom?.displayFactor ?? 1 }
    var previewZoomFactor: Double { framingZoomFactor }
    var isCaptureSupported: Bool {
        captureRoute.isRAW ? capabilities.supportsRAW : capabilities.supportsJPEG
    }
    var captureFormatTitle: String {
        if !captureRoute.isRAW { return "JPEG" }
        return rawFormat == .appleProRAW ? "Apple ProRAW" : "标准 RAW"
    }
    var availablePhotoDimensions: [MobileCameraPhotoDimensions] {
        captureRoute.isRAW ? (capabilities.rawFormatDimensions[rawFormat] ?? []) : capabilities.jpegDimensions
    }
    private(set) var capabilities = MobileCameraCapabilities()
    private(set) var currentDevice: AVCaptureDevice?
    private(set) var actualShutterSeconds: Double = 0
    private(set) var actualISO: Float = 0
    private(set) var actualAperture: Float = 0
    private(set) var actualExposureBias: Float = 0
    private(set) var actualMeteringOffset: Float = 0
    private(set) var actualWhiteBalanceTemperature: Float?
    private(set) var actualWhiteBalanceTint: Float?
    private(set) var isFocusExposureLocked = false
    private(set) var isFocusLocked = false
    private(set) var actualRAWDimensions: MobileCameraPhotoDimensions?
    private(set) var settingsRequestVersion: UInt64 = 0
    private(set) var settingsSubmittedVersion: UInt64 = 0
    private(set) var settingsAppliedVersion: UInt64 = 0
    private(set) var settingsCoalescedRequestCount: UInt64 = 0
    private(set) var isApplyingSettings = false
    private(set) var isPreparingCaptureResources = false
    private(set) var isApplyingNativeSettings = false
    private(set) var appliedSettingsRevision: UInt64 = 0
    private(set) var isWaitingForExposureStability = false
    private(set) var isCaptureInProgress = false
    private(set) var exposureState: MobileCameraExposureSnapshot?
    /// Live viewfinder histogram for the camera guide. It is cleared whenever
    /// the session stops and is never written into a photo or its metadata.
    private(set) var liveHistogram: MobileCameraLiveHistogram?
    private(set) var isLiveHistogramAvailable = true
    private(set) var isLiveHistogramEnabled = false
    var isPreparingCapture: Bool { isCaptureInProgress && state != .capturing }
    var capturePreparationMessage: String {
        if settingsSubmittedVersion < settingsRequestVersion || isApplyingNativeSettings { return "正在应用拍摄参数" }
        return "正在准备拍摄"
    }
    var isUpdatingCaptureConfiguration: Bool { isApplyingSettings || isPreparingCaptureResources }
    private(set) var appliedRAWFormat: MobileCameraRAWFormat = .bayer
    private(set) var appliedPhotoDimensionsID: String?
    private(set) var lastSettingsApplicationMetrics: MobileCameraSettingsApplicationMetrics?
    private(set) var lastCaptureWarning: String?
    #if DEBUG
    private(set) var captureRetryAttemptCount = 0
    private(set) var captureAttemptIDs: [UUID] = []
    private(set) var captureAttemptFileURLs: [URL] = []
    private(set) var lastCaptureExposureMismatch: String?
    #endif
    var captureRotationAngle: CGFloat = 90
    private var settings = MobileCameraSettings()
    private var lastAcceptedSettings = MobileCameraSettings()
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let captureRoot: URL
    @ObservationIgnored private var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored private var settingsIntents = MobileCameraSettingsIntentQueue()
    @ObservationIgnored private var settingsApplicationTask: Task<Void, Never>?
    @ObservationIgnored private var settingsWorkerToken: UInt64 = 0
    @ObservationIgnored private var acceptedBackendRevision: UInt64 = 0
    @ObservationIgnored private var submittedBackendRevision: UInt64 = 0
    @ObservationIgnored private var submittedDeviceID = ""
    @ObservationIgnored private var captureRequestGeneration: UInt64 = 0
    @ObservationIgnored private var rememberedDimensions: [String: String] = [:]
    @ObservationIgnored private var liveSettingsTask: Task<Void, Never>?
    @ObservationIgnored private var liveSettingsToken: UInt64 = 0
    @ObservationIgnored private var lastLiveSettingsSubmission: ContinuousClock.Instant?
    @ObservationIgnored private var lastEnqueuedSettings: MobileCameraSettings?
    @ObservationIgnored private var liveSettingsInteractionActive = false
    @ObservationIgnored private var isNoPhotoExposurePreparationInProgress = false
    private static let liveSettingsInterval: Duration = .nanoseconds(33_333_334)
    struct CaptureRequest: Sendable {
        let id: UUID
        let settings: MobileCameraSettings
        let version: UInt64
        let rotationAngle: CGFloat
        fileprivate let generation: UInt64
    }
    #if DEBUG && targetEnvironment(simulator)
    struct LiveSettingsAudit: Codable {
        let event: String
        let uptime: Double
        let editing: Bool
        let requestedVersion: UInt64
        let submittedVersion: UInt64
        let appliedVersion: UInt64
        let temperature: Float
        let tint: Float
        let iso: Float
        let shutter: Double
        let aperture: Float
        let exposureBias: Float
    }
    @ObservationIgnored private var regressionControls = false
    /// Simulator-only fixture feed: the production viewfinder renders this
    /// instead of an AVCaptureVideoPreviewLayer, so no camera is opened.
    var simulatedPreviewImage: UIImage?
    @ObservationIgnored private var regressionStartupDelayNanoseconds: UInt64 = 0
    var regressionStartupPreviewProbe: Bool { regressionControls && regressionStartupDelayNanoseconds > 0 }
    private(set) var regressionStartupInFlight = false
    private(set) var regressionStartupCompletionCount = 0
    @ObservationIgnored private var regressionSession: AVCaptureSession?
    @ObservationIgnored private var settingsDelayNanoseconds: UInt64 = 0
    @ObservationIgnored private var nativeSettingsDelayNanoseconds: UInt64 = 0
    @ObservationIgnored private var regressionCaptureReadiness = false
    @ObservationIgnored private var regressionNativeTask: Task<Void, Never>?
    @ObservationIgnored private var regressionNativeToken: UInt64 = 0
    @ObservationIgnored private var regressionAcceptedRevision: UInt64 = 0
    @ObservationIgnored private var regressionPendingNative: (settings: MobileCameraSettings, revision: UInt64)?
    private(set) var regressionCaptureAttempts = 0
    private(set) var regressionCapturePreparedCount = 0
    private(set) var regressionCaptureCancelledCount = 0
    private(set) var regressionFrozenCaptureSettings: MobileCameraSettings?
    private(set) var regressionPreparedCaptureSettings: MobileCameraSettings?
    private(set) var regressionFrozenCaptureVersion: UInt64 = 0
    private(set) var regressionPreparedCaptureVersion: UInt64 = 0
    @ObservationIgnored private var reviewDiscardDelayNanoseconds: UInt64 = 0
    private(set) var regressionDiscardInFlight = false
    @ObservationIgnored private var regressionLiveSettingsAudit = false
    private(set) var liveSettingsAudit: [LiveSettingsAudit] = []
    private(set) var liveSettingsInputCount = 0
    #endif
    @ObservationIgnored private lazy var backend = MobileCameraBackend(captureRoot: captureRoot, publish: { [weak self] update in
        Task { @MainActor [weak self] in self?.receive(update) }
    }, publishHistogram: { [weak self] histogram in
        Task { @MainActor [weak self] in
            guard let self, self.isLiveHistogramEnabled,
                  self.state == .running || self.state == .capturing else { return }
            self.liveHistogram = histogram
        }
    })

    init(preferences: UserDefaults = .standard, captureRoot: URL = MobileLibrary.folder) {
        self.preferences = preferences
        self.captureRoot = captureRoot
        rememberedDimensions = preferences.dictionary(forKey: "FilmSim.camera.dimensionsByRAWFormat") as? [String: String] ?? [:]
        if let data = preferences.data(forKey: "FilmSim.camera.settings"),
           let saved = try? JSONDecoder().decode(MobileCameraSettings.self, from: data) {
            settings = saved
        }
        // The capture-settings switch decides whether a newly opened camera
        // keeps the last mode/exposure/flash or returns to the documented AUTO
        // start. Restarting the same controller after review/background keeps
        // the mode selected in this visit either way.
        settings = MobileCameraStartupPolicy.applied(settings,
            remember: MobileCapturePreferences.load(store: preferences).rememberCameraSettings)
        lastAcceptedSettings = settings
        selectedLensID = preferences.string(forKey: "FilmSim.camera.lensID") ?? ""
        selectedZoomID = preferences.string(forKey: "FilmSim.camera.zoomID") ?? ""
        if let raw = preferences.string(forKey: "FilmSim.camera.position"),
           let saved = MobileCameraPosition(rawValue: raw) {
            position = saved
        }
    }

    /// Injected by the camera screen from its concrete layout policy. Feature
    /// code never inspects a device family or a hinge.
    func setRoutePolicy(_ policy: MobileCameraRoutePolicy) {
        routePolicy = policy
    }

    /// The switch changes only the live preview guide. The backend keeps the
    /// setting across camera visits, and a disabled guide applies no frame
    /// processing and no visible overlay.
    func setLiveHistogramEnabled(_ enabled: Bool) {
        guard enabled != isLiveHistogramEnabled else { return }
        isLiveHistogramEnabled = enabled
        if !enabled { liveHistogram = nil }
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { return }
        #endif
        backend.setHistogramEnabled(enabled)
    }

    var session: AVCaptureSession {
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            if let regressionSession { return regressionSession }
            let empty = AVCaptureSession(); regressionSession = empty
            return empty
        }
        #endif
        return backend.session
    }
    var rawFormat: MobileCameraRAWFormat {
        get { settings.rawFormat }
        set {
            guard captureRoute.isRAW, settings.rawFormat != newValue else { return }
            invalidateExposurePreparation()
            let currentID = selectedPhotoDimensionsID
            settings.rawFormat = newValue
            settings.photoDimensionsID = MobileCameraCaptureSelection.dimensionsID(currentID: currentID,
                supported: capabilities.rawFormatDimensions[newValue] ?? [], rememberedID: rememberedDimensions[newValue.rawValue])
        }
    }
    var selectedPhotoDimensionsID: String {
        get { settings.photoDimensionsID ?? availablePhotoDimensions.first?.id ?? "" }
        set {
            let next = newValue.isEmpty ? nil : newValue
            if settings.photoDimensionsID != next { invalidateExposurePreparation() }
            settings.photoDimensionsID = next
        }
    }
    var selectedPhotoDimensions: MobileCameraPhotoDimensions? {
        availablePhotoDimensions.first(where: { $0.id == selectedPhotoDimensionsID })
    }
    var mode: MobileCameraMode {
        get { settings.mode }
        set { _ = mutateExposure(.mode(newValue)) }
    }
    var shutterSeconds: Double {
        get { settings.shutterSeconds }
        set { _ = mutateExposure(.shutter(newValue)) }
    }
    var iso: Float {
        get { settings.iso }
        set { _ = mutateExposure(.iso(newValue)) }
    }
    var aperture: Float {
        get { settings.aperture }
        set { _ = mutateExposure(.aperture(newValue)) }
    }
    var automaticISO: Bool {
        get { settings.automaticISO }
        set { _ = mutateExposure(.automaticISO(newValue)) }
    }
    var automaticAperture: Bool {
        get { settings.automaticAperture }
        set { _ = mutateExposure(.automaticAperture(newValue)) }
    }
    var exposureBias: Float {
        get { settings.exposureBias }
        set { _ = mutateExposure(.exposureBias(newValue)) }
    }
    var exposurePolicy: MobileCameraExposurePolicy { .init(settings: settings, capabilities: capabilities) }
    /// User-selectable stops for the current format/lens. Automatic metering
    /// continues to report its unquantized device readback separately.
    var availableISOStops: [Float] { MobileCameraExposureStops.isoStops(in: capabilities.isoRange) }
    var availableShutterStops: [Double] { MobileCameraExposureStops.shutterStops(in: capabilities.shutterRange) }
    var availableApertureStops: [Float] {
        MobileCameraExposureStops.apertureStops(in: capabilities.apertureRange, hardware: capabilities.apertureStops)
    }

    @discardableResult
    func mutateExposure(_ mutation: MobileCameraExposureMutation) -> Bool {
        var base = settings
        let previousPolicy = exposurePolicy
        switch mutation {
        case .mode(.manual):
            if previousPolicy.automaticISO, actualISO.isFinite, actualISO > 0 { base.iso = actualISO }
            if previousPolicy.automaticShutter, actualShutterSeconds.isFinite, actualShutterSeconds > 0 { base.shutterSeconds = actualShutterSeconds }
            if previousPolicy.automaticAperture, actualAperture.isFinite, actualAperture > 0 { base.aperture = actualAperture }
        case .automaticISO(false):
            if previousPolicy.automaticISO, actualISO.isFinite, actualISO > 0 { base.iso = actualISO }
        case .automaticAperture(false):
            if previousPolicy.automaticAperture, actualAperture.isFinite, actualAperture > 0 { base.aperture = actualAperture }
        default: break
        }
        do {
            var next = try MobileCameraExposurePolicy(settings: base, capabilities: capabilities).applying(mutation)
            let inherited = MobileCameraExposurePolicy.inheritingFixedAperture(
                previous: settings, next: next, actualAperture: actualAperture, capabilities: capabilities)
            if MobileCameraExposurePolicy(settings: inherited, capabilities: capabilities).validationError == nil {
                next = inherited
            }
            if next != settings { invalidateExposurePreparation() }
            settings = next
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
    var whiteBalanceAuto: Bool {
        get { settings.whiteBalanceAuto }
        set { _ = selectWhiteBalance(newValue ? .auto : .manual) }
    }
    var whiteBalanceSelection: MobileCameraWhiteBalanceSelection {
        if settings.whiteBalanceAuto { return .auto }
        let selection = settings.whiteBalanceSelection ?? .manual
        return selection == .auto ? .manual : selection
    }

    @discardableResult
    func selectWhiteBalance(_ selection: MobileCameraWhiteBalanceSelection) -> Bool {
        guard selection == .auto || capabilities.manualWhiteBalance else {
            errorMessage = "此镜头仅支持自动白平衡。"
            return false
        }
        let previous = settings
        if selection == .manual, whiteBalanceSelection != .manual {
            let measured: MobileCameraWhiteBalanceValues?
            if let temperature = actualWhiteBalanceTemperature, let tint = actualWhiteBalanceTint {
                measured = .init(temperature: temperature, tint: tint)
            } else { measured = nil }
            let values = MobileCameraWhiteBalanceValues.enteringManual(
                from: .init(temperature: settings.whiteBalanceTemperature, tint: settings.whiteBalanceTint),
                automatic: settings.whiteBalanceAuto, measured: measured)
            settings.whiteBalanceTemperature = values.temperature
            settings.whiteBalanceTint = values.tint
        } else if let values = selection.preset {
            settings.whiteBalanceTemperature = values.temperature
            settings.whiteBalanceTint = values.tint
        }
        settings.whiteBalanceAuto = selection == .auto
        settings.whiteBalanceSelection = selection
        if settings != previous { invalidateExposurePreparation() }
        errorMessage = nil
        return true
    }
    var whiteBalanceTemperature: Float {
        get { settings.whiteBalanceTemperature }
        set {
            if settings.whiteBalanceTemperature != newValue { invalidateExposurePreparation() }
            settings.whiteBalanceTemperature = newValue
        }
    }
    var whiteBalanceTint: Float {
        get { settings.whiteBalanceTint }
        set {
            if settings.whiteBalanceTint != newValue { invalidateExposurePreparation() }
            settings.whiteBalanceTint = newValue
        }
    }
    var flash: MobileCameraFlash {
        get { settings.flash }
        set {
            if settings.flash != newValue { invalidateExposurePreparation() }
            settings.flash = newValue
        }
    }
    var supportedModes: [MobileCameraMode] {
        MobileCameraMode.allCases.filter { disabledReason(for: $0) == nil }
    }
    var flashUnavailableReason: String? {
        if capabilities.supportedFlashModes.count == 1 { return "此镜头没有可用闪光灯。" }
        if mode != .auto || !whiteBalanceAuto { return "手动曝光或白平衡时请关闭闪光灯。" }
        if !capabilities.flashAvailable { return "闪光灯暂时不可用，请等待设备冷却。" }
        return nil
    }

    func disabledReason(for mode: MobileCameraMode) -> String? {
        MobileCameraExposurePolicy.disabledReason(for: mode, capabilities: capabilities)
    }

    func start() async {
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            if regressionStartupDelayNanoseconds > 0 {
                state = .configuring
                regressionStartupInFlight = true
                do { try await Task.sleep(nanoseconds: regressionStartupDelayNanoseconds) }
                catch {
                    if generation == lifecycleGeneration { regressionStartupInFlight = false }
                    return
                }
                guard generation == lifecycleGeneration, !Task.isCancelled else { return }
                applyRegressionNativeSettings(settings, revision: regressionAcceptedRevision)
                regressionStartupInFlight = false
                regressionStartupCompletionCount += 1
            }
            state = .running
            if settings != lastAcceptedSettings || settingsAppliedVersion != settingsRequestVersion { await applySettings() }
            return
        }
        #endif
        guard state != .capturing else { return }
        errorMessage = nil
        state = .requestingPermission
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        case .restricted:
            state = .failed
            errorMessage = MobileCameraError.permissionRestricted.localizedDescription
            return
        default: allowed = false
        }
        guard generation == lifecycleGeneration else { return }
        guard allowed else {
            state = .failed
            errorMessage = MobileCameraError.permissionDenied.localizedDescription
            return
        }
        state = .configuring
        do {
            try await backend.start(settings: settings, preferredLensID: selectedLensID, preferredZoomID: selectedZoomID,
                                    preferredPosition: position, routePolicy: routePolicy)
            // stop() has already queued the old visit's shutdown. A late start
            // result must not enqueue another stop behind a newer foreground start.
            guard generation == lifecycleGeneration else { return }
        } catch {
            guard generation == lifecycleGeneration else { return }
            state = .failed
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        lifecycleGeneration &+= 1
        cancelSettingsApplications()
        liveHistogram = nil
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { regressionStartupInFlight = false; state = .idle; return }
        #endif
        backend.stop()
        if state != .capturing { state = .idle }
    }

    /// Renderer handoff waits until AVCaptureSession has released its running buffers.
    func stopAndWait() async {
        lifecycleGeneration &+= 1
        cancelSettingsApplications()
        liveHistogram = nil
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { regressionStartupInFlight = false; state = .idle; return }
        #endif
        await backend.stopAndWait()
        state = .idle
    }

    func selectLens(_ id: String) async {
        let generation = lifecycleGeneration
        invalidateExposurePreparation()
        flushLiveSettings()
        await settingsApplicationTask?.value
        guard generation == lifecycleGeneration, state == .running else { return }
        if let option = zoomOptions.first(where: { $0.lensID == id && $0.nativeZoomFactor == 1 && $0.framingZoomFactor == 1 }) {
            await selectZoom(option.id)
            return
        }
        errorMessage = nil
        do { try await backend.selectLens(id, settings: settings) }
        catch is CancellationError { }
        catch { if generation == lifecycleGeneration { errorMessage = error.localizedDescription } }
    }

    /// Logical front/rear switch. The backend owns physical discovery, session
    /// input replacement and the RAW/JPEG route; this only serializes the
    /// request behind any pending settings application.
    func selectPosition(_ newPosition: MobileCameraPosition) async {
        guard newPosition != position else { return }
        let generation = lifecycleGeneration
        invalidateExposurePreparation()
        flushLiveSettings()
        await settingsApplicationTask?.value
        guard generation == lifecycleGeneration, state == .running else { return }
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { return }
        #endif
        errorMessage = nil
        do {
            try await backend.selectPosition(newPosition, settings: settings, routePolicy: routePolicy)
            if generation == lifecycleGeneration {
                preferences.set(newPosition.rawValue, forKey: "FilmSim.camera.position")
            }
        } catch is CancellationError {
        } catch {
            if generation == lifecycleGeneration { errorMessage = error.localizedDescription }
        }
    }

    func selectZoom(_ id: String) async {
        let generation = lifecycleGeneration
        invalidateExposurePreparation()
        flushLiveSettings()
        await settingsApplicationTask?.value
        guard generation == lifecycleGeneration, state == .running else { return }
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            guard let option = zoomOptions.first(where: { $0.id == id }) else { return }
            let previous = capabilities
            configureRegressionCapabilities(variable: option.lensID == "controls-wide")
            let effective = MobileCameraExposurePolicy.settingsAfterLensChange(settings, capabilities: capabilities)
            if !capabilities.rawFormats.contains(settings.rawFormat) || disabledReason(for: effective.mode) != nil {
                capabilities = previous
                errorMessage = "此倍率镜头不支持当前 RAW 格式或曝光档位，已保留原取景。"
                return
            }
            let changedMode = effective.mode != settings.mode
            settings = effective
            selectedLensID = option.lensID; selectedZoomID = id
            refreshRegressionZoom()
            await applySettings()
            guard generation == lifecycleGeneration else { return }
            if changedMode { errorMessage = "此镜头为固定光圈，已切换为 AUTO。" }
            return
        }
        #endif
        errorMessage = nil
        do { try await backend.selectZoom(id, settings: settings) }
        catch is CancellationError { }
        catch { if generation == lifecycleGeneration { errorMessage = error.localizedDescription } }
    }

    func applySettings() async {
        invalidateExposurePreparation()
        cancelLiveSettingsSubmission()
        enqueueSettingsApplication()
        await settingsApplicationTask?.value
    }

    /// UI bindings update the draft synchronously. One timer publishes the newest
    /// complete draft at most thirty times a second, instead of waiting for the
    /// user to stop moving. The serial worker still owns all backend applications.
    func requestLiveSettings() {
        guard state == .running || state == .configuring else { return }
        invalidateExposurePreparation()
        guard settings != lastEnqueuedSettings else { return }
        let now = ContinuousClock.now
        if let last = lastLiveSettingsSubmission, now < last.advanced(by: Self.liveSettingsInterval) {
            guard liveSettingsTask == nil else { return }
            let deadline = last.advanced(by: Self.liveSettingsInterval)
            let token = liveSettingsToken
            liveSettingsTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard let self, self.liveSettingsToken == token, !Task.isCancelled else { return }
                self.liveSettingsTask = nil
                self.submitLiveSettings()
            }
        } else {
            cancelLiveSettingsSubmission()
            submitLiveSettings()
        }
    }

    func beginLiveSettingsInteraction() {
        liveSettingsInteractionActive = true
        #if DEBUG && targetEnvironment(simulator)
        if regressionLiveSettingsAudit { liveSettingsAudit = []; liveSettingsInputCount = 0 }
        #endif
        recordLiveSettingsAudit("begin")
    }

    func noteLiveSettingsInput() {
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls, regressionLiveSettingsAudit { liveSettingsInputCount += 1 }
        #endif
    }

    /// Releasing the thumb must publish its final value even inside the last
    /// throttle interval. It does not create another task or duplicate a draft.
    func endLiveSettingsInteraction() {
        liveSettingsInteractionActive = false
        flushLiveSettings()
        recordLiveSettingsAudit("end")
    }

    func flushLiveSettings() {
        cancelLiveSettingsSubmission()
        submitLiveSettings()
    }

    private func submitLiveSettings() {
        guard state == .running || state == .configuring, settings != lastEnqueuedSettings else { return }
        lastLiveSettingsSubmission = .now
        enqueueSettingsApplication()
    }

    private func cancelLiveSettingsSubmission() {
        liveSettingsToken &+= 1
        liveSettingsTask?.cancel(); liveSettingsTask = nil
    }

    private func invalidateExposurePreparation() {
        captureRequestGeneration &+= 1
        guard isCaptureInProgress || isNoPhotoExposurePreparationInProgress || isWaitingForExposureStability else { return }
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { return }
        #endif
        backend.cancelExposurePreparation()
    }

    private func recordLiveSettingsAudit(_ event: String) {
        #if DEBUG && targetEnvironment(simulator)
        guard regressionControls, regressionLiveSettingsAudit else { return }
        liveSettingsAudit.append(.init(event: event, uptime: ProcessInfo.processInfo.systemUptime,
            editing: liveSettingsInteractionActive, requestedVersion: settingsRequestVersion,
            submittedVersion: settingsSubmittedVersion,
            appliedVersion: settingsAppliedVersion, temperature: settings.whiteBalanceTemperature,
            tint: settings.whiteBalanceTint, iso: settings.iso, shutter: settings.shutterSeconds,
            aperture: settings.aperture, exposureBias: settings.exposureBias))
        if liveSettingsAudit.count > 256 { liveSettingsAudit.removeFirst(liveSettingsAudit.count - 256) }
        #endif
    }

    private func enqueueSettingsApplication() {
        guard state == .running || state == .configuring else { return }
        lastEnqueuedSettings = settings
        settingsIntents.enqueue(settings)
        settingsRequestVersion = settingsIntents.requestedVersion
        settingsCoalescedRequestCount = settingsIntents.coalescedCount
        recordLiveSettingsAudit("submitted")
        guard settingsApplicationTask == nil else { return }
        settingsWorkerToken &+= 1
        let token = settingsWorkerToken
        isApplyingSettings = true
        settingsApplicationTask = Task { [weak self] in
            guard let self else { return }
            await self.drainSettingsApplications(token: token)
        }
    }

    private func cancelSettingsApplications() {
        invalidateExposurePreparation()
        cancelLiveSettingsSubmission()
        liveSettingsInteractionActive = false
        lastLiveSettingsSubmission = nil
        lastEnqueuedSettings = nil
        isWaitingForExposureStability = false
        settingsWorkerToken &+= 1
        settingsIntents.discardPending()
        settingsApplicationTask?.cancel(); settingsApplicationTask = nil
        isApplyingSettings = false
        #if DEBUG && targetEnvironment(simulator)
        regressionNativeToken &+= 1
        regressionNativeTask?.cancel(); regressionNativeTask = nil
        regressionPendingNative = nil; isApplyingNativeSettings = false
        #endif
    }

    private func drainSettingsApplications(token: UInt64) async {
        defer {
            if token == settingsWorkerToken { settingsApplicationTask = nil; isApplyingSettings = false }
        }
        while token == settingsWorkerToken, !Task.isCancelled, let intent = settingsIntents.takeLatest() {
            guard state == .running || state == .configuring else { return }
            let proposed = intent.settings
            do {
                let receipt = try await applySettingsIntent(proposed)
                guard token == settingsWorkerToken, !Task.isCancelled else { return }
                guard receipt.backendRevision >= acceptedBackendRevision,
                      receipt.deviceID.isEmpty || receipt.deviceID == selectedLensID else { continue }
                lastAcceptedSettings = receipt.settings
                acceptedBackendRevision = receipt.backendRevision
                submittedBackendRevision = receipt.backendRevision
                submittedDeviceID = receipt.deviceID
                settingsSubmittedVersion = intent.version
                if settings == proposed { settings = receipt.settings }
                recordLiveSettingsAudit("accepted")
                if receipt.nativeAcknowledged || appliedSettingsRevision >= receipt.backendRevision {
                    settingsAppliedVersion = intent.version
                    appliedRAWFormat = receipt.settings.rawFormat
                    appliedPhotoDimensionsID = receipt.settings.photoDimensionsID
                    recordLiveSettingsAudit("applied")
                }
                lastSettingsApplicationMetrics = receipt.metrics
            } catch {
                guard token == settingsWorkerToken, !Task.isCancelled else { return }
                if settings == proposed { settings = lastAcceptedSettings }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func applySettingsIntent(_ proposed: MobileCameraSettings) async throws -> MobileCameraSettingsApplicationReceipt {
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            if settingsDelayNanoseconds > 0 { try await Task.sleep(nanoseconds: settingsDelayNanoseconds) }
            let accepted = proposed.clamped(to: capabilities)
            if let reason = MobileCameraExposurePolicy(settings: accepted, capabilities: capabilities).validationError {
                throw MobileCameraError.unsupportedMode(reason)
            }
            capabilities.photoDimensions = capabilities.rawFormatDimensions[accepted.rawFormat] ?? []
            regressionAcceptedRevision &+= 1
            let revision = regressionAcceptedRevision
            if nativeSettingsDelayNanoseconds == 0 {
                applyRegressionNativeSettings(accepted, revision: revision)
            } else {
                regressionPendingNative = (accepted, revision)
                isApplyingNativeSettings = true
                startRegressionNativeWorker()
            }
            actualRAWDimensions = nil
            refreshRegressionZoom()
            if let data = try? JSONEncoder().encode(accepted) { preferences.set(data, forKey: "FilmSim.camera.settings") }
            return .init(settings: accepted, backendRevision: revision, deviceID: selectedLensID,
                metrics: .init(rawFormat: accepted.rawFormat.rawValue, dimensionsID: accepted.photoDimensionsID,
                    quality: accepted.rawFormat == .appleProRAW && accepted.mode == .auto && accepted.whiteBalanceAuto ? "quality" : "speed",
                    legacyReplay: false, queueMilliseconds: 0, applyMilliseconds: 0, acknowledgementMilliseconds: 0, setters: .init()),
                nativeAcknowledged: nativeSettingsDelayNanoseconds == 0)
        }
        #endif
        errorMessage = nil
        return try await backend.submitSettings(proposed)
    }

    func setFocusAndMeter(normalized point: CGPoint) async {
        invalidateExposurePreparation()
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { return }
        #endif
        await backend.focusAndMeter(at: point)
    }

    func lockFocusAndExposure() async {
        invalidateExposurePreparation()
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { isFocusLocked = true; isFocusExposureLocked = mode == .auto; return }
        #endif
        await backend.setFocusExposureLocked(true)
    }
    func unlockFocusAndExposure() async {
        invalidateExposurePreparation()
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { isFocusLocked = false; isFocusExposureLocked = false; return }
        #endif
        await backend.setFocusExposureLocked(false)
    }
    func selectPhotoDimensions(_ id: String) async {
        requestPhotoDimensions(id)
        await settingsApplicationTask?.value
    }
    func selectRAWFormat(_ value: MobileCameraRAWFormat) async {
        requestRAWFormat(value)
        await settingsApplicationTask?.value
    }
    func waitForCaptureConfiguration() async throws {
        flushLiveSettings()
        while let task = settingsApplicationTask { await task.value }
        try Task.checkCancellation()
        guard state == .running else { throw MobileCameraError.notReady }
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls { return }
        #endif
        try await backend.waitForCaptureResources()
    }
    func requestPhotoDimensions(_ id: String) {
        guard availablePhotoDimensions.contains(where: { $0.id == id }) else { return }
        selectedPhotoDimensionsID = id
        if captureRoute.isRAW {
            rememberedDimensions[rawFormat.rawValue] = id
            preferences.set(rememberedDimensions, forKey: "FilmSim.camera.dimensionsByRAWFormat")
        }
        invalidateExposurePreparation()
        cancelLiveSettingsSubmission()
        enqueueSettingsApplication()
    }
    func requestRAWFormat(_ value: MobileCameraRAWFormat) {
        guard captureRoute.isRAW, capabilities.rawFormats.contains(value) else { return }
        rawFormat = value
        invalidateExposurePreparation()
        cancelLiveSettingsSubmission()
        enqueueSettingsApplication()
    }

    #if DEBUG
    /// The real pre-shutter exposure gate, without an intent, shutter or Photos
    /// request. Capture itself invokes this once inside the backend.
    func prepareExposureForCapture() async throws -> MobileCameraExposureSnapshot {
        guard !isCaptureInProgress, !isNoPhotoExposurePreparationInProgress else { throw MobileCameraError.notReady }
        isNoPhotoExposurePreparationInProgress = true
        defer { isNoPhotoExposurePreparationInProgress = false }
        let request = makeCaptureRequest()
        try await waitForCaptureConfiguration()
        guard request.generation == captureRequestGeneration else { throw CancellationError() }
        #if targetEnvironment(simulator)
        guard !regressionControls else { throw MobileCameraError.notReady }
        #endif
        return try await backend.prepareExposureForCapture(settings: request.settings)
    }

    func exposureSnapshot() async -> MobileCameraExposureSnapshot { await backend.exposureSnapshot() }
    func captureTrace() async -> MobileCameraCaptureTrace? { await backend.lastCaptureTrace() }

    /// Same-binary legacy execution-path comparison. Never captures a photo.
    func benchmarkCaptureConfiguration(format: MobileCameraRAWFormat, dimensionsID: String,
                                       legacyReplay: Bool) async throws -> MobileCameraSettingsApplicationMetrics {
        try await waitForCaptureConfiguration()
        #if targetEnvironment(simulator)
        guard !regressionControls else { throw MobileCameraError.notReady }
        #endif
        let before = await backend.resourcePreparationMetrics()
        let startedAt = ProcessInfo.processInfo.systemUptime
        var requested = settings
        requested.rawFormat = format; requested.photoDimensionsID = dimensionsID
        settings = requested
        settingsIntents.enqueue(requested)
        let intent = settingsIntents.takeLatest()!
        settingsRequestVersion = intent.version
        isApplyingSettings = true
        defer { isApplyingSettings = false }
        var receipt = try await backend.applySettings(requested, legacyReplay: legacyReplay)
        lastAcceptedSettings = receipt.settings; settings = receipt.settings
        acceptedBackendRevision = max(acceptedBackendRevision, receipt.backendRevision)
        settingsSubmittedVersion = intent.version; settingsAppliedVersion = intent.version
        appliedSettingsRevision = receipt.backendRevision
        appliedRAWFormat = receipt.settings.rawFormat; appliedPhotoDimensionsID = receipt.settings.photoDimensionsID
        try await backend.waitForCaptureResources()
        let after = await backend.resourcePreparationMetrics()
        receipt.metrics.readyMilliseconds = (ProcessInfo.processInfo.systemUptime-startedAt)*1_000
        receipt.metrics.preparationCalls = after.calls - before.calls
        receipt.metrics.preparationMilliseconds = after.calls > before.calls ? after.milliseconds : nil
        receipt.metrics.preparedSettingsCount = after.preparedCount
        lastSettingsApplicationMetrics = receipt.metrics
        return receipt.metrics
    }
    #endif
    func setCaptureRotationAngle(_ angle: CGFloat) {
        if angle.isFinite { captureRotationAngle = angle }
    }

    /// Called synchronously by the shutter button, before its Task can yield.
    /// Later edits invalidate this request instead of silently changing its photo.
    func makeCaptureRequest() -> CaptureRequest {
        flushLiveSettings()
        return .init(id: UUID(), settings: settings, version: settingsRequestVersion,
                     rotationAngle: captureRotationAngle, generation: captureRequestGeneration)
    }

    func capture(saveToPhotos: Bool) async throws -> MobileStagedCapture {
        let request = makeCaptureRequest()
        return try await capture(request: request, saveToPhotos: saveToPhotos)
    }

    func capture(request: CaptureRequest, saveToPhotos: Bool) async throws -> MobileStagedCapture {
        try await captureForReview(request: request, saveToPhotos: saveToPhotos).capture
    }

    /// Review path: returns the durable staged original plus the actual Bayer
    /// proxy for that same accepted attempt. Diagnostics keep the projection
    /// above, so they never depend on the optional proxy.
    func captureForReview(request: CaptureRequest, saveToPhotos: Bool) async throws -> MobileCaptureResult {
        do {
            return try await captureInternal(request: request, saveToPhotos: saveToPhotos)
        } catch {
            // A failed attempt (including both contract rejections) must not leave
            // a hybrid long-shutter preview frozen under an old still target.
            await backend.resumeHybridPreviewAfterCaptureFailure()
            throw error
        }
    }

    private func captureInternal(request: CaptureRequest, saveToPhotos: Bool) async throws -> MobileCaptureResult {
        guard !isCaptureInProgress, !isNoPhotoExposurePreparationInProgress else { throw MobileCameraError.notReady }
        guard request.generation == captureRequestGeneration else { throw CancellationError() }
        isCaptureInProgress = true
        defer { isCaptureInProgress = false }
        let lifecycle = lifecycleGeneration
        let policy = MobileCameraExposurePolicy(settings: request.settings, capabilities: capabilities)
        // AUTO has no user-fixed exposure contract, even on a fixed-aperture
        // lens. Each staged result additionally contributes that attempt's
        // software-metered numeric components; native automatic ones stay nil.
        let contract = request.settings.mode == .auto ? MobileCaptureExposureContract() :
            MobileCaptureExposureContract(shutterSeconds: policy.automaticShutter ? nil : request.settings.shutterSeconds,
                iso: policy.automaticISO ? nil : request.settings.iso,
                aperture: policy.automaticAperture ? nil : request.settings.aperture)
        lastCaptureWarning = nil
        #if DEBUG
        captureRetryAttemptCount = 0
        captureAttemptIDs = []; captureAttemptFileURLs = []
        lastCaptureExposureMismatch = nil
        #endif
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls, !regressionCaptureReadiness {
            throw MobileCameraError.captureFailed("控件回归模式不会调用相机或保存照片。")
        }
        if regressionCaptureReadiness {
            regressionCaptureAttempts += 1
            regressionFrozenCaptureSettings = request.settings
            regressionFrozenCaptureVersion = request.version
        }
        let previouslyPrepared = regressionCapturePreparedCount
        defer {
            if regressionCaptureReadiness, regressionCapturePreparedCount == previouslyPrepared {
                regressionCaptureCancelledCount += 1
            }
        }
        #endif
        while let task = settingsApplicationTask { await task.value }
        try Task.checkCancellation()
        guard request.generation == captureRequestGeneration else { throw CancellationError() }
        guard state == .running else { throw MobileCameraError.notReady }
        errorMessage = nil
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            return MobileCaptureResult(capture: try await regressionPrepareCapture(request), nativePreview: nil)
        }
        #endif
        // A native ACK can still precede a stale photo on some configurations.
        // Inspect the staged RAW itself; only a failed fixed-component contract
        // receives one immediate retry, with the same immutable user request.
        let first = try await backend.captureForReview(settings: request.settings, saveToPhotos: saveToPhotos,
                                                       rotationAngle: request.rotationAngle)
        recordCaptureAttempt(first.capture)
        guard let reason = contract.rejectionReason(for: first.capture.metadata) else { return first }
        #if DEBUG
        lastCaptureExposureMismatch = reason
        #endif
        // Backend's running state arrives asynchronously at the MainActor. Use
        // synchronous cancellation generations here; capture itself revalidates
        // its native session before issuing any second shutter request.
        try Task.checkCancellation()
        guard lifecycle == lifecycleGeneration, request.generation == captureRequestGeneration else {
            await discardSupersededAttempt(first.capture)
            throw CancellationError()
        }
        #if DEBUG
        captureRetryAttemptCount = 1
        #endif
        let second: MobileCaptureResult
        do {
            second = try await backend.captureForReview(settings: request.settings, saveToPhotos: saveToPhotos,
                                                        rotationAngle: request.rotationAngle)
        } catch is CancellationError {
            // The rejected first attempt was never shown for review; with no
            // review screen to park it in, the cancelled retry discards it.
            await discardSupersededAttempt(first.capture)
            lastCaptureWarning = "自动重试已取消，本次拍摄未保存。"
            throw CancellationError()
        }
        catch {
            await discardSupersededAttempt(first.capture)
            throw MobileCameraError.captureFailed("原片曝光未符合所选参数，自动重试未完成，本次拍摄未保存。\(error.localizedDescription)")
        }
        recordCaptureAttempt(second.capture)
        if let secondReason = contract.rejectionReason(for: second.capture.metadata) {
            #if DEBUG
            lastCaptureExposureMismatch = "首次：\(reason)；重试：\(secondReason)"
            #endif
            await discardSupersededAttempt(first.capture)
            await discardSupersededAttempt(second.capture)
            throw MobileCameraError.captureFailed("两次原片曝光均未符合所选参数，未送入编辑器，本次拍摄未保存。\(secondReason)")
        }
        // The replacement is the only result the user will ever see; the
        // rejected first exposure is deleted instead of archived.
        await discardSupersededAttempt(first.capture)
        return second
    }

    /// Delete a shutter result that no review screen will ever show. Failure is
    /// not allowed to block a valid replacement, and the next library open
    /// deletes any unconfirmed capture that remains.
    private func discardSupersededAttempt(_ capture: MobileStagedCapture) async {
        let root = captureRoot
        do {
            try await Task.detached(priority: .utility) {
                try MobileCaptureStore.discardReview(capture, root: root)
            }.value
        } catch {
            print("FilmSim capture: rejected attempt retained: \(error.localizedDescription)")
        }
    }

    private func recordCaptureAttempt(_ capture: MobileStagedCapture) {
        #if DEBUG
        captureAttemptIDs.append(capture.id)
        captureAttemptFileURLs.append(capture.fileURL)
        #endif
    }

    /// Cancels an unsubmitted shutter request. The backend deliberately ignores
    /// this after capturePhoto has submitted so a complete DNG cannot be lost.
    func cancelExposurePreparation() { invalidateExposurePreparation() }

    /// Called only by the explicit Save action. Retrying an already approved
    /// capture is safe even if an earlier handoff completed its local commit.
    func confirmCapture(_ capture: MobileStagedCapture) async throws -> MobileStagedCapture {
        try await backend.confirmCapture(capture)
    }

    func discardCapture(_ capture: MobileStagedCapture) async throws {
        #if DEBUG && targetEnvironment(simulator)
        if regressionControls {
            regressionDiscardInFlight = true
            defer { regressionDiscardInFlight = false }
            if reviewDiscardDelayNanoseconds > 0 { try await Task.sleep(nanoseconds: reviewDiscardDelayNanoseconds) }
            try await backend.discardCapture(capture)
            return
        }
        #endif
        try await backend.discardCapture(capture)
    }

    private func receive(_ update: MobileCameraUpdate) {
        state = update.state
        isLiveHistogramAvailable = update.histogramAvailable
        if update.state != .running && update.state != .capturing { liveHistogram = nil }
        isWaitingForExposureStability = update.isWaitingForExposureStability
        exposureState = update.exposureSnapshot
        if currentDevice?.uniqueID != update.device?.uniqueID {
            actualWhiteBalanceTemperature = nil
            actualWhiteBalanceTint = nil
        }
        currentDevice = update.device
        position = update.position
        captureRoute = update.captureRoute
        selectedLensID = update.device?.uniqueID ?? selectedLensID
        zoomOptions = update.zoomOptions
        selectedZoomID = update.selectedZoomID
        nativeZoomFactor = update.nativeZoomFactor
        framingZoomFactor = update.framingZoomFactor
        lenses = update.lenses
        capabilities = update.capabilities
        // A late acknowledgement may update measured values, but must not replace a newer
        // slider draft that is still waiting for the next throttled submission.
        isPreparingCaptureResources = update.isPreparingCaptureResources
        isApplyingNativeSettings = update.isApplyingNativeSettings
        appliedSettingsRevision = update.appliedSettingsRevision
        if update.settingsChanged, update.settingsRevision >= acceptedBackendRevision {
            lastAcceptedSettings = update.settings
            acceptedBackendRevision = update.settingsRevision
        }
        if update.appliedSettingsRevision == update.settingsRevision,
           update.appliedSettingsRevision >= submittedBackendRevision,
           submittedDeviceID.isEmpty || submittedDeviceID == update.device?.uniqueID {
            settingsAppliedVersion = settingsSubmittedVersion
            appliedRAWFormat = update.settings.rawFormat; appliedPhotoDimensionsID = update.settings.photoDimensionsID
        }
        if update.settingsChanged, update.settingsRevision >= acceptedBackendRevision, update.requestedSettings == settings {
            settings = update.settings
            if let data = try? JSONEncoder().encode(settings) {
                preferences.set(data, forKey: "FilmSim.camera.settings")
            }
            preferences.set(selectedLensID, forKey: "FilmSim.camera.lensID")
            preferences.set(selectedZoomID, forKey: "FilmSim.camera.zoomID")
            preferences.set(position.rawValue, forKey: "FilmSim.camera.position")
        }
        actualShutterSeconds = update.shutter
        actualISO = update.iso
        actualAperture = update.aperture
        actualExposureBias = update.bias
        actualMeteringOffset = update.offset
        // A stopped/restarting camera can temporarily have no valid gains.
        // Keep the last valid pair for this lens instead of resetting manual WB.
        if let temperature = update.whiteBalanceTemperature, let tint = update.whiteBalanceTint {
            actualWhiteBalanceTemperature = temperature
            actualWhiteBalanceTint = tint
        }
        isFocusExposureLocked = update.focusExposureLocked
        isFocusLocked = update.focusLocked
        actualRAWDimensions = update.actualRAWDimensions
        if let message = update.message { errorMessage = message }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// UI interaction coverage only. No hardware backend is initialized, and
    /// capture is explicitly refused rather than creating substitute pixels.
    static func controlsRegression(preferences: UserDefaults, settingsDelayNanoseconds: UInt64 = 0,
                                   reviewDiscardDelayNanoseconds: UInt64 = 0,
                                   liveSettingsAudit: Bool = false,
                                   nativeSettingsDelayNanoseconds: UInt64 = 0,
                                   captureReadinessRegression: Bool = false,
                                   startupDelayNanoseconds: UInt64 = 0,
                                   simulatedPreview: UIImage? = nil) -> MobileCameraController {
        let value = MobileCameraController(preferences: preferences)
        value.regressionControls = true
        value.settingsDelayNanoseconds = settingsDelayNanoseconds
        value.reviewDiscardDelayNanoseconds = reviewDiscardDelayNanoseconds
        value.regressionLiveSettingsAudit = liveSettingsAudit
        value.nativeSettingsDelayNanoseconds = nativeSettingsDelayNanoseconds
        value.regressionCaptureReadiness = captureReadinessRegression
        value.regressionStartupDelayNanoseconds = startupDelayNanoseconds
        value.lenses = [.init(id: "controls-wide", name: "主摄"), .init(id: "controls-ultra", name: "超广角")]
        value.selectedLensID = "controls-wide"
        value.configureRegressionCapabilities(variable: true)
        if startupDelayNanoseconds > 0 {
            value.settings.mode = .manual
            value.settings.shutterSeconds = 0.125; value.settings.iso = 55; value.settings.aperture = 4
            value.settings.automaticISO = false; value.settings.automaticAperture = false
        }
        value.settings = value.settings.clamped(to: value.capabilities)
        value.refreshRegressionZoom()
        value.lastAcceptedSettings = value.settings
        value.appliedRAWFormat = value.settings.rawFormat; value.appliedPhotoDimensionsID = value.settings.photoDimensionsID
        value.actualAperture = value.settings.aperture; value.actualISO = value.settings.iso
        value.actualShutterSeconds = value.settings.shutterSeconds
        value.actualWhiteBalanceTemperature = value.settings.whiteBalanceAuto ? 4_875 : value.settings.whiteBalanceTemperature
        value.actualWhiteBalanceTint = value.settings.whiteBalanceAuto ? -7.5 : value.settings.whiteBalanceTint
        if startupDelayNanoseconds > 0 {
            value.actualShutterSeconds = 1.0 / 125; value.actualISO = 400; value.actualAperture = 1.8
            value.state = .idle
        } else { value.state = .running }
        if let simulatedPreview {
            value.simulatedPreviewImage = simulatedPreview
            value.settings.mode = .auto
            value.settings.whiteBalanceAuto = false
            value.settings.whiteBalanceTemperature = 5_600
            value.settings.whiteBalanceTint = 0
            value.settings.shutterSeconds = 1.0 / 320
            value.settings.iso = 320
            value.settings.aperture = 4
            value.settings.exposureBias = 0
            value.actualShutterSeconds = 1.0 / 320
            value.actualISO = 320
            value.actualAperture = 4
            value.actualExposureBias = 0
            value.actualWhiteBalanceTemperature = 5_600
            value.actualWhiteBalanceTint = 0
            value.selectedLensID = "controls-wide"
            value.refreshRegressionZoom()
        }
        return value
    }

    private func applyRegressionNativeSettings(_ accepted: MobileCameraSettings, revision: UInt64) {
        actualShutterSeconds = accepted.shutterSeconds; actualISO = accepted.iso
        if regressionCaptureReadiness, accepted.mode == .shutterPriority, accepted.automaticISO {
            // Explicitly model the real S preview limitation for the mode-change
            // invariant. It is a display readback, never simulated capture EXIF.
            actualShutterSeconds = min(actualShutterSeconds, 1.0 / 15)
        }
        actualAperture = accepted.aperture; actualExposureBias = accepted.exposureBias; actualMeteringOffset = 0
        actualWhiteBalanceTemperature = accepted.whiteBalanceAuto ? 4_875 : accepted.whiteBalanceTemperature
        actualWhiteBalanceTint = accepted.whiteBalanceAuto ? -7.5 : accepted.whiteBalanceTint
        appliedSettingsRevision = revision
        isApplyingNativeSettings = revision != regressionAcceptedRevision
        if revision >= submittedBackendRevision {
            settingsAppliedVersion = settingsSubmittedVersion
            appliedRAWFormat = accepted.rawFormat; appliedPhotoDimensionsID = accepted.photoDimensionsID
            if nativeSettingsDelayNanoseconds > 0 { recordLiveSettingsAudit("applied") }
        }
    }

    private func startRegressionNativeWorker() {
        guard regressionNativeTask == nil else { return }
        let token = regressionNativeToken
        regressionNativeTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.regressionNativeToken == token { self.regressionNativeTask = nil } }
            while let next = self.regressionPendingNative {
                self.regressionPendingNative = nil
                do { try await Task.sleep(nanoseconds: self.nativeSettingsDelayNanoseconds) }
                catch { return }
                guard token == self.regressionNativeToken, self.state == .running, !Task.isCancelled else { return }
                self.applyRegressionNativeSettings(next.settings, revision: next.revision)
            }
        }
    }

    /// Exercises the production shutter/frozen-draft/cancel path, stopping at the
    /// final readiness boundary. It never creates a DNG, session or Photos job.
    private func regressionPrepareCapture(_ request: CaptureRequest) async throws -> MobileStagedCapture {
        while settingsAppliedVersion < request.version || isApplyingNativeSettings {
            try Task.checkCancellation()
            guard request.generation == captureRequestGeneration, state == .running else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard request.generation == captureRequestGeneration, state == .running else { throw CancellationError() }
        regressionPreparedCaptureSettings = request.settings
        regressionPreparedCaptureVersion = request.version
        regressionCapturePreparedCount += 1
        throw CancellationError() // Deliberately stop before any shutter/handoff.
    }
    private func configureRegressionCapabilities(variable: Bool) {
        let small = MobileCameraPhotoDimensions(width: 4_032, height: 3_024)
        let large = MobileCameraPhotoDimensions(width: 8_064, height: 6_048)
        var c = MobileCameraCapabilities()
        c.supportsRAW = true; c.supportsCustomExposure = true; c.manualWhiteBalance = true
        c.variableAperture = variable; c.apertureRange = variable ? 1.48...4 : 2.2...2.2
        c.apertureStops = variable ? [1.48, 1.8, 2.8, 4] : [2.2]
        c.rawFormats = variable ? [.bayer, .appleProRAW] : [.bayer]
        c.rawFormatDimensions = [.bayer: [small]]
        if variable { c.rawFormatDimensions[.appleProRAW] = [large, small] }
        c.photoDimensions = c.rawFormatDimensions[rawFormat] ?? [small]
        c.nativeAperturePriority = variable; c.nativeShutterPriority = true
        c.exposureSupport = .init(aperturePriorityAutoISO: variable, aperturePriorityFixedISO: variable,
            shutterPriorityAutoApertureAutoISO: variable, shutterPriorityFixedApertureAutoISO: true,
            shutterPriorityAutoApertureFixedISO: variable, manual: true,
            aperturePriorityFixedISONative: false, shutterPriorityAutoApertureFixedISONative: false,
            aperturePriorityMeteredShutter: variable, shutterPriorityMeteredAperture: variable)
        c.supportedFlashModes = [.off, .auto, .on]; c.flashAvailable = true
        c.resolutionNotice = "仅验证控件，不调用真实相机；实际 RAW 分辨率需真机验证。"
        capabilities = c
    }
    private func refreshRegressionZoom() {
        zoomOptions = MobileCameraZoom.options(devices: [
            .init(id: "controls-ultra", displayFactor: 0.5, isMain: false, secondaryNativeFactors: [1.7837837934]),
            .init(id: "controls-wide", displayFactor: 1, isMain: true, secondaryNativeFactors: [2], canUseNativeZoom: true)
        ], format: settings.rawFormat)
        if !zoomOptions.contains(where: { $0.id == selectedZoomID && $0.lensID == selectedLensID }) {
            selectedZoomID = zoomOptions.first { $0.lensID == selectedLensID && $0.framingZoomFactor == 1 && $0.nativeZoomFactor == 1 }?.id ?? ""
        }
        nativeZoomFactor = selectedZoom?.nativeZoomFactor ?? 1
        framingZoomFactor = selectedZoom?.framingZoomFactor ?? 1
    }
    #endif
}
