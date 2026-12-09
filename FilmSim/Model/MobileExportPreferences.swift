import Foundation
import CoreFoundation

/// Only confirmed JPEG exports change this preference. Inject a separate suite
/// in tests; an unconfirmed sheet's slider changes remain local to its draft.
struct MobileExportPreferences {
    static let defaultJPEGQuality = 0.92
    static let qualityRange = 0.1...1.0
    static let jpegQualityKey = "FilmSim.export.jpegQuality"
    static let limitFullResolutionDurationKey = "FilmSim.export.limitFullResolutionDuration"
    private let store: UserDefaults

    init(store: UserDefaults = .standard) { self.store = store }

    var jpegQuality: Double {
        guard let number = store.object(forKey: Self.jpegQualityKey) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              Self.isValidQuality(number.doubleValue) else { return Self.defaultJPEGQuality }
        return number.doubleValue
    }

    /// The product's one-minute per-photo full-resolution ceiling is on by
    /// default. A user who turns it off may choose full resolution even when one
    /// photo's estimate exceeds a minute; the runtime file-backed allocation
    /// fallback remains.
    var limitsFullResolutionDuration: Bool {
        guard let value = store.object(forKey: Self.limitFullResolutionDurationKey) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
        return value.boolValue
    }

    func setLimitsFullResolutionDuration(_ enabled: Bool) {
        store.set(enabled, forKey: Self.limitFullResolutionDurationKey)
    }

    @discardableResult
    func confirmExport(format: MobileExportFormat, quality: Double) -> Bool {
        guard format == .jpeg, Self.isValidQuality(quality) else { return false }
        store.set(quality, forKey: Self.jpegQualityKey)
        return true
    }

    static func isValidQuality(_ quality: Double) -> Bool {
        quality.isFinite && qualityRange.contains(quality)
    }
}

/// JPEG and HEIF have separate in-sheet drafts, so visiting another format
/// cannot replace the last JPEG setting or an unconfirmed JPEG adjustment.
struct MobileExportQualityDraft {
    private var jpegQuality: Double
    private var heifQuality = MobileExportOptions().quality

    init(preferences: MobileExportPreferences) { jpegQuality = preferences.jpegQuality }

    func quality(for format: MobileExportFormat) -> Double {
        switch format {
        case .jpeg: jpegQuality
        case .heif: heifQuality
        case .png, .tiff: MobileExportOptions().quality
        }
    }

    mutating func setQuality(_ quality: Double, for format: MobileExportFormat) {
        guard MobileExportPreferences.isValidQuality(quality) else { return }
        switch format {
        case .jpeg: jpegQuality = quality
        case .heif: heifQuality = quality
        case .png, .tiff: break
        }
    }
}
