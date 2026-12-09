import CoreGraphics
import Foundation

// MARK: - Default frame year

enum MobileFrameYear {
    /// The frame's inherited year: EXIF capture date first, then the date this
    /// file actually entered the library. A legacy row with neither keeps the
    /// current year so a year slot never renders empty.
    static func text(capturedAt: Date?, addedAt: Date?) -> String {
        let date = capturedAt ?? addedAt ?? Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return String(calendar.component(.year, from: date))
    }
}

// MARK: - Measurement

/// A single measured line at design-unit font size. Fonts are measured at the
/// design scale, never at the output pixel scale, so export and preview break
/// lines identically at every size.
struct MobileFrameMeasuredLine: Equatable, Sendable {
    var width: Double
    var height: Double
    var baseline: Double
}

protocol MobileFrameTextMeasuring: Sendable {
    func measureLine(_ text: String, family: MobileFrameFontFamily, size: Double) -> MobileFrameMeasuredLine
    func measureLine(_ text: String, family: MobileFrameFontFamily, size: Double,
                     weight: MobileSignatureWeight?) -> MobileFrameMeasuredLine
}

extension MobileFrameTextMeasuring {
    /// Measurement clients that do not care about the signature weight can keep
    /// implementing the original three-argument method.
    func measureLine(_ text: String, family: MobileFrameFontFamily, size: Double,
                     weight: MobileSignatureWeight?) -> MobileFrameMeasuredLine {
        measureLine(text, family: family, size: size)
    }
}

// MARK: - Resolved content

struct MobileFrameTextLine: Equatable, Sendable {
    var text: String
    /// Top-left of the line box in design units.
    var origin: CGPoint
    var width: Double
    var height: Double
    /// Baseline distance from the line box top.
    var baseline: Double
    var alignment: MobileFrameTextAlignment
    var rotation: Double = 0
}

struct MobileFrameResolvedText: Equatable, Sendable {
    var field: MobileFrameTextField
    var family: MobileFrameFontFamily
    var size: Double
    var color: MobileFrameColor
    var lines: [MobileFrameTextLine]
    var rotation: Double
    /// Only the personal signature uses a weighted system face; template text
    /// keeps its designed face and leaves this nil.
    var weight: MobileSignatureWeight? = nil
}

struct MobileFrameVerticalGlyph: Equatable, Sendable {
    var text: String
    /// Center of the glyph box in design units.
    var center: CGPoint
    var size: Double
    var color: MobileFrameColor
    var rotation: Double
    /// Unrotated shaped-line width. Rotated Latin runs need the real width to
    /// test visibility and to reserve vertical advance; CJK glyphs leave it at
    /// zero because their square em box is sufficient.
    var lineWidth: Double = 0
}

struct MobileFrameVerticalText: Equatable, Sendable {
    var field: MobileFrameTextField
    var family: MobileFrameFontFamily
    var glyphs: [MobileFrameVerticalGlyph]
}

struct MobileFrameSealPlacement: Equatable, Sendable {
    var rect: CGRect
    var text: String
    var preset: SealDesign.Style? = nil
    var font: MobileSealFont
    var style: MobileSealStyle
    /// Paper-white characters on the cinnabar ground (白文).
    var ink: MobileFrameColor
    var fill: MobileFrameColor
}

struct MobileFrameBarcodePlacement: Equatable, Sendable {
    var rect: CGRect
    /// The printed field value the decorative bars are derived from.
    var seed: String
    var ink: MobileFrameColor
}

struct MobileFrameSignaturePlacement: Equatable, Sendable {
    var kind: MobileSignatureKind
    /// Visible content box in design units (already trimmed for PNG).
    var rect: CGRect
    var opacity: Double
    var text: String
    var family: MobileFrameFontFamily
    var weight: MobileSignatureWeight
    var color: MobileFrameColor
    var tint: MobileSignatureTint
    var asset: MobileFrameSignatureAsset?
    var textLine: MobileFrameTextLine?
    var rotation: Double
}

struct MobileFrameTextWarning: Equatable, Sendable {
    var field: MobileFrameTextField
    var message: String
}

/// Fully resolved mount, ready to draw at any pixel size. Everything visible is
/// a value: no drawing code invents text, and preview and export share the same
/// placements.
struct MobileFrameCompositionPlan: Equatable, Sendable {
    let design: MobileFrameDesignLayout
    let acrylicBacking: MobileAcrylicBacking
    let acrylicBackingColour: MobileFrameColor
    let texts: [MobileFrameResolvedText]
    let verticalTexts: [MobileFrameVerticalText]
    let seal: MobileFrameSealPlacement?
    let plaqueRect: CGRect?
    let indexAccentRect: CGRect?
    let barcode: MobileFrameBarcodePlacement?
    let signature: MobileFrameSignaturePlacement?
    let warnings: [MobileFrameTextWarning]

    var preset: MobileFramePreset { design.preset }
    var imageRect: CGRect { design.photoRect }
    var canvasSize: CGSize { design.canvasSize }

    /// True when the photo carries a PNG signature reference but its bytes
    /// could not be loaded; the editor must say so instead of silently
    /// printing nothing.
    var signatureUnavailable: Bool {
        warnings.contains { $0.field == .author && $0.message.contains("签名文件不可用") }
    }
}

// MARK: - Resolver

/// Resolves stored overrides into absolute design-unit placements. The same
/// object runs for preview, thumbnails and strip export.
struct MobileFrameTextResolver: Sendable {
    let measurer: any MobileFrameTextMeasuring

    init(measurer: any MobileFrameTextMeasuring) {
        self.measurer = measurer
    }

    /// Design-unit gap between the photo, text and signature. 1.2% of the
    /// finished photo width.
    static let gap = 12.0
    static let signatureGap = 12.0

    func plan(settings: MobileFrameSettings, preset: MobileFramePreset,
              photoPixelWidth: Int, photoPixelHeight: Int,
              signatureAvailable: Bool = true,
              defaultYear: String? = nil) -> MobileFrameCompositionPlan {
        let margin = settings.margin(for: preset.id)
        let photoDesign = MobileFrameDesignLayout.photoDesignSize(pixelWidth: photoPixelWidth,
                                                                  pixelHeight: photoPixelHeight)
        let base = MobileFrameDesignLayout.design(preset: preset, marginPercent: margin,
                                                  photoDesignSize: photoDesign, extraBottom: 0)
        let content = resolveContent(settings: settings, preset: preset,
                                     defaultYear: defaultYear)
        let signatureKind = settings.signature.effectiveKind
        let genericCaption = content.genericCaptionEnabled
        let signatureMetrics = metrics(for: settings.signature, preset: preset,
                                       kind: signatureAvailable ? signatureKind : .none)
        let captionHeight = genericCaptionHeight(content: content, base: base)
        let extra = extraBottomRequirement(content: content, preset: preset, base: base,
                                           genericCaption: genericCaption,
                                           captionHeight: captionHeight,
                                           signature: settings.signature,
                                           signatureMetrics: signatureMetrics,
                                           signatureKind: signatureAvailable ? signatureKind : .none)
        let design = MobileFrameDesignLayout.design(preset: preset, marginPercent: margin,
                                                    photoDesignSize: photoDesign, extraBottom: extra)
        var warnings = content.warnings
        if !signatureAvailable && settings.signature.kind == .png {
            warnings.append(.init(field: .author, message: "签名文件不可用，请重新选择或移除签名"))
        }
        let placements = resolvePlacements(content: content, settings: settings, preset: preset,
                                           design: design, captionHeight: captionHeight,
                                           signatureActive: signatureAvailable && signatureKind != .none)
        let signature = signaturePlacement(settings: settings.signature, preset: preset, design: design,
                                           kind: signatureAvailable ? signatureKind : .none,
                                           metrics: signatureMetrics, content: content,
                                           genericCaption: genericCaption,
                                           captionHeight: captionHeight)
        let acrylic = settings.acrylicBacking
        return MobileFrameCompositionPlan(
            design: design,
            acrylicBacking: acrylic,
            acrylicBackingColour: MobileFrameColor(hex: acrylic.hex) ?? MobileFrameColor(white: 0.8),
            texts: placements.texts,
            verticalTexts: placements.verticalTexts,
            seal: placements.seal,
            plaqueRect: placements.plaqueRect,
            indexAccentRect: placements.indexAccentRect,
            barcode: placements.barcode,
            signature: signature,
            warnings: warnings)
    }

    // MARK: Content

    private struct Content {
        var values: [MobileFrameTextField: String] = [:]
        var hidden: Set<MobileFrameTextField> = []
        var warnings: [MobileFrameTextWarning] = []
        var genericCaptionEnabled = false
        var sealEnabled = true
        var plaqueEnabled = true
        var barcodeEnabled = true

        func value(_ field: MobileFrameTextField) -> String {
            guard !hidden.contains(field) else { return "" }
            return values[field] ?? ""
        }

        var title: String { value(.title) }
        var author: String { value(.author) }
        var year: String { value(.year) }
    }

    private func resolveContent(settings: MobileFrameSettings, preset: MobileFramePreset,
                                defaultYear: String? = nil) -> Content {
        var content = Content()
        content.genericCaptionEnabled = preset.supportsGenericCaption
            && settings.isSwitchOn(.genericCaption, presetID: preset.id)
        content.sealEnabled = settings.isSwitchOn(.showSeal, presetID: preset.id)
        content.plaqueEnabled = settings.isSwitchOn(.showPlaque, presetID: preset.id)
        content.barcodeEnabled = settings.isSwitchOn(.showBarcode, presetID: preset.id)
        var fields = preset.textFields
        if preset.supportsGenericCaption {
            for field in [MobileFrameTextField.title, .author, .year, .note] where !fields.contains(field) {
                fields.append(field)
            }
        }
        for field in fields {
            let override = settings.textOverride(field, presetID: preset.id)
            let text: String
            switch override.mode {
            case .hidden:
                content.hidden.insert(field)
                text = ""
            case .inherit where field == .year && defaultYear != nil:
                text = defaultYear ?? ""
            case .inherit where field == .sealText && settings.sealPreset == nil:
                text = "影"
            case .inherit:
                text = preset.templateDefaultTexts[field] ?? ""
            case .custom:
                text = override.value
            }
            content.values[field] = text
            if text.count > field.maximumCharacters {
                content.warnings.append(.init(field: field,
                    message: "\(field.displayName)超过建议长度 \(field.maximumCharacters) 字，请缩短"))
            }
        }
        return content
    }

    // MARK: Generic caption

    private func genericCaptionEntries(_ content: Content) -> [(MobileFrameTextField, String, MobileFrameTextStyle)] {
        var entries: [(MobileFrameTextField, String, MobileFrameTextStyle)] = []
        guard content.genericCaptionEnabled else { return entries }
        let slots = MobileFrameCatalog.preset(id: "museumBlack")?.textSlots ?? []
        var styles: [MobileFrameTextField: MobileFrameTextStyle] = [:]
        for slot in slots { styles[slot.field] = slot.style }
        for field in [MobileFrameTextField.title, .author, .year, .note] {
            let text = content.value(field)
            guard !text.isEmpty, let style = styles[field] else { continue }
            entries.append((field, text, style))
        }
        return entries
    }

    private func genericCaptionHeight(content: Content, base: MobileFrameDesignLayout) -> Double {
        let entries = genericCaptionEntries(content)
        guard !entries.isEmpty else { return 0 }
        var height = 0.0
        for (index, entry) in entries.enumerated() {
            let fitted = fit(entry.1, style: entry.2, maxWidth: base.photoSize.width)
            height += fitted.lines.reduce(0) { $0 + $1.height }
            if index < entries.count - 1 { height += Self.gap * 0.5 }
        }
        return height
    }

    private func extraBottomRequirement(content: Content, preset: MobileFramePreset,
                                        base: MobileFrameDesignLayout, genericCaption: Bool,
                                        captionHeight: Double, signature: SignaturePlacement,
                                        signatureMetrics: SignatureMetrics,
                                        signatureKind: MobileSignatureKind) -> Double {
        // The generic caption and the personal signature both live in the
        // bottom mount band. When both are present they stack instead of
        // colliding, and the band grows by exactly the missing height.
        var required = 0.0
        if genericCaption, captionHeight > 0 {
            required = captionHeight + Self.gap * 2
        }
        guard signatureKind != .none else { return max(0, required - base.foot) }
        var height = signatureMetrics.height + Self.gap * 2
        if genericCaption, captionHeight > 0 {
            height += captionHeight + Self.gap * 0.5
        }
        if preset.signatureRule.slot == .rightCaption, signature.ownLine {
            let authorStyle = preset.textSlots.first { $0.field == .author }?.style
            height += (authorStyle?.size ?? 30) * 1.25 + Self.gap * 0.5
        }
        if preset.signatureRule.slot == .belowPlaque {
            // The plaque keeps the centre of the band; the signature needs its
            // own line underneath, so the band must cover both.
            let a = min(1, base.foot / 145)
            let plaqueBottom = base.foot * 0.5 + 37 * a
            height = max(height, plaqueBottom + signatureMetrics.height + Self.gap * 2)
        }
        required = max(required, height + Self.gap)
        return max(0, required - base.foot)
    }

    // MARK: Signature metrics

    struct SignatureMetrics: Equatable, Sendable {
        var width: Double
        var height: Double
        var textSize: Double
        var textLine: MobileFrameMeasuredLine
    }

    private func metrics(for signature: SignaturePlacement, preset: MobileFramePreset,
                         kind: MobileSignatureKind) -> SignatureMetrics {
        let maximum = 1000 * preset.signatureRule.maximumWidthFraction
        let target = min(1000 * Double(signature.widthPercent) / 100, maximum)
        switch kind {
        case .png:
            guard let asset = signature.png else {
                return SignatureMetrics(width: target, height: target, textSize: 0,
                                        textLine: MobileFrameMeasuredLine(width: target, height: 0, baseline: 0))
            }
            let aspect = Double(asset.visibleHeight) / Double(max(1, asset.visibleWidth))
            let width = max(1, target)
            return SignatureMetrics(width: width, height: max(1, width * aspect), textSize: 0,
                                    textLine: MobileFrameMeasuredLine(width: width, height: 0, baseline: 0))
        case .text:
            let referenceSize = 100.0
            let family = signatureFamily(signature.font)
            let unit = measurer.measureLine(signature.text, family: family, size: referenceSize,
                                            weight: signature.weight)
            let width = max(1, target)
            let size: Double
            if unit.width > 0 { size = referenceSize * width / unit.width } else { size = 40 }
            let line = measurer.measureLine(signature.text, family: family, size: size,
                                            weight: signature.weight)
            return SignatureMetrics(width: width, height: max(1, line.height), textSize: size, textLine: line)
        case .none:
            return SignatureMetrics(width: 0, height: 0, textSize: 0,
                                    textLine: MobileFrameMeasuredLine(width: 0, height: 0, baseline: 0))
        }
    }

    private func signatureFamily(_ font: MobileSignatureFont) -> MobileFrameFontFamily {
        switch font {
        case .system: .system
        }
    }

    // MARK: Placements

    private struct Placements {
        var texts: [MobileFrameResolvedText] = []
        var verticalTexts: [MobileFrameVerticalText] = []
        var seal: MobileFrameSealPlacement?
        var plaqueRect: CGRect?
        var indexAccentRect: CGRect?
        var barcode: MobileFrameBarcodePlacement?
    }

    private func resolvePlacements(content: Content, settings: MobileFrameSettings,
                                   preset: MobileFramePreset, design: MobileFrameDesignLayout,
                                   captionHeight: Double, signatureActive: Bool) -> Placements {
        var result = Placements()
        switch preset.painting {
        case .signature:
            result.texts = signatureTemplateTexts(content: content, settings: settings,
                                                  preset: preset, design: design,
                                                  signatureActive: signatureActive)
        case .seal:
            let sealed = sealTemplateContent(content: content, settings: settings,
                                             preset: preset, design: design)
            result.texts = sealed.texts
            result.verticalTexts = sealed.vertical
            result.seal = sealed.seal
        case .index:
            result.texts = indexTemplateTexts(content: content, preset: preset, design: design)
            let foot = design.foot
            let size = min(1, foot / 148)
            let cy = design.photoRect.maxY + foot * 0.53
            result.indexAccentRect = CGRect(x: design.photoRect.minX + 108,
                                            y: cy - 24 * size, width: 12, height: 48 * size)
        case .archive:
            let archive = archiveTemplateTexts(content: content, preset: preset, design: design)
            result.texts = archive.texts
            if content.barcodeEnabled, !content.value(.archiveID).isEmpty {
                result.barcode = archive.barcode
            }
        case .plaque:
            result.texts = plaqueTemplateTexts(content: content, preset: preset, design: design)
            let foot = design.foot
            let a = min(1, foot / 145)
            let cy = design.photoRect.maxY + foot * 0.5
            if content.plaqueEnabled {
                result.plaqueRect = CGRect(x: (design.canvasSize.width - 384 * a) / 2,
                                           y: cy - 37 * a, width: 384 * a, height: 74 * a)
            }
        default:
            if content.genericCaptionEnabled {
                result.texts = genericCaptionTexts(content: content, design: design,
                                                   captionHeight: captionHeight,
                                                   topAligned: signatureActive)
            }
        }
        return result
    }

    private func signatureTemplateTexts(content: Content, settings: MobileFrameSettings,
                                        preset: MobileFramePreset,
                                        design: MobileFrameDesignLayout,
                                        signatureActive: Bool) -> [MobileFrameResolvedText] {
        var texts: [MobileFrameResolvedText] = []
        let foot = design.foot
        let baseline = design.photoRect.maxY + foot * 0.4
        // A missing PNG asset must restore the printed author instead of
        // leaving the right slot empty.
        let replacesAuthor = preset.signatureReplacesAuthor && signatureActive && !settings.signature.ownLine
        for slot in preset.textSlots {
            if slot.field == .author, replacesAuthor { continue }
            let text = content.value(slot.field)
            guard !text.isEmpty else { continue }
            let maxWidth: Double
            let x: Double
            switch slot.field {
            case .edition: maxWidth = 260; x = design.photoRect.minX
            case .title: maxWidth = 435; x = design.photoRect.midX
            default: maxWidth = 260; x = design.photoRect.maxX
            }
            let fitted = fit(text, style: slot.style, maxWidth: maxWidth)
            let alignment: MobileFrameTextAlignment
            switch slot.field {
            case .edition: alignment = .leading
            case .title: alignment = .center
            default: alignment = .trailing
            }
            let totalHeight = fitted.lines.reduce(0) { $0 + $1.height }
            let startY = baseline - totalHeight / 2
            let placed = place(fitted.lines, style: slot.style, x: x, availableWidth: maxWidth,
                               alignment: alignment, startY: startY)
            texts.append(.init(field: slot.field, family: slot.style.family, size: fitted.size,
                               color: MobileFrameColor(hex: slot.style.color) ?? .black,
                               lines: placed, rotation: slot.style.rotation))
        }
        return texts
    }

    private struct SealResult {
        var texts: [MobileFrameResolvedText] = []
        var vertical: [MobileFrameVerticalText] = []
        var seal: MobileFrameSealPlacement?
    }

    private func sealTemplateContent(content: Content, settings: MobileFrameSettings,
                                     preset: MobileFramePreset,
                                     design: MobileFrameDesignLayout) -> SealResult {
        var result = SealResult()
        let photo = design.photoRect
        let columnRight = design.canvasSize.width - design.rail
        let columnLeft = photo.maxX
        let cx = columnLeft + (columnRight - columnLeft) * 0.52
        let titleStyle = preset.textSlots.first { $0.field == .title }?.style
            ?? MobileFrameTextStyle(family: .serif, size: 35, color: "#312c20")
        let title = content.value(.title)
        let units = verticalUnits(title)
        var titleBottom = photo.minY
        if !units.isEmpty {
            let base = min(titleStyle.size, 35)
            let available = photo.height * 0.61
            let natural = verticalNaturalHeight(units, family: titleStyle.family, size: base)
            let font = natural > available && natural > 0
                ? max(8, base * available / natural)
                : base
            let glyphSize = font * 0.86
            let color = MobileFrameColor(hex: titleStyle.color) ?? .black
            var cursor = photo.minY + font * 0.75
            var glyphs: [MobileFrameVerticalGlyph] = []
            for unit in units {
                switch unit {
                case .character(let text):
                    let line = measurer.measureLine(text, family: titleStyle.family, size: glyphSize)
                    glyphs.append(.init(text: text,
                                        center: CGPoint(x: cx, y: cursor),
                                        size: glyphSize,
                                        color: color,
                                        rotation: 0,
                                        lineWidth: line.width))
                    titleBottom = max(titleBottom, cursor + glyphSize / 2)
                    cursor += font * 1.22
                case .rotated(let text):
                    let line = measurer.measureLine(text, family: titleStyle.family, size: glyphSize)
                    let advance = max(glyphSize, line.width)
                    glyphs.append(.init(text: text,
                                        center: CGPoint(x: cx, y: cursor + advance / 2),
                                        size: glyphSize,
                                        color: color,
                                        rotation: .pi / 2,
                                        lineWidth: line.width))
                    titleBottom = max(titleBottom, cursor + advance)
                    cursor += advance + font * 0.35
                }
            }
            result.vertical.append(.init(field: .title, family: titleStyle.family, glyphs: glyphs))
        }
        let subtitle = [content.value(.author), content.value(.year)]
            .filter { !$0.isEmpty }.joined(separator: " ")
        if !subtitle.isEmpty {
            let family = MobileFrameFontFamily.serif
            let size = 17.0
            let line = measurer.measureLine(subtitle, family: family, size: size)
            // printText's middle baseline means the rotated subtitle is centred
            // on its anchor; shift the local box up by half its height.
            let origin = CGPoint(x: cx - 43, y: photo.minY + 3 - line.height / 2)
            result.texts.append(.init(field: .author, family: family, size: size,
                                      color: MobileFrameColor(hex: "#5d503a") ?? .black,
                                      lines: [.init(text: subtitle, origin: origin, width: line.width,
                                                    height: line.height, baseline: line.baseline,
                                                    alignment: .leading, rotation: 0)],
                                      rotation: .pi / 2))
        }
        if content.sealEnabled {
            let sealText = MobileSealText.sanitize(content.value(.sealText))
            if !sealText.isEmpty {
                let scale = MobileFrameSettings.normalizedSealScale(settings.sealScale)
                let aspect = settings.sealPreset.map { SealDesign(sealText, style: $0).aspect } ?? 1
                let size = (settings.sealPreset == nil ? 32.0 : 40.0) * scale
                let width = size * aspect
                let cy = photo.minY + min(photo.height * 0.79,
                                          max(0, titleBottom - photo.minY) + 38)
                let minX = photo.maxX + 4
                let maxX = design.canvasSize.width - design.rail - size / 2
                let minY = photo.minY + size / 2
                let maxY = design.canvasSize.height - design.rail - size / 2
                let centerX = min(max(cx, minX + size / 2), maxX)
                let centerY = min(max(cy, minY), maxY)
                let rect = CGRect(x: centerX - width / 2, y: centerY - size / 2,
                                  width: width, height: size)
                result.seal = .init(rect: rect, text: sealText, preset: settings.sealPreset,
                                    font: settings.sealFont, style: settings.sealStyle,
                                    ink: MobileFrameColor(hex: "#f7efdd") ?? .white,
                                    fill: MobileFrameColor(hex: settings.sealStyle.redHex) ?? .black)
            }
        }
        return result
    }

    private enum VerticalUnit {
        case character(String)
        case rotated(String)
    }

    /// CJK scripts set vertically one character per line. Han covers Chinese
    /// and Japanese kanji; kana, Hangul and Bopomofo are included as well.
    private func isVerticalCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3001...0x303F, 0x3040...0x309F, 0x30A0...0x30FF,
             0x3100...0x312F, 0x31A0...0x31BF, 0x31F0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0xFE30...0xFE4F, 0x20000...0x2FA1F,
             0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F,
             0xAC00...0xD7AF, 0xD7B0...0xD7FF:
            return true
        default:
            return false
        }
    }

    /// Groups the title into vertical CJK characters and horizontal runs for
    /// every other script. Non-CJK runs are drawn as one rotated line: they are
    /// never split character by character.
    private func verticalUnits(_ text: String) -> [VerticalUnit] {
        var units: [VerticalUnit] = []
        var horizontal = ""
        func flushHorizontal() {
            let trimmed = horizontal.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                units.append(.rotated(trimmed))
            }
            horizontal = ""
        }
        for character in text {
            if character.isWhitespace {
                if !horizontal.isEmpty { horizontal.append(" ") }
                continue
            }
            if isVerticalCJK(character) {
                flushHorizontal()
                units.append(.character(String(character)))
            } else {
                horizontal.append(character)
            }
        }
        flushHorizontal()
        return units
    }

    private func verticalNaturalHeight(_ units: [VerticalUnit],
                                       family: MobileFrameFontFamily,
                                       size: Double) -> Double {
        var total = 0.0
        for unit in units {
            switch unit {
            case .character:
                total += size * 1.22
            case .rotated(let text):
                let line = measurer.measureLine(text, family: family, size: size * 0.86)
                total += max(size * 0.86, line.width) + size * 0.35
            }
        }
        return total
    }

    private func indexTemplateTexts(content: Content, preset: MobileFramePreset,
                                    design: MobileFrameDesignLayout) -> [MobileFrameResolvedText] {
        var texts: [MobileFrameResolvedText] = []
        let foot = design.foot
        let s = min(1, foot / 148)
        let photo = design.photoRect
        let cy = photo.maxY + foot * 0.53
        // The design's printText uses textBaseline="middle": the y value is the
        // vertical centre of the line, not its baseline. 12 was drawing every
        // line one ascent too high, which made the catalogue block look unlike
        // the reference even though the horizontal positions were right.
        func add(_ field: MobileFrameTextField, _ text: String, size: Double,
                 x: Double, alignment: MobileFrameTextAlignment, maxWidth: Double,
                 centerY: Double, family: MobileFrameFontFamily, color: String) {
            guard !text.isEmpty else { return }
            var style = MobileFrameTextStyle(family: family, size: size, color: color,
                                            alignment: alignment)
            style.maximumLines = 1
            let fitted = fit(text, style: style, maxWidth: maxWidth)
            let totalHeight = fitted.lines.reduce(0) { $0 + $1.height }
            let lines = place(fitted.lines, style: style, x: x, availableWidth: maxWidth,
                              alignment: alignment, startY: centerY - totalHeight / 2)
            texts.append(.init(field: field, family: family, size: fitted.size,
                               color: MobileFrameColor(hex: color) ?? .black, lines: lines, rotation: 0))
        }
        add(.indexNumber, content.value(.indexNumber), size: 72 * s, x: photo.minX,
            alignment: .leading, maxWidth: 96 * s, centerY: cy, family: .sans, color: "#35322c")
        add(.title, content.value(.title), size: 31 * s, x: photo.minX + 151,
            alignment: .leading, maxWidth: 470 * s, centerY: cy - 9 * s, family: .sans,
            color: "#35322c")
        add(.author, content.value(.author), size: 18 * s, x: photo.minX + 152,
            alignment: .leading, maxWidth: 470 * s, centerY: cy + 24 * s, family: .sans,
            color: "#62615c")
        add(.series, content.value(.series), size: 17 * s, x: photo.maxX,
            alignment: .trailing, maxWidth: 300 * s, centerY: cy - 10 * s, family: .mono,
            color: "#35322c")
        add(.year, content.value(.year), size: 20 * s, x: photo.maxX,
            alignment: .trailing, maxWidth: 220 * s, centerY: cy + 20 * s, family: .mono,
            color: "#35322c")
        return texts
    }

    private struct ArchiveResult {
        var texts: [MobileFrameResolvedText] = []
        var barcode: MobileFrameBarcodePlacement?
    }

    private func archiveTemplateTexts(content: Content, preset: MobileFramePreset,
                                      design: MobileFrameDesignLayout) -> ArchiveResult {
        var result = ArchiveResult()
        let foot = design.foot
        let s = min(1, foot / 130)
        let photo = design.photoRect
        let cy = photo.maxY + foot * 0.56
        let family = MobileFrameFontFamily.mono
        let ink = MobileFrameColor(hex: "#35322c") ?? .black
        let title = content.value(.title)
        let year = content.value(.year)
        var x = photo.minX
        var joined = ""
        if !title.isEmpty { joined = title }
        if !year.isEmpty { joined += (joined.isEmpty ? "" : "   /   ") + year }
        if !joined.isEmpty {
            var style = MobileFrameTextStyle(family: family, size: 23 * s, color: "#35322c")
            style.maximumLines = 1
            let fitted = fit(joined, style: style, maxWidth: 596 * s)
            // Design printText uses textBaseline="middle" here as well.
            let lines = place(fitted.lines, style: style, x: x, availableWidth: 596 * s,
                              alignment: .leading,
                              startY: cy - 13 * s - fitted.lines.reduce(0) { $0 + $1.height } / 2)
            result.texts.append(.init(field: .title, family: family, size: fitted.size, color: ink,
                                      lines: lines, rotation: 0))
            _ = x
            x = photo.minX
        }
        let author = content.value(.author)
        if !author.isEmpty {
            var style = MobileFrameTextStyle(family: family, size: 17 * s, color: "#605b51")
            style.maximumLines = 1
            let fitted = fit(author, style: style, maxWidth: 580 * s)
            let lines = place(fitted.lines, style: style, x: x, availableWidth: 580 * s,
                              alignment: .leading,
                              startY: cy + 16 * s - fitted.lines.reduce(0) { $0 + $1.height } / 2)
            result.texts.append(.init(field: .author, family: family, size: fitted.size,
                                      color: MobileFrameColor(hex: "#605b51") ?? .black,
                                      lines: lines, rotation: 0))
        }
        let archiveID = content.value(.archiveID)
        if !archiveID.isEmpty {
            var style = MobileFrameTextStyle(family: family, size: 19 * s, color: "#35322c")
            style.maximumLines = 1
            let fitted = fit(archiveID, style: style, maxWidth: 176 * s)
            let right = photo.maxX - 225
            let lines = place(fitted.lines, style: style, x: right, availableWidth: 176 * s,
                              alignment: .trailing, startY: cy - fitted.lines.reduce(0) { $0 + $1.height } / 2)
            result.texts.append(.init(field: .archiveID, family: family, size: fitted.size,
                                      color: ink, lines: lines, rotation: 0))
            result.barcode = .init(rect: CGRect(x: photo.maxX - 194, y: cy - 19 * s,
                                               width: 191, height: 38 * s),
                                   seed: archiveID, ink: ink)
        }
        return result
    }

    private func plaqueTemplateTexts(content: Content, preset: MobileFramePreset,
                                     design: MobileFrameDesignLayout) -> [MobileFrameResolvedText] {
        var texts: [MobileFrameResolvedText] = []
        let foot = design.foot
        let a = min(1, foot / 145)
        let cy = design.photoRect.maxY + foot * 0.5
        let ink = MobileFrameColor(hex: "#413216") ?? .black
        let title = content.value(.title)
        if !title.isEmpty {
            let style = MobileFrameTextStyle(family: .serif, size: 24 * a, color: "#413216",
                                             alignment: .center, maximumLines: 1)
            let fitted = fit(title, style: style, maxWidth: 337 * a)
            let lines = place(fitted.lines, style: style, x: design.canvasSize.width / 2,
                              availableWidth: 337 * a, alignment: .center,
                              startY: cy - 10 * a - fitted.lines.reduce(0) { $0 + $1.height } / 2)
            texts.append(.init(field: .title, family: .serif, size: fitted.size, color: ink,
                               lines: lines, rotation: 0))
        }
        let second = [content.value(.author), content.value(.year)]
            .filter { !$0.isEmpty }.joined(separator: "   ·   ")
        if !second.isEmpty {
            let style = MobileFrameTextStyle(family: .serif, size: 16 * a, color: "#413216",
                                             alignment: .center, maximumLines: 1)
            let fitted = fit(second, style: style, maxWidth: 330 * a)
            let lines = place(fitted.lines, style: style, x: design.canvasSize.width / 2,
                              availableWidth: 330 * a, alignment: .center,
                              startY: cy + 16 * a - fitted.lines.reduce(0) { $0 + $1.height } / 2)
            texts.append(.init(field: .author, family: .serif, size: fitted.size, color: ink,
                               lines: lines, rotation: 0))
        }
        return texts
    }

    private func genericCaptionTexts(content: Content, design: MobileFrameDesignLayout,
                                     captionHeight: Double,
                                     topAligned: Bool) -> [MobileFrameResolvedText] {
        var texts: [MobileFrameResolvedText] = []
        let entries = genericCaptionEntries(content)
        guard !entries.isEmpty else { return texts }
        let gap = Self.gap
        // With a personal signature in the same band the caption starts right
        // below the photo and the signature follows beneath it; otherwise the
        // caption uses the mat's bottom edge.
        let bottom = design.photoRect.maxY + design.foot + design.extraBottom - gap
        var y = topAligned ? design.photoRect.maxY + gap : bottom - captionHeight
        for (index, entry) in entries.enumerated() {
            let fitted = fit(entry.1, style: entry.2, maxWidth: design.photoSize.width)
            let total = fitted.lines.reduce(0) { $0 + $1.height }
            let lines = place(fitted.lines, style: entry.2, x: design.photoRect.minX,
                              availableWidth: design.photoSize.width, alignment: .leading,
                              startY: y)
            texts.append(.init(field: entry.0, family: entry.2.family, size: fitted.size,
                               color: MobileFrameColor(hex: entry.2.color) ?? .black,
                               lines: lines, rotation: 0))
            y += total + gap * 0.5
            if index == entries.count - 1 { y -= gap * 0.5 }
        }
        return texts
    }

    // MARK: Signature placement

    private func signaturePlacement(settings: SignaturePlacement, preset: MobileFramePreset,
                                    design: MobileFrameDesignLayout, kind: MobileSignatureKind,
                                    metrics: SignatureMetrics, content: Content,
                                    genericCaption: Bool, captionHeight: Double) -> MobileFrameSignaturePlacement? {
        guard kind != .none, preset.textSlots.contains(where: { $0.field == .author })
            || preset.signatureRule.slot != .rightCaption else { return nil }
        let gap = Self.signatureGap
        let photo = design.photoRect
        let rule = preset.signatureRule
        // A generic caption occupies the top of the bottom band; the signature
        // starts below it so the two never overlap.
        let captionStack = (genericCaption && captionHeight > 0) ? captionHeight + Self.gap * 0.5 : 0
        var region = CGRect.zero
        switch rule.slot {
        case .belowPlaque:
            let foot = design.foot
            let a = min(1, foot / 145)
            let plaqueBottom = photo.maxY + foot * 0.5 + 37 * a
            region = CGRect(x: photo.minX + gap, y: plaqueBottom + gap,
                            width: photo.width - gap * 2,
                            height: max(metrics.height, 1))
            _ = content
        case .acrylicInterior:
            region = CGRect(x: photo.minX + gap, y: photo.maxY + gap + captionStack,
                            width: photo.width - gap * 2,
                            height: max(metrics.height, design.foot + design.extraBottom - gap * 2 - captionStack))
        default:
            let height = max(metrics.height, design.foot + design.extraBottom - gap * 2 - captionStack)
            region = CGRect(x: photo.minX + gap, y: photo.maxY + gap + captionStack,
                            width: photo.width - gap * 2, height: height)
        }
        var width = min(metrics.width, rule.maximumWidthFraction * 1000)
        var height = metrics.height
        if kind == .png, width > 0 {
            height = width * metrics.height / max(1, metrics.width)
        }
        // Safe-area height cap: never grow taller than the available mat band;
        // shrink the signature evenly instead of changing one dimension only.
        let maximumHeight = max(24, design.foot + design.extraBottom - gap * 2)
        if height > maximumHeight {
            let ratio = maximumHeight / height
            width *= ratio
            height = maximumHeight
        }
        let anchorFraction: Double
        switch signatureAnchor(settings.anchor, rule: rule) {
        case .leading: anchorFraction = 0
        case .center: anchorFraction = 0.5
        case .trailing: anchorFraction = 1
        case .auto: anchorFraction = 1
        }
        let freeX = max(0, region.width - width)
        let freeY = max(0, region.height - height)
        var x = region.minX + freeX * anchorFraction + settings.offsetX / 100 * freeX
        var y = region.minY + freeY * 0.5 + settings.offsetY / 100 * freeY
        // Keep the signature outside the photo and inside the outer rail.
        let mat = design.matRect
        x = min(max(x, mat.minX + gap), mat.maxX - width - gap)
        y = min(max(y, max(mat.minY + gap, photo.maxY + gap)), mat.maxY - height - gap)
        let rect = CGRect(x: x, y: y, width: width, height: height)
        let opacity = Double(settings.opacityPercent) / 100
        let ink: MobileFrameColor
        if kind == .png {
            switch settings.pngTint {
            case .black: ink = .black
            case .white: ink = .white
            case .original: ink = .black
            }
        } else {
            switch settings.color.mode {
            case .fixed(let color): ink = color
            case .automatic:
                let backdrop = backgroundColour(preset: preset, design: design)
                let luminance = 0.2126 * backdrop.red + 0.7152 * backdrop.green + 0.0722 * backdrop.blue
                ink = luminance < 0.52 ? MobileFrameColor(hex: "#f8f6f0")! : MobileFrameColor(hex: "#1c1c1a")!
            }
        }
        var textLine: MobileFrameTextLine?
        if kind == .text {
            let family = signatureFamily(settings.font)
            let line = measurer.measureLine(settings.text, family: family, size: metrics.textSize,
                                            weight: settings.weight)
            textLine = MobileFrameTextLine(text: settings.text, origin: CGPoint(x: 0, y: 0),
                                           width: line.width, height: line.height,
                                           baseline: line.baseline, alignment: .leading, rotation: 0)
        }
        return MobileFrameSignaturePlacement(kind: kind, rect: rect, opacity: opacity,
                                             text: settings.text, family: signatureFamily(settings.font),
                                             weight: settings.weight,
                                             color: ink, tint: settings.pngTint,
                                             asset: settings.png, textLine: textLine, rotation: 0)
    }

    private func signatureAnchor(_ anchor: MobileSignatureAnchor,
                                 rule: MobileFrameSignatureRule) -> MobileSignatureAnchor {
        guard anchor == .auto else { return anchor }
        switch rule.slot {
        case .belowPlaque: return .center
        default: return .trailing
        }
    }

    private func backgroundColour(preset: MobileFramePreset, design: MobileFrameDesignLayout) -> MobileFrameColor {
        if preset.painting == .acrylic { return MobileFrameColor(hex: "#d5d2ca") ?? .white }
        return preset.backgroundColour ?? MobileFrameColor(red: 0.9, green: 0.9, blue: 0.9)
    }

    // MARK: Fitting

    struct Fitted {
        var lines: [PositionedLine]
        var size: Double
        var overflow: Bool
    }

    struct PositionedLine {
        var text: String
        var width: Double
        var height: Double
        var baseline: Double
    }

    private func fit(_ text: String, style: MobileFrameTextStyle, maxWidth: Double) -> Fitted {
        let original = measure(text, style: style, maxWidth: maxWidth)
        if !original.overflow { return original }
        var scale = 0.95
        while scale >= style.minimumScale - 0.0001 {
            var scaled = style
            scaled.size = style.size * scale
            let fitted = measure(text, style: scaled, maxWidth: maxWidth)
            if !fitted.overflow { return fitted }
            scale -= 0.05
        }
        var minimum = style
        minimum.size = style.size * style.minimumScale
        return measure(text, style: minimum, maxWidth: maxWidth)
    }

    private func measure(_ text: String, style: MobileFrameTextStyle, maxWidth: Double) -> Fitted {
        let single = measurer.measureLine(text, family: style.family, size: style.size)
        if single.width <= maxWidth {
            return Fitted(lines: [.init(text: text, width: single.width, height: single.height,
                                        baseline: single.baseline)], size: style.size, overflow: false)
        }
        if style.maximumLines > 1, let wrapped = wrap(text, style: style, maxWidth: maxWidth) {
            var totalWidth = 0.0
            for line in wrapped { totalWidth = max(totalWidth, line.width) }
            if totalWidth <= maxWidth {
                return Fitted(lines: wrapped, size: style.size, overflow: false)
            }
        }
        // Cannot fit at the original size: the caller scales and retries.
        return Fitted(lines: [.init(text: text, width: single.width, height: single.height,
                                    baseline: single.baseline)], size: style.size, overflow: true)
    }

    private func wrap(_ text: String, style: MobileFrameTextStyle,
                      maxWidth: Double) -> [PositionedLine]? {
        var lines: [PositionedLine] = []
        var current = ""
        func flush(_ value: String) {
            let measured = measurer.measureLine(value, family: style.family, size: style.size)
            lines.append(.init(text: value, width: measured.width, height: measured.height,
                               baseline: measured.baseline))
        }
        for character in text {
            let candidate = current + String(character)
            let measured = measurer.measureLine(candidate, family: style.family, size: style.size)
            if measured.width <= maxWidth {
                current = candidate
                continue
            }
            if current.isEmpty {
                current = candidate
                continue
            }
            if let space = current.lastIndex(of: " ") {
                let head = String(current[..<space])
                let tail = String(current[current.index(after: space)...]) + String(character)
                if !head.isEmpty { flush(head) }
                current = tail
            } else {
                flush(current)
                current = String(character)
            }
            if lines.count >= style.maximumLines { return nil }
        }
        if !current.isEmpty { flush(current) }
        guard !lines.isEmpty, lines.count <= style.maximumLines else { return nil }
        return lines
    }

    private func place(_ fitted: [PositionedLine], style: MobileFrameTextStyle,
                       x: Double, availableWidth: Double,
                       alignment: MobileFrameTextAlignment,
                       startY: Double? = nil) -> [MobileFrameTextLine] {
        let totalHeight = fitted.reduce(0) { $0 + $1.height }
        var y = startY ?? 0
        _ = totalHeight
        var result: [MobileFrameTextLine] = []
        for line in fitted {
            let originX: Double
            switch alignment {
            case .leading: originX = x
            case .center: originX = x - line.width / 2
            case .trailing: originX = x - line.width
            }
            result.append(.init(text: line.text, origin: CGPoint(x: originX, y: y),
                                width: line.width, height: line.height, baseline: line.baseline,
                                alignment: alignment, rotation: style.rotation))
            y += line.height
        }
        return result
    }
}

// MARK: - Convenience

extension MobileFrameTextResolver {
    /// The production resolver uses the Core Text measurer. The pure-model
    /// regression scripts inject a deterministic stub instead.
    static func standard(measurer: any MobileFrameTextMeasuring) -> MobileFrameTextResolver {
        MobileFrameTextResolver(measurer: measurer)
    }
}

// MARK: - Preview sizing helper

extension MobileFrameCompositionPlan {
    /// The inner photo size used for a bounded preview of this plan.
    func previewInnerSize(limit: Int, nativePhotoWidth: Int, nativePhotoHeight: Int) -> (width: Int, height: Int) {
        MobileFrameLayoutSolver.previewInnerSize(designLayout: design, limit: limit,
                                                 nativePhotoWidth: nativePhotoWidth,
                                                 nativePhotoHeight: nativePhotoHeight)
    }
}