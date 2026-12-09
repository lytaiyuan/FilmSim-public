import Foundation

/// Settings used by the frame-library detail preview. This is intentionally
/// separate from normal rendering: the catalogue preview is a style sample, and
/// only the 展签与版式 group carries designed typography. Other mounts preview
/// as pure materials even when the photo currently has text or a generic
/// caption enabled.
enum MobileFrameCataloguePreview {
    static func settings(base: MobileFrameSettings?, preset: MobileFramePreset,
                         marginPercent: Int,
                         defaultYear: String? = nil) -> MobileFrameSettings {
        var settings = base ?? MobileFrameSettings()
        settings.enabled = true
        settings.presetID = preset.id
        settings.setMargin(marginPercent, for: preset.id)
        settings.signature = SignaturePlacement()

        if preset.group == .exhibit {
            func previewText(_ field: MobileFrameTextField, fallback: String) -> String {
                let override = settings.textOverride(field, presetID: preset.id)
                if override.mode == .custom, !override.value.isEmpty { return override.value }
                if field == .year, let defaultYear { return defaultYear }
                let template = preset.templateDefaultTexts[field] ?? ""
                return template.isEmpty ? fallback : template
            }
            settings.setText(MobileFrameTextOverride(mode: .custom,
                                                     value: previewText(.title, fallback: "照片标题")),
                             for: .title, presetID: preset.id)
            settings.setText(MobileFrameTextOverride(mode: .custom,
                                                     value: previewText(.author, fallback: "FilmSim")),
                             for: .author, presetID: preset.id)
            settings.setText(MobileFrameTextOverride(mode: .custom,
                                                     value: previewText(.year, fallback: "2026")),
                             for: .year, presetID: preset.id)
        } else {
            settings.sharedText = [:]
            settings.templateText = [:]
            settings.setSwitch(.genericCaption, on: false, presetID: preset.id)
        }
        settings.clamp()
        return settings
    }
}
