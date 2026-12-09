import Foundation

/// Builds the resolution-independent mount plan shared by preview, thumbnails
/// and export. A nil result means the photo has no active mount or its stored
/// preset identity is unknown; callers must not silently substitute another
/// preset.
enum MobileFramePlanBuilder {
    static let resolver = MobileFrameTextResolver(measurer: MobileFrameTypography.measurer)

    static func plan(settings: MobileFrameSettings?, photoPixelWidth: Int, photoPixelHeight: Int,
                     signatureAvailable: Bool = true, bypassed: Bool = false,
                     defaultYear: String? = nil) -> MobileFrameCompositionPlan? {
        guard !bypassed, let settings, settings.enabled else { return nil }
        guard let preset = MobileFrameCatalog.preset(id: settings.presetID) else { return nil }
        return resolver.plan(settings: settings, preset: preset,
                             photoPixelWidth: photoPixelWidth, photoPixelHeight: photoPixelHeight,
                             signatureAvailable: signatureAvailable,
                             defaultYear: defaultYear)
    }

    /// Whether the stored preset identity still exists in this build.
    static func isKnownPreset(_ settings: MobileFrameSettings?) -> Bool {
        guard let settings else { return true }
        return MobileFrameCatalog.preset(id: settings.presetID) != nil
    }
}
