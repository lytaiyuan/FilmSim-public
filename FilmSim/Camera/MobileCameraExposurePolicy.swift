import Foundation

/// Each flag describes a tuple checked against the active capture format.
/// A fixed-aperture S tuple may use the app's bounded auto-ISO meter.
struct MobileCameraExposureSupport: Sendable {
    var aperturePriorityAutoISO = false
    var aperturePriorityFixedISO = false
    var shutterPriorityAutoApertureAutoISO = false
    var shutterPriorityFixedApertureAutoISO = false
    var shutterPriorityAutoApertureFixedISO = false
    var manual = false
    var aperturePriorityFixedISONative = false
    var shutterPriorityAutoApertureFixedISONative = false
    var aperturePriorityMeteredShutter = false
    var shutterPriorityMeteredAperture = false
}

/// RAW pixel format and requested dimensions are per-photo descriptors. They
/// do not require resetting an unchanged exposure or white-balance controller.
struct MobileCameraSettingsChangePlan {
    let applyExposure: Bool
    let applyWhiteBalance: Bool
    let captureDescriptorChanged: Bool

    init(previous: MobileCameraSettings, next: MobileCameraSettings, forceNative: Bool = false) {
        applyExposure = forceNative || previous.mode != next.mode || previous.aperture != next.aperture ||
            previous.shutterSeconds != next.shutterSeconds || previous.iso != next.iso ||
            previous.automaticISO != next.automaticISO || previous.automaticAperture != next.automaticAperture
        applyWhiteBalance = forceNative || previous.whiteBalanceAuto != next.whiteBalanceAuto ||
            (!next.whiteBalanceAuto && (previous.whiteBalanceTemperature != next.whiteBalanceTemperature || previous.whiteBalanceTint != next.whiteBalanceTint))
        captureDescriptorChanged = previous.rawFormat != next.rawFormat || previous.photoDimensionsID != next.photoDimensionsID ||
            previous.mode != next.mode || previous.whiteBalanceAuto != next.whiteBalanceAuto
    }
}

struct MobileCameraSettingsIntent: Sendable {
    let version: UInt64
    let settings: MobileCameraSettings
}

struct MobileCameraSettingsIntentQueue {
    private(set) var requestedVersion: UInt64 = 0
    private(set) var coalescedCount: UInt64 = 0
    private var pending: MobileCameraSettingsIntent?
    mutating func enqueue(_ settings: MobileCameraSettings) {
        requestedVersion &+= 1
        if pending != nil { coalescedCount &+= 1 }
        pending = .init(version: requestedVersion, settings: settings)
    }
    mutating func takeLatest() -> MobileCameraSettingsIntent? {
        let result = pending; pending = nil
        return result
    }
    mutating func discardPending() { pending = nil }
}

/// One leading native command may be superseded by one newer native target
/// before its ACK. Further slider input replaces a single pending target.
struct MobileCameraNativeSettingsWindow {
    private(set) var inFlight: Set<UInt64> = []
    private(set) var pendingRevision: UInt64?
    mutating func enqueue(_ revision: UInt64) { pendingRevision = revision }
    mutating func takeNext() -> UInt64? {
        guard inFlight.count < 2, let revision = pendingRevision else { return nil }
        pendingRevision = nil; inFlight.insert(revision)
        return revision
    }
    mutating func acknowledge(_ revision: UInt64) { inFlight.remove(revision) }
    mutating func reset() { self = .init() }
}

enum MobileCameraCaptureSelection {
    static func dimensionsID(currentID: String?, supported: [MobileCameraPhotoDimensions], rememberedID: String?) -> String? {
        let valid = MobileCameraPhotoDimensions.ordered(supported)
        if let rememberedID, valid.contains(where: { $0.id == rememberedID }) { return rememberedID }
        if let currentID, valid.contains(where: { $0.id == currentID }) { return currentID }
        return valid.last?.id
    }
}

struct MobileCameraSettingsSetterCounts: Codable, Sendable {
    var exposure = 0
    var whiteBalance = 0
    var bias = 0
    var zoom = 0
    var configurationLocks = 0
    func subtracting(_ old: Self) -> Self {
        .init(exposure: exposure - old.exposure, whiteBalance: whiteBalance - old.whiteBalance,
              bias: bias - old.bias, zoom: zoom - old.zoom, configurationLocks: configurationLocks - old.configurationLocks)
    }
}

struct MobileCameraSettingsApplicationMetrics: Codable, Sendable {
    var requestedAt = Date()
    var rawFormat: String
    var dimensionsID: String?
    var quality: String
    var legacyReplay: Bool
    var queueMilliseconds: Double
    var applyMilliseconds: Double
    var acknowledgementMilliseconds: Double
    var readyMilliseconds: Double?
    var preparationMilliseconds: Double?
    var preparationCalls = 0
    var preparedSettingsCount = 0
    var setters: MobileCameraSettingsSetterCounts
}

struct MobileCameraSettingsApplicationReceipt: Sendable {
    let settings: MobileCameraSettings
    let backendRevision: UInt64
    var deviceID: String = ""
    var metrics: MobileCameraSettingsApplicationMetrics
    var nativeAcknowledged = true
}

enum MobileCameraExposureMutation {
    case mode(MobileCameraMode), shutter(Double), aperture(Float), iso(Float)
    case automaticISO(Bool), automaticAperture(Bool), exposureBias(Float)
}

struct MobileCameraExposurePolicy {
    let settings: MobileCameraSettings
    let capabilities: MobileCameraCapabilities

    private var mode: MobileCameraMode { settings.mode }
    private var support: MobileCameraExposureSupport { capabilities.exposureSupport }
    var automaticShutter: Bool { mode == .auto || mode == .aperturePriority }
    var automaticISO: Bool { mode == .auto || (mode != .manual && settings.automaticISO) }
    var automaticAperture: Bool {
        capabilities.variableAperture && (mode == .auto || (mode == .shutterPriority && settings.automaticAperture))
    }
    var canAdjustShutter: Bool { mode == .shutterPriority || mode == .manual }
    var canAdjustAperture: Bool { capabilities.variableAperture && mode != .auto && !automaticAperture }
    var canAdjustISO: Bool { mode != .auto && !automaticISO }
    var isManualShutterPriority: Bool { mode == .shutterPriority && !automaticISO && !automaticAperture }
    var canAdjustExposureBias: Bool { mode != .manual && !isManualShutterPriority }

    func strategy(nativeISOAutomatic: Bool = true) -> MobileCameraExposureStrategy {
        switch mode {
        case .auto: return .nativeAutomatic
        case .manual: return .fixed
        case .aperturePriority:
            return !automaticISO && !support.aperturePriorityFixedISONative ? .softwareShutter : .nativeAutomatic
        case .shutterPriority:
            if isManualShutterPriority { return .fixed }
            if !automaticISO && automaticAperture && !support.shutterPriorityAutoApertureFixedISONative { return .softwareAperture }
            if automaticISO && !automaticAperture && !nativeISOAutomatic { return .softwareISO }
            return .nativeAutomatic
        }
    }

    var automaticISOAvailable: Bool {
        switch mode {
        case .auto: true
        case .manual: false
        case .aperturePriority: support.aperturePriorityAutoISO
        case .shutterPriority:
            support.shutterPriorityAutoApertureAutoISO || support.shutterPriorityFixedApertureAutoISO
        }
    }
    var fixedISOAvailable: Bool {
        switch mode {
        case .auto: false
        case .manual: true
        case .aperturePriority: support.aperturePriorityFixedISO
        case .shutterPriority: support.manual || support.shutterPriorityAutoApertureFixedISO
        }
    }
    var automaticApertureAvailable: Bool {
        guard capabilities.variableAperture else { return false }
        switch mode {
        case .auto: return true
        case .shutterPriority:
            return automaticISO ? support.shutterPriorityAutoApertureAutoISO : support.shutterPriorityAutoApertureFixedISO
        default: return false
        }
    }
    var fixedApertureAvailable: Bool {
        switch mode {
        case .auto: false
        case .manual, .aperturePriority: true
        case .shutterPriority: automaticISO ? support.shutterPriorityFixedApertureAutoISO : support.manual
        }
    }
    var canToggleISOAutomatic: Bool {
        (mode == .aperturePriority || mode == .shutterPriority) && automaticISOAvailable && fixedISOAvailable
    }
    var canToggleApertureAutomatic: Bool {
        mode == .shutterPriority && capabilities.variableAperture && automaticApertureAvailable && fixedApertureAvailable
    }

    static func disabledReason(for mode: MobileCameraMode, capabilities c: MobileCameraCapabilities) -> String? {
        guard c.supportsRAW || c.supportsJPEG else { return "此镜头暂不支持拍摄。" }
        if mode != .auto, !c.supportsCustomExposure { return "此镜头不支持手动曝光。" }
        if mode == .aperturePriority {
            if !c.variableAperture { return "此镜头为固定光圈，无法使用 A 档。" }
            if !c.nativeAperturePriority && !c.exposureSupport.aperturePriorityFixedISO { return "当前镜头或系统不支持光圈优先。" }
        }
        return nil
    }

    var validationError: String? {
        if let reason = Self.disabledReason(for: mode, capabilities: capabilities) { return reason }
        switch mode {
        case .auto: return nil
        case .manual: return support.manual ? nil : "当前镜头不支持这组 M 档参数。"
        case .aperturePriority:
            return (automaticISO ? support.aperturePriorityAutoISO : support.aperturePriorityFixedISO)
                ? nil : "当前镜头不支持这组 A 档光圈与 ISO 设置。"
        case .shutterPriority:
            if isManualShutterPriority { return support.manual ? nil : "当前镜头不支持固定快门与 ISO 的 S 档组合。" }
            let available = automaticISO
                ? (automaticAperture ? support.shutterPriorityAutoApertureAutoISO : support.shutterPriorityFixedApertureAutoISO)
                : support.shutterPriorityAutoApertureFixedISO
            return available ? nil : "当前镜头不支持这组 S 档自动参数组合。"
        }
    }

    func applying(_ mutation: MobileCameraExposureMutation) throws -> MobileCameraSettings {
        var next = settings
        switch mutation {
        case .mode(let value):
            if let reason = Self.disabledReason(for: value, capabilities: capabilities) { throw MobileCameraError.unsupportedMode(reason) }
            next.mode = value
            switch value {
            case .auto: next.automaticISO = true; next.automaticAperture = capabilities.variableAperture
            case .aperturePriority:
                next.automaticAperture = false
                next.automaticISO = support.aperturePriorityAutoISO
            case .shutterPriority:
                if capabilities.variableAperture && support.shutterPriorityAutoApertureAutoISO {
                    next.automaticISO = true; next.automaticAperture = true
                } else if support.shutterPriorityFixedApertureAutoISO {
                    next.automaticISO = true; next.automaticAperture = false
                } else {
                    next.automaticISO = false; next.automaticAperture = capabilities.variableAperture
                }
            case .manual: next.automaticISO = false; next.automaticAperture = false; next.exposureBias = 0
            }
        case .shutter(let value):
            guard canAdjustShutter else { throw unavailable("当前档位的快门由相机自动控制，请显式选择 S 或 M 档。") }
            next.shutterSeconds = value
        case .aperture(let value):
            guard canAdjustAperture else { throw unavailable("当前光圈为自动或固定镜头，不可调节。") }
            next.aperture = value
        case .iso(let value):
            guard canAdjustISO else { throw unavailable("当前 ISO 为自动，请先选择固定 ISO。") }
            next.iso = value
        case .automaticISO(let value):
            guard mode == .aperturePriority || mode == .shutterPriority,
                  value ? automaticISOAvailable : fixedISOAvailable else { throw unavailable("当前档位或参数组合不支持这个 ISO 选项。") }
            next.automaticISO = value
            if mode == .shutterPriority {
                if !value {
                    next.automaticAperture = capabilities.variableAperture && support.shutterPriorityAutoApertureFixedISO
                } else if next.automaticAperture && !support.shutterPriorityAutoApertureAutoISO {
                    next.automaticAperture = false
                }
            }
        case .automaticAperture(let value):
            guard mode == .shutterPriority, capabilities.variableAperture,
                  value ? automaticApertureAvailable : fixedApertureAvailable else { throw unavailable("当前档位或参数组合不支持这个光圈选项。") }
            next.automaticAperture = value
        case .exposureBias(let value):
            guard canAdjustExposureBias else { throw unavailable("当前档位 EV 仅显示测光，不改变曝光参数。") }
            next.exposureBias = value
        }
        next = next.clamped(to: capabilities)
        if let reason = Self(settings: next, capabilities: capabilities).validationError { throw unavailable(reason) }
        return next
    }

    /// A mutation that turns an automatically managed component into a fixed one
    /// must start from the device's current reading. Shutter/ISO are inherited in
    /// the controller; aperture is covered here because fixing ISO can also
    /// implicitly fix the aperture (a fixed-ISO S tuple may not be supported with
    /// auto aperture).
    static func inheritingFixedAperture(previous: MobileCameraSettings, next: MobileCameraSettings,
                                        actualAperture: Float?, capabilities: MobileCameraCapabilities) -> MobileCameraSettings {
        let before = MobileCameraExposurePolicy(settings: previous, capabilities: capabilities)
        let after = MobileCameraExposurePolicy(settings: next, capabilities: capabilities)
        guard before.automaticAperture, !after.automaticAperture,
              let actualAperture, actualAperture.isFinite, actualAperture > 0,
              capabilities.apertureRange.lowerBound > 0,
              capabilities.apertureRange.upperBound >= capabilities.apertureRange.lowerBound else { return next }
        var result = next
        result.aperture = MobileCameraExposure.clamp(actualAperture, to: capabilities.apertureRange)
        return result.clamped(to: capabilities)
    }

    static func settingsAfterLensChange(_ settings: MobileCameraSettings,
                                        capabilities: MobileCameraCapabilities) -> MobileCameraSettings {
        var result = settings
        if result.mode == .aperturePriority && !capabilities.variableAperture { result.mode = .auto }
        return result.clamped(to: capabilities)
    }

    private func unavailable(_ reason: String) -> MobileCameraError { .unsupportedMode(reason) }
}

enum MobileCameraExposureStrategy: String, Codable, Sendable {
    case nativeAutomatic, softwareShutter, softwareAperture, softwareISO, fixed
    var isSoftware: Bool { self == .softwareShutter || self == .softwareAperture || self == .softwareISO }
}

/// Device readbacks, not a claim that polling provides sensor frame timestamps.
struct MobileCameraExposureSnapshot: Codable, Sendable {
    var startupStartedUptime: Double?
    var startupStreamRunningUptime: Double?
    var startupSettingsSubmittedUptime: Double?
    var startupNativeAcknowledgementUptime: Double?
    var startupReadyUptime: Double?
    var startupSettingsRevision: UInt64?
    var mode: MobileCameraMode = .auto
    var strategy: MobileCameraExposureStrategy = .nativeAutomatic
    var settingsRevision: UInt64 = 0
    var actualShutterSeconds: Double?
    var actualISO: Float?
    var actualAperture: Float?
    var exposureBias: Float?
    var targetOffset: Float?
    var activeMaxExposureDuration: Double?
    var activeVideoMinFrameDuration: Double?
    var activeVideoMaxFrameDuration: Double?
    var isAdjustingExposure = false
    var autoVideoFrameRateEnabled: Bool?
    var nativeAutomaticISO: Bool?
    var nativeAutomaticShutter: Bool?
    var nativeAutomaticAperture: Bool?
    var pendingSetter = false
    var sampleSequence: UInt64 = 0
    var sampleAgeSeconds: Double?
    var elapsedSeconds: Double = 0
    var isStable = false
    var isReadyForCapture = false
    var readinessReason: String?
    var nativeSettingsSubmissions: UInt64 = 0
    var nativeSettingsAcknowledgements: UInt64 = 0
    var lastNativeSubmissionRevision: UInt64 = 0
    var lastNativeAcknowledgementRevision: UInt64 = 0
    var lastNativeSubmissionUptime: Double?
    var lastNativeAcknowledgementUptime: Double?
    var pendingNativeSettingsCount = 0
    var settingsSyncDeviceSeconds: Double?
    var settingsSyncSessionSeconds: Double?
    var settingsSyncHostSeconds: Double?
    var settingsSyncFutureSeconds: Double?
    var settingsFramePending = false
    var softwareMeterCommandID: String?
    var softwareMeterGeneration: UInt64 = 0
    var softwareMeterRetirements: UInt64 = 0
    var unbatchedExposureCommandCount = 0
    var unbatchedWhiteBalanceCommandCount = 0
    var unbatchedCommandRetirements: UInt64 = 0
    var directSettingsFenceSessionSeconds: Double?
    var directSettingsFenceHostSeconds: Double?
    var deliveredFrameSessionSeconds: Double?
    var deliveredFrameHostSeconds: Double?
    var deliveredFrameWidth: Int?
    var deliveredFrameHeight: Int?
    var deliveredFrameCount: UInt64 = 0
    var frameDeliveryGeneration: UInt64 = 0
    var previewSizedFrameOutput = false
    var deliveredFrameGateEnabled = false
    var lastExposureSetter: String?
    var atLimit = false
    var fixedParametersMatch = false
    var previewExposureLimited = false
    var usesHybridLongShutter = false
    var predictedStillISO: Float?
    var previewNativeISO: Float?
    var hybridStillISOFrozen = false
    var notice: String?
}

/// A getter is consumed at most once per physically possible integration/frame
/// interval, after the preceding setter's first-buffer ACK. KVO can announce a
/// changed meter sooner; an unchanged scene still becomes eligible after the
/// quiet window. Neither path invents a sensor frame timestamp.
struct MobileCameraMeterSampleGate {
    private(set) var lastConsumedAt = -Double.infinity
    private(set) var acknowledgedAt = -Double.infinity
    mutating func acknowledge(at time: Double) { acknowledgedAt = time }
    mutating func reset() { self = .init() }
    mutating func consume(now: Double, frameDuration: Double, pendingSetter: Bool) -> Bool {
        guard now.isFinite, frameDuration.isFinite, frameDuration > 0, !pendingSetter else { return false }
        let interval = max(1.0 / 60, frameDuration)
        guard now - acknowledgedAt >= interval * 2, now - lastConsumedAt >= interval else { return false }
        lastConsumedAt = now
        return true
    }
}

struct MobileCameraFrameDeliveryState {
    private(set) var generation: UInt64 = 0
    private(set) var count: UInt64 = 0
    private(set) var latestSeconds: Double?
    mutating func reset() { generation &+= 1; latestSeconds = nil }
    mutating func observe(seconds: Double, generation received: UInt64) -> Bool {
        guard received == generation, seconds.isFinite,
              latestSeconds.map({ seconds >= $0 }) ?? true else { return false }
        latestSeconds = seconds; count &+= 1
        return true
    }
}

struct MobileCameraExposureStabilityTracker {
    private var anchor: MobileCameraExposureSnapshot?
    private var stableSince: Double?
    private var observations = 0

    mutating func observe(_ value: MobileCameraExposureSnapshot, now: Double, frameDuration: Double) -> Bool {
        let valid = value.actualShutterSeconds.map { $0.isFinite && $0 > 0 } == true &&
            value.actualISO.map { $0.isFinite && $0 > 0 } == true &&
            value.actualAperture.map { $0.isFinite && $0 > 0 } == true
        let metered = value.strategy == .fixed || value.targetOffset.map { $0.isFinite && (abs($0) <= 0.15 || value.atLimit) } == true
        guard valid, value.fixedParametersMatch, !value.pendingSetter, metered,
              !(value.strategy == .nativeAutomatic && value.isAdjustingExposure) else {
            anchor = nil; stableSince = nil; observations = 0
            return false
        }
        let unchanged: Bool
        if let anchor {
            unchanged = abs(log2(value.actualShutterSeconds! / anchor.actualShutterSeconds!)) <= 0.08 &&
                abs(log2(Double(value.actualISO! / anchor.actualISO!))) <= 0.08 &&
                abs(2 * log2(Double(value.actualAperture! / anchor.actualAperture!))) <= 0.08
        } else { unchanged = false }
        if !unchanged { anchor = value; stableSince = now; observations = 1 } else { observations += 1 }
        return observations >= 2 && now - (stableSince ?? now) >= max(0.08, frameDuration)
    }
}

enum MobileCameraExposureTiming {
    static func hybridPreviewShutter(settings: MobileCameraSettings, activeMaximum: Double?, baselineFrame: Double?,
                                     range: ClosedRange<Double>) -> Double? {
        guard usesSoftwareISO(settings: settings, activeMaximum: activeMaximum, baselineFrame: baselineFrame) else { return nil }
        let limits = [activeMaximum, baselineFrame].compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
        guard let limit = limits.min() else { return nil }
        return MobileCameraExposure.clamp(min(settings.shutterSeconds, limit), to: range)
    }

    static func hybridStillISO(previewISO: Float, previewShutter: Double, requestedShutter: Double,
                               range: ClosedRange<Float>) -> (iso: Float, limited: Bool)? {
        guard previewISO.isFinite, previewISO > 0, previewShutter.isFinite, previewShutter > 0,
              requestedShutter.isFinite, requestedShutter > 0 else { return nil }
        let iso = Double(previewISO) * previewShutter / requestedShutter
        guard iso.isFinite, iso > 0 else { return nil }
        return (Float(min(Double(range.upperBound), max(Double(range.lowerBound), iso))),
                iso < Double(range.lowerBound) || iso > Double(range.upperBound))
    }

    static func failedCommandIDs(owners: [UUID: UInt64], failedRevisions: Set<UInt64>) -> Set<UUID> {
        Set(owners.compactMap { failedRevisions.contains($0.value) ? $0.key : nil })
    }

    static func deliveredFrameAvailable(syncSessionSeconds: Double?, deliveredSessionSeconds: Double?) -> Bool {
        guard let deliveredSessionSeconds, deliveredSessionSeconds.isFinite else { return false }
        guard let syncSessionSeconds else { return true }
        // Correlated clocks can differ by sub-microsecond rounding. This
        // tolerance cannot admit a prior sensor frame (tens of milliseconds).
        return syncSessionSeconds.isFinite && deliveredSessionSeconds + 0.000_001 >= syncSessionSeconds
    }

    static func usesSoftwareISO(settings: MobileCameraSettings, activeMaximum: Double?, baselineFrame: Double?) -> Bool {
        guard settings.mode == .shutterPriority, settings.automaticISO, !settings.automaticAperture else { return false }
        let limits = [activeMaximum, baselineFrame].compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
        guard let limit = limits.min() else { return false }
        return settings.shutterSeconds > limit + 0.000_001
    }

    static func retireUnbatchedCommands(_ owners: Set<UUID>, pending: inout Set<UUID>) -> Int {
        let count = pending.intersection(owners).count
        pending.subtract(owners)
        return count
    }

    static func frameTimeAvailable(syncHostSeconds: Double?, nowHostSeconds: Double) -> Bool {
        guard let syncHostSeconds else { return true }
        return syncHostSeconds.isFinite && nowHostSeconds.isFinite && nowHostSeconds >= syncHostSeconds
    }

    static func retireSoftwareMeter(_ command: UUID?, pending: inout Set<UUID>) -> Bool {
        guard let command else { return false }
        return pending.remove(command) != nil
    }

    static func shouldRetryCaptureSettings(requiresResynchronization: Bool, hasNativeBatch: Bool,
                                          hasPendingBatch: Bool, matchesDesired: Bool) -> Bool {
        requiresResynchronization && !hasNativeBatch && !hasPendingBatch && matchesDesired
    }

    static func captureAcknowledgementTimeout(exposureSeconds: Double) -> Double {
        // Maximum wait, never a minimum delay: the native ACK completes the
        // shutter barrier immediately. Allow sensor/iris callbacks and the
        // bounded leading/trailing native targets to finish on real hardware.
        min(20, max(3, (exposureSeconds.isFinite ? max(0, exposureSeconds) : 0) * 4 + 1))
    }

    /// Last-resort watchdog for a shutter that AVFoundation already accepted.
    /// It is deliberately longer than every acknowledgement timeout: a healthy
    /// capture completes far earlier, and a lost final callback must not leave
    /// the camera permanently busy. Long integrations extend the allowance.
    static func captureCompletionTimeout(exposureSeconds: Double) -> Double {
        min(60, max(10, (exposureSeconds.isFinite ? max(0, exposureSeconds) : 0) * 3 + 8))
    }

    /// Readiness is about the acknowledged legal command, not whether preview
    /// AE has reached a target or a quantized getter equals the requested value.
    static func captureReady(settings: MobileCameraSettings = .init(), latestAcknowledged: Bool, pendingCommand: Bool,
                             shutter: Double?, iso: Float?, aperture: Float?) -> Bool {
        let fixedShutter = settings.mode == .manual || settings.mode == .shutterPriority
        let fixedISO = settings.mode == .manual || (settings.mode != .auto && !settings.automaticISO)
        let fixedAperture = settings.mode == .manual || settings.mode == .aperturePriority ||
            (settings.mode == .shutterPriority && !settings.automaticAperture)
        guard !fixedShutter || (settings.shutterSeconds.isFinite && settings.shutterSeconds > 0),
              !fixedISO || (settings.iso.isFinite && settings.iso > 0),
              !fixedAperture || (settings.aperture.isFinite && settings.aperture > 0) else { return false }
        return latestAcknowledged && !pendingCommand && shutter.map { $0.isFinite && $0 > 0 } == true &&
            iso.map { $0.isFinite && $0 > 0 } == true && aperture.map { $0.isFinite && $0 > 0 } == true
    }
    static func timeout(exposureSeconds: Double) -> Double {
        min(20, max(4, (exposureSeconds.isFinite ? max(0, exposureSeconds) : 0) * 4 + 2))
    }

    static func extendedDeadline(startedAt: Double, currentDeadline: Double, exposureSeconds: Double) -> Double {
        // Extending an integration changes the allowance, never the original
        // wait origin. Repeated meter steps cannot keep a shutter pending forever.
        max(currentDeadline, startedAt + timeout(exposureSeconds: exposureSeconds))
    }

    /// Pick a supported frame duration that cannot shorten the current numeric
    /// exposure. Do not override the platform's automatic frame-rate owner.
    static func restoredFrameDuration(current: Double, minimum: Double, exposure: Double,
                                      preferred: Double, supported: [ClosedRange<Double>], automatic: Bool) -> Double? {
        guard !automatic, current.isFinite, minimum.isFinite, exposure.isFinite, preferred.isFinite,
              current > 0, minimum > 0, exposure > 0, preferred > 0 else { return nil }
        let floor = max(minimum, max(exposure, preferred))
        let candidates = supported.compactMap { range -> Double? in
            guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound > 0,
                  floor <= range.upperBound else { return nil }
            return max(floor, range.lowerBound)
        }
        guard let target = candidates.min(), target < current - 0.000_01 else { return nil }
        return target
    }
}

/// Cancel and the actual shutter submission share one linearization point.
/// Queue ordering alone cannot prevent a queued submit from beating a queued
/// Close/setting-change cancellation. Already submitted RAW work is untouched.
final class MobileCameraCaptureSubmissionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    func current() -> UInt64 { lock.lock(); defer { lock.unlock() }; return generation }
    func isCurrent(_ value: UInt64) -> Bool { lock.lock(); defer { lock.unlock() }; return value == generation }
    func invalidate() { lock.lock(); generation &+= 1; lock.unlock() }
    func submit(ifCurrent value: UInt64, _ body: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard value == generation else { return false }
        generation &+= 1
        body()
        return true
    }
}
