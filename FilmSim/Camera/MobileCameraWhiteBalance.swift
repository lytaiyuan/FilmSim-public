import Foundation

enum MobileCameraWhiteBalanceSelection: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, daylight, cloudy, tungsten, fluorescent, manual

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "自动"
        case .daylight: "日光"
        case .cloudy: "阴天"
        case .tungsten: "钨丝灯"
        case .fluorescent: "荧光灯"
        case .manual: "手动"
        }
    }
    var symbol: String {
        switch self {
        case .auto: "a.circle"
        case .daylight: "sun.max"
        case .cloudy: "cloud.fill"
        case .tungsten: "lightbulb"
        case .fluorescent: "lightbulb.2"
        case .manual: "m.circle"
        }
    }
    var preset: MobileCameraWhiteBalanceValues? {
        switch self {
        case .daylight: .init(temperature: 5_500, tint: 0)
        case .cloudy: .init(temperature: 6_500, tint: 0)
        case .tungsten: .init(temperature: 3_200, tint: 0)
        case .fluorescent: .init(temperature: 4_000, tint: 10)
        case .auto, .manual: nil
        }
    }
    var accessibilityID: String {
        if let preset { return "camera-wb-preset-\(Int(preset.temperature))" }
        return "camera-wb-\(rawValue)"
    }
}

struct MobileCameraWhiteBalanceValues: Equatable, Sendable {
    let temperature: Float
    let tint: Float

    /// Automatic WB has measured values, whereas a preset already has an exact
    /// requested pair. Entering M freezes that pair instead of restoring an old
    /// manual setting or reading a still-settling previous preset from the device.
    static func enteringManual(from current: Self, automatic: Bool, measured: Self?) -> Self {
        guard automatic, let measured, measured.temperature.isFinite,
              measured.temperature > 0, measured.tint.isFinite else { return current }
        return .init(temperature: MobileCameraExposure.clamp(measured.temperature, to: 2_000...10_000),
                     tint: MobileCameraExposure.clamp(measured.tint, to: -150...150))
    }
}

/// AVFoundation's gains-to-temperature converter raises an Objective-C
/// NSRangeException for unsupported gains. Validate before calling it; an
/// actual device readback must never be repaired by clamping its channels.
enum MobileCameraWhiteBalanceGainValidation {
    static func accepts(red: Float, green: Float, blue: Float, maximum: Float) -> Bool {
        guard maximum.isFinite, maximum >= 1 else { return false }
        return [red, green, blue].allSatisfy { $0.isFinite && $0 >= 1 && $0 <= maximum }
    }
}
