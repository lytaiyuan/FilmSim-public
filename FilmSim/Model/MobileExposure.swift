import Foundation

/// The product's one exposure policy: every photo develops at the calibrated
/// pre-film exposure for its source kind. There is no per-photo stored value
/// and no legacy meter in the product path any more, so one constant per
/// source kind is the whole model.
///
/// The defaults were measured by rendering sample RAW/HEIC files through the
/// real engine and matching Apple's default rendering (the "original" look in
/// Photos): a RAW linear decode needs about +1.3 EV, an already tone-mapped
/// HEIC/JPEG import about +0.4 EV. They are brightness calibrations of the
/// film/print chain, not per-photo content metering.
enum MobileExposure {
    /// Pre-film exposure for a RAW decode (CIRAWFilter linear response).
    static let rawDefaultEV = 1.3
    /// Pre-film exposure for an already tone-mapped HEIC/JPEG/TIFF import.
    static let encodedDefaultEV = 0.4

    static func defaultEV(isRAW: Bool) -> Double {
        isRAW ? rawDefaultEV : encodedDefaultEV
    }
}
