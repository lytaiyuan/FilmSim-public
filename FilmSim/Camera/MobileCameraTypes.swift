import Foundation

enum MobileCameraMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto, aperturePriority, shutterPriority, manual
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "自动"
        case .aperturePriority: "A"
        case .shutterPriority: "S"
        case .manual: "M"
        }
    }
    var detail: String {
        switch self {
        case .auto: "自动曝光"
        case .aperturePriority: "光圈优先"
        case .shutterPriority: "快门优先"
        case .manual: "手动曝光"
        }
    }
}

enum MobileCameraFlash: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, auto, on
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "关闭"
        case .auto: "自动"
        case .on: "开启"
        }
    }
}

enum MobileCameraState: String, Equatable, Sendable {
    case idle, requestingPermission, configuring, running, capturing, interrupted, failed
}

struct MobileCameraCaptureTrace: Codable, Sendable {
    var id: UUID
    var entryUptime: Double
    var parametersReadyUptime: Double?
    var nativeSubmitUptime: Double?
    var rawCallbackUptime: Double?
    var stagedUptime: Double?
    var finalCallbackUptime: Double?
    var rawIsRAW: Bool?
    var rawDataBytes: Int?
    var rawError: String?
    var finalError: String?
    var requestedSettingsRevision: UInt64?
    var settingsSyncDeviceSeconds: Double?
    var settingsSyncSessionSeconds: Double?
    var settingsSyncHostSeconds: Double?
    var settingsSyncFutureSeconds: Double?
    var nativeSubmitHostSeconds: Double?
    var photoTimestampSeconds: Double?
    var photoHostSeconds: Double?
    var photoAfterSettingsSyncSeconds: Double?
    var zeroShutterLagEnabled: Bool?
    var responsiveCaptureEnabled: Bool?
    var fastCapturePrioritizationEnabled: Bool?
    var requestedPhotoQualityPrioritization: String?
    var resolvedFastCapturePrioritizationEnabled: Bool?
    var singleManualBracket: Bool?
    var bracketShutterSeconds: Double?
    var bracketISO: Float?
    var directSettingsFenceSessionSeconds: Double?
    var directSettingsFenceHostSeconds: Double?
    var deliveredFrameSessionSeconds: Double?
    var deliveredFrameHostSeconds: Double?
    var deliveredFrameWidth: Int?
    var deliveredFrameHeight: Int?
    var deliveredFrameCount: UInt64?
    var frameDeliveryGeneration: UInt64?
    var previewSizedFrameOutput: Bool?
    var deliveredFrameGateEnabled: Bool?
    var exposureSetter: String?
}

struct MobileCameraLens: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// One logical camera selection. Front-facing hardware can contain multiple
/// physical devices, but the user still chooses one logical front route.
enum MobileCameraPosition: String, CaseIterable, Codable, Sendable {
    case rear, front
    var id: String { rawValue }
    var title: String { self == .rear ? "后置" : "前置" }
    var shortTitle: String { self == .rear ? "后" : "前" }
}

/// The resolved source for the current logical position. The route is derived
/// from physical AVFoundation discovery and the injected product policy; it is
/// never inferred from a UI label or a previous photo.
struct MobileCameraCaptureRoute: Equatable, Sendable {
    let position: MobileCameraPosition
    let sourceFormat: MobileCaptureSourceFormat

    var isRAW: Bool { sourceFormat.isRAW }
    var title: String { sourceFormat.displayName }

    static let rearRAW = MobileCameraCaptureRoute(position: .rear, sourceFormat: .raw)
}

/// Camera behaviour that differs by device product but must stay out of the
/// shared feature layer. A policy may let a front camera use its real
/// AVFoundation RAW formats, or require a true JPEG on the logical front while
/// retaining RAW on the rear.
struct MobileCameraRoutePolicy: Equatable, Sendable {
    enum FrontSource: String, Sendable {
        case rawWhenAvailable
        case jpeg
    }

    var frontSource: FrontSource

    static let rawWhenAvailable = MobileCameraRoutePolicy(frontSource: .rawWhenAvailable)
    static let jpegFront = MobileCameraRoutePolicy(frontSource: .jpeg)

    /// Returns nil when the physical camera cannot satisfy the product route.
    /// Rear never falls back to JPEG: preserving the existing rear RAW path is
    /// part of the policy, not an incidental capability.
    func route(position: MobileCameraPosition,
               availableRAWFormats: [MobileCameraRAWFormat],
               jpegAvailable: Bool) -> MobileCameraCaptureRoute? {
        switch position {
        case .rear:
            return availableRAWFormats.isEmpty ? nil : .init(position: .rear, sourceFormat: .raw)
        case .front:
            if frontSource == .rawWhenAvailable, !availableRAWFormats.isEmpty {
                return .init(position: .front, sourceFormat: .raw)
            }
            return jpegAvailable ? .init(position: .front, sourceFormat: .jpeg) : nil
        }
    }
}

enum MobileCameraRAWFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case bayer, appleProRAW
    var id: String { rawValue }
    var title: String { self == .bayer ? "标准 RAW" : "Apple ProRAW" }
}

struct MobileCameraPhotoDimensions: Codable, Hashable, Identifiable, Sendable {
    let width: Int
    let height: Int
    var id: String { "\(width)x\(height)" }
    var pixelCount: Int64 { Int64(width) * Int64(height) }
    var megapixels: Double { Double(pixelCount) / 1_000_000 }
    var title: String { "\(Int(megapixels)) MP · \(width) × \(height)" }

    static func ordered(_ values: [Self]) -> [Self] {
        Array(Set(values.filter { $0.width > 0 && $0.height > 0 && $0.width <= 65_535 && $0.height <= 65_535 }))
            .sorted { $0.pixelCount == $1.pixelCount ? $0.id < $1.id : $0.pixelCount > $1.pixelCount }
    }
}

struct MobileCameraCapabilities: Sendable {
    var supportsRAW = false
    var supportsJPEG = false
    var rawPixelFormats: [UInt32] = []
    var rawFileTypes: [String] = []
    var rawFormats: [MobileCameraRAWFormat] = []
    var rawFormatDimensions: [MobileCameraRAWFormat: [MobileCameraPhotoDimensions]] = [:]
    var photoDimensions: [MobileCameraPhotoDimensions] = []
    /// Processed JPEG dimensions stay separate from RAW request ceilings.
    var jpegDimensions: [MobileCameraPhotoDimensions] = []
    var resolutionNotice: String?
    var supportsCustomExposure = false
    var shutterRange: ClosedRange<Double> = (1.0 / 8_000)...1
    var isoRange: ClosedRange<Float> = 25...3_200
    var exposureBiasRange: ClosedRange<Float> = -2...2
    var apertureStops: [Float] = []
    var apertureRange: ClosedRange<Float> = 1.8...1.8
    var variableAperture = false
    var manualWhiteBalance = false
    var supportedFlashModes: [MobileCameraFlash] = [.off]
    var flashAvailable = false
    var nativeShutterPriority = false
    var nativeAperturePriority = false
    var exposureSupport = MobileCameraExposureSupport()
}

/// A newly opened camera returns to the documented AUTO start unless the user
/// enabled "记住拍摄设置". The policy is pure so the camera core regression can
/// hold the startup and remembered branches to the same fields.
enum MobileCameraStartupPolicy {
    static func applied(_ saved: MobileCameraSettings, remember: Bool) -> MobileCameraSettings {
        guard !remember else { return saved }
        var settings = saved
        settings.mode = .auto
        settings.automaticISO = true
        settings.automaticAperture = true
        settings.flash = .off
        return settings
    }
}

struct MobileCameraSettings: Codable, Equatable, Sendable {
    var mode: MobileCameraMode = .auto
    var shutterSeconds: Double = 1.0 / 125
    var iso: Float = 100
    var aperture: Float = 1.8
    var automaticISO = true
    var automaticAperture = true
    var exposureBias: Float = 0
    var whiteBalanceAuto = true
    var whiteBalanceSelection: MobileCameraWhiteBalanceSelection?
    var whiteBalanceTemperature: Float = 5_500
    var whiteBalanceTint: Float = 0
    var flash: MobileCameraFlash = .off
    var rawFormat: MobileCameraRAWFormat = .bayer
    var photoDimensionsID: String?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, shutterSeconds, iso, aperture, automaticISO, automaticAperture, exposureBias
        case whiteBalanceAuto, whiteBalanceSelection, whiteBalanceTemperature, whiteBalanceTint, flash, rawFormat, photoDimensionsID
    }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(MobileCameraMode.self, forKey: .mode) ?? mode
        shutterSeconds = try c.decodeIfPresent(Double.self, forKey: .shutterSeconds) ?? shutterSeconds
        iso = try c.decodeIfPresent(Float.self, forKey: .iso) ?? iso
        aperture = try c.decodeIfPresent(Float.self, forKey: .aperture) ?? aperture
        automaticISO = try c.decodeIfPresent(Bool.self, forKey: .automaticISO) ?? automaticISO
        automaticAperture = try c.decodeIfPresent(Bool.self, forKey: .automaticAperture) ?? automaticAperture
        exposureBias = try c.decodeIfPresent(Float.self, forKey: .exposureBias) ?? exposureBias
        whiteBalanceAuto = try c.decodeIfPresent(Bool.self, forKey: .whiteBalanceAuto) ?? whiteBalanceAuto
        whiteBalanceSelection = try c.decodeIfPresent(MobileCameraWhiteBalanceSelection.self, forKey: .whiteBalanceSelection)
        whiteBalanceTemperature = try c.decodeIfPresent(Float.self, forKey: .whiteBalanceTemperature) ?? whiteBalanceTemperature
        whiteBalanceTint = try c.decodeIfPresent(Float.self, forKey: .whiteBalanceTint) ?? whiteBalanceTint
        flash = try c.decodeIfPresent(MobileCameraFlash.self, forKey: .flash) ?? flash
        rawFormat = try c.decodeIfPresent(MobileCameraRAWFormat.self, forKey: .rawFormat) ?? rawFormat
        photoDimensionsID = try c.decodeIfPresent(String.self, forKey: .photoDimensionsID)
    }

    func clamped(to capabilities: MobileCameraCapabilities) -> Self {
        var copy = self
        copy.shutterSeconds = MobileCameraExposure.clamp(shutterSeconds, to: capabilities.shutterRange)
        copy.iso = MobileCameraExposure.clamp(iso, to: capabilities.isoRange)
        copy.exposureBias = MobileCameraExposure.clamp(exposureBias, to: capabilities.exposureBiasRange)
        copy.whiteBalanceTemperature = MobileCameraExposure.clamp(whiteBalanceTemperature, to: 2_000...10_000)
        copy.whiteBalanceTint = MobileCameraExposure.clamp(whiteBalanceTint, to: -150...150)
        copy.aperture = MobileCameraExposure.clamp(aperture, to: capabilities.apertureRange)
        // A format change may remove a previously selected dimension, but must
        // never manufacture pixels or silently change Bayer into ProRAW.
        let dimensions = capabilities.rawFormatDimensions[rawFormat] ?? capabilities.photoDimensions
        copy.photoDimensionsID = dimensions.first(where: { $0.id == photoDimensionsID })?.id ?? dimensions.first?.id
        if !capabilities.manualWhiteBalance { copy.whiteBalanceAuto = true }
        if copy.whiteBalanceAuto { copy.whiteBalanceSelection = .auto }
        switch copy.mode {
        case .auto:
            copy.automaticISO = true
            copy.automaticAperture = capabilities.variableAperture
        case .aperturePriority: copy.automaticAperture = false
        case .shutterPriority:
            if !capabilities.variableAperture { copy.automaticAperture = false }
            if !copy.automaticISO && !copy.automaticAperture { copy.exposureBias = 0 }
        case .manual:
            copy.automaticISO = false; copy.automaticAperture = false; copy.exposureBias = 0
        }
        if copy.mode != .auto || !copy.whiteBalanceAuto || !capabilities.supportedFlashModes.contains(copy.flash) {
            copy.flash = .off
        }
        return copy
    }
}

/// Canonical photographic exposure scales. They resolve only values the user
/// explicitly selects; device readbacks, software metering and DNG EXIF remain
/// continuous. Stops are conventional third-stop values where that is the
/// closest familiar setting (ISO 125/160/250, shutter 1/125/250, …).
enum MobileCameraExposureStops {
    /// Third-stop ISO scale. Exact full stops (100, 200, 400, 800, …) remain
    /// present, so persisted and displayed full-stop selections are unchanged.
    static let iso: [Float] = [
        6, 8, 10, 12, 16, 20, 25, 32, 40, 50, 64, 80,
        100, 125, 160, 200, 250, 320, 400, 500, 640, 800,
        1_000, 1_250, 1_600, 2_000, 2_500, 3_200, 4_000, 5_000,
        6_400, 8_000, 10_000, 12_800, 16_000, 20_000, 25_600, 32_000,
        40_000, 51_200, 64_000, 80_000, 102_400, 128_000, 160_000,
        204_800, 256_000, 320_000, 409_600, 512_000, 640_000, 819_200, 1_024_000
    ]

    /// Third-stop shutter scale in seconds. The physical format limits the
    /// selectable subset; no entry outside the active format is offered.
    static let shutterSeconds: [Double] = [
        1.0 / 80_000, 1.0 / 64_000, 1.0 / 50_000, 1.0 / 40_000,
        1.0 / 32_000, 1.0 / 25_000, 1.0 / 20_000, 1.0 / 16_000,
        1.0 / 12_500, 1.0 / 10_000,
        1.0 / 8_000, 1.0 / 6_400, 1.0 / 5_000, 1.0 / 4_000, 1.0 / 3_200, 1.0 / 2_500,
        1.0 / 2_000, 1.0 / 1_600, 1.0 / 1_250, 1.0 / 1_000, 1.0 / 800, 1.0 / 640,
        1.0 / 500, 1.0 / 400, 1.0 / 320, 1.0 / 250, 1.0 / 200, 1.0 / 160,
        1.0 / 125, 1.0 / 100, 1.0 / 80, 1.0 / 60, 1.0 / 50, 1.0 / 40,
        1.0 / 30, 1.0 / 25, 1.0 / 20, 1.0 / 15, 1.0 / 13, 1.0 / 10,
        1.0 / 8, 1.0 / 6, 1.0 / 5, 1.0 / 4, 1.0 / 3, 1.0 / 2.5,
        1.0 / 2, 1.0 / 1.6, 1.0 / 1.3, 1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6,
        8, 10, 13, 15, 20, 25, 30, 40, 50, 60
    ]

    /// Conventional third-stop aperture fallback for cameras that do not
    /// advertise hardware stops. Variable-aperture devices use their reported
    /// physical stops instead.
    static let aperture: [Float] = [
        1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5,
        4, 4.5, 5, 5.6, 6.3, 7.1, 8, 9, 10, 11, 13, 14,
        16, 18, 20, 22, 25, 29, 32
    ]

    static func isoStops(in range: ClosedRange<Float>) -> [Float] {
        resolvedStops(iso, in: range)
    }

    static func shutterStops(in range: ClosedRange<Double>) -> [Double] {
        resolvedStops(shutterSeconds, in: range)
    }

    /// Hardware stops are preferred when the active format reports them.
    /// Format endpoints are added because they are legal physical values even
    /// when the recommended list omits an extreme.
    static func apertureStops(in range: ClosedRange<Float>, hardware: [Float]) -> [Float] {
        let hardware = hardware.filter { $0.isFinite && $0 > 0 }
        return resolvedStops(hardware.isEmpty ? aperture : hardware, in: range)
    }

    static func iso(_ value: Float, in range: ClosedRange<Float>) -> Float {
        nearest(value, stops: isoStops(in: range), in: range)
    }

    static func shutter(_ value: Double, in range: ClosedRange<Double>) -> Double {
        nearest(value, stops: shutterStops(in: range), in: range)
    }

    static func aperture(_ value: Float, in range: ClosedRange<Float>, hardware: [Float]) -> Float {
        nearest(value, stops: apertureStops(in: range, hardware: hardware), in: range)
    }

    private static func resolvedStops<T: BinaryFloatingPoint>(_ canonical: [T],
                                                              in range: ClosedRange<T>) -> [T] {
        guard range.lowerBound.isFinite, range.upperBound.isFinite,
              range.lowerBound > 0, range.upperBound >= range.lowerBound else { return [] }
        var candidates = canonical.filter { value in
            value.isFinite && value > 0 && range.contains(value)
        }
        // A non-standard hardware endpoint (for example a format minimum ISO of
        // 55) is still a legal value and must not be replaced by an out-of-range
        // conventional stop.
        candidates.append(range.lowerBound)
        candidates.append(range.upperBound)
        candidates.sort()
        var result: [T] = []
        for value in candidates {
            guard value.isFinite, value > 0, range.contains(value) else { continue }
            if let last = result.last,
               abs(Double(value) / Double(last) - 1) <= 1e-4 { continue }
            result.append(value)
        }
        return result
    }

    static func nearestIndex<T: BinaryFloatingPoint>(_ value: T, stops: [T]) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return stops.indices.min {
            abs(log2(Double(stops[$0]) / Double(value))) < abs(log2(Double(stops[$1]) / Double(value)))
        } ?? 0
    }

    private static func nearest<T: BinaryFloatingPoint>(_ value: T, stops: [T],
                                                        in range: ClosedRange<T>) -> T {
        guard !stops.isEmpty else { return range.lowerBound }
        return stops[nearestIndex(value, stops: stops)]
    }
}

/// Presentation of an exposure value. It never changes the stored setting.
enum MobileCameraExposureLabel {
    static func shutter(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds >= 1 { return decimal(seconds, maxFractionDigits: 2) + " 秒" }
        let denominator = 1 / seconds
        guard denominator.isFinite, denominator > 0 else { return "—" }
        // Short denominators are clearer as seconds (0.8 s must not become 1/1).
        if denominator <= 1.25 + 0.000_001 {
            return decimal(seconds, maxFractionDigits: 2) + " 秒"
        }
        if abs(denominator.rounded() - denominator) <= 0.01 {
            return "1/\(Int(denominator.rounded()))"
        }
        // Conventional 1/2.5 and 1/1.6 must keep their fractional denominator.
        return "1/" + decimal(denominator, maxFractionDigits: 2)
    }

    static func decimal(_ value: Double, maxFractionDigits: Int) -> String {
        var text = String(format: "%.\(maxFractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.last == "0", text.contains(".") { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }
}

/// Metering stays in the capture layer; it never changes the film material or the editor exposure.
enum MobileCameraExposure {
    static func usesTwoParameterSetter(aperture: Float, currentAperture: Float, variableAperture: Bool,
                                       irisAutomaticallyAdjusted: Bool, durationSeconds: Double, iso: Float) -> Bool {
        guard durationSeconds.isFinite, durationSeconds > 0, iso.isFinite, iso > 0 else { return false }
        if !variableAperture { return true }
        guard !irisAutomaticallyAdjusted, aperture.isFinite, aperture > 0,
              currentAperture.isFinite, currentAperture > 0 else { return false }
        return abs(2 * log2(Double(aperture / currentAperture))) <= 0.03
    }

    static func preciseShutter(exposureTime: Double?, apex: Double?) -> Double? {
        if let apex, apex.isFinite {
            let seconds = pow(2, -apex)
            if seconds.isFinite, seconds > 0 { return seconds }
        }
        return exposureTime.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    static func clamp<T: BinaryFloatingPoint>(_ value: T, to range: ClosedRange<T>) -> T {
        guard value.isFinite else { return range.lowerBound }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// A physical readback may exceed a nominal format endpoint slightly (for
    /// example f/4.001393 on an f/4 lens). Capability queries require an input
    /// within that nominal range; the original readback remains unchanged.
    static func apertureCapabilityProbe(readback: Float, range: ClosedRange<Float>) -> Float {
        clamp(readback, to: range)
    }

    /// Positive exposureTargetOffset means brighter than the requested target.
    /// Correct a large scene change promptly; damp the final approach instead
    /// of imposing the same slow slew rate on every error magnitude.
    static func meteringCorrectionEV(offset: Float) -> Float {
        guard offset.isFinite, abs(offset) > 0.08 else { return 0 }
        let gain: Float = abs(offset) >= 1 ? 0.9 : 0.65
        return clamp(-offset * gain, to: -2...2)
    }

    static func isAtLimit(current: Double?, offset: Float, range: ClosedRange<Double>, inverse: Bool = false) -> Bool {
        guard let current, current.isFinite, current > 0, offset.isFinite, abs(offset) > 0.15 else { return false }
        let endpoint = (offset > 0) != inverse ? range.lowerBound : range.upperBound
        return endpoint > 0 && abs(log2(current / endpoint)) <= 0.08
    }

    static func meteredISO(current: Float, offset: Float, range: ClosedRange<Float>) -> Float {
        let correction = meteringCorrectionEV(offset: offset)
        return clamp(current * pow(2, correction), to: range)
    }

    static func meteredShutter(current: Double, offset: Float, range: ClosedRange<Double>) -> Double {
        let correction = Double(meteringCorrectionEV(offset: offset))
        return clamp(current * pow(2, correction), to: range)
    }

    static func meteredAperture(current: Float, offset: Float, range: ClosedRange<Float>) -> Float {
        let correction = -meteringCorrectionEV(offset: offset)
        return clamp(current * pow(2, correction / 2), to: range)
    }
}

enum MobileCameraError: LocalizedError {
    case permissionDenied, permissionRestricted, noCamera, rawUnavailable, jpegUnavailable, setupFailed
    case notReady, unsupportedMode(String), captureFailed(String), invalidRAW, invalidJPEG, settingsChanged

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "相机访问未开启，请在系统设置中允许 FilmSim 使用相机。"
        case .permissionRestricted: "系统限制了相机访问。"
        case .noCamera: "此设备没有可用的相机。"
        case .rawUnavailable: "当前镜头不支持所选 RAW 格式，请选择其他镜头。"
        case .jpegUnavailable: "当前镜头没有可用的 JPEG 拍摄格式。"
        case .setupFailed: "无法配置相机，请关闭其他使用相机的应用后重试。"
        case .notReady: "相机尚未准备好，请稍后重试。"
        case .unsupportedMode(let message): message
        case .captureFailed(let message): "拍摄失败：\(message)"
        case .invalidRAW: "相机未返回有效的 RAW DNG，未将预览图替代为原片。"
        case .invalidJPEG: "相机未返回有效的 JPEG 原片，未将预览图替代为原片。"
        case .settingsChanged: "相机设置正在更新，请稍后拍摄。"
        }
    }
}
