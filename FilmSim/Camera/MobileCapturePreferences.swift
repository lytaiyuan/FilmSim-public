import Foundation
import CoreFoundation

/// This controls camera originals only. Exported, developed photographs retain
/// their own existing Photos destination and preferences.
struct MobileCapturePreferences: Equatable, Sendable {
    static let saveOriginalsKey = "FilmSim.camera.saveOriginalsToPhotos"
    static let rememberCameraSettingsKey = "FilmSim.camera.rememberSettings"
    static let showsGridKey = "FilmSim.camera.showsGrid"
    static let showsLevelKey = "FilmSim.camera.showsLevel"
    static let showsHistogramKey = "FilmSim.camera.showsHistogram"
    var saveOriginalsToPhotos = true
    /// Off is the documented default: a newly opened camera starts in AUTO with
    /// automatic ISO/aperture and the flash off, while lens, RAW format, size
    /// and white balance keep their existing remembered values. On restores the
    /// last mode, exposure and flash as well.
    var rememberCameraSettings = false
    /// Framing guides stay off by default so the first launch shows the same
    /// unobstructed viewfinder as before. The three switches are shared by the
    /// camera's own settings and the app settings.
    var showsGrid = false
    var showsLevel = false
    var showsHistogram = false

    static func load(store: UserDefaults = .standard) -> Self {
        var preferences = Self()
        if let value = boolean(saveOriginalsKey, in: store) {
            preferences.saveOriginalsToPhotos = value
        }
        if let value = boolean(rememberCameraSettingsKey, in: store) {
            preferences.rememberCameraSettings = value
        }
        if let value = boolean(showsGridKey, in: store) {
            preferences.showsGrid = value
        }
        if let value = boolean(showsLevelKey, in: store) {
            preferences.showsLevel = value
        }
        if let value = boolean(showsHistogramKey, in: store) {
            preferences.showsHistogram = value
        }
        return preferences
    }

    func save(store: UserDefaults = .standard) {
        store.set(saveOriginalsToPhotos, forKey: Self.saveOriginalsKey)
        store.set(rememberCameraSettings, forKey: Self.rememberCameraSettingsKey)
        store.set(showsGrid, forKey: Self.showsGridKey)
        store.set(showsLevel, forKey: Self.showsLevelKey)
        store.set(showsHistogram, forKey: Self.showsHistogramKey)
    }

    /// A malformed or differently typed value keeps the documented default
    /// instead of silently becoming false.
    private static func boolean(_ key: String, in store: UserDefaults) -> Bool? {
        guard let value = store.object(forKey: key) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
}
