import CoreGraphics
import CoreText
import Foundation

/// Core Text measurement and drawing for frame typography. Everything here is
/// expressed in design units; the compositor installs a design-to-pixel CTM
/// before asking for glyphs, so preview and export share one layout.
final class MobileFrameCoreTextMeasurer: MobileFrameTextMeasuring, @unchecked Sendable {
    private struct Key: Hashable {
        var family: String
        var sizeKey: Int
        var weightKey: Int
    }

    private let lock = NSLock()
    private var fonts: [Key: CTFont] = [:]

    func measureLine(_ text: String, family: MobileFrameFontFamily, size: Double) -> MobileFrameMeasuredLine {
        measureLine(text, family: family, size: size, weight: nil)
    }

    func measureLine(_ text: String, family: MobileFrameFontFamily, size: Double,
                     weight: MobileSignatureWeight?) -> MobileFrameMeasuredLine {
        let font = font(family: family, size: size, weight: weight)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        let height = Double(ascent + descent + leading)
        guard !text.isEmpty else {
            return MobileFrameMeasuredLine(width: 0, height: height, baseline: Double(ascent))
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTKernAttributeName as String): 0
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        return MobileFrameMeasuredLine(width: width, height: height, baseline: Double(ascent))
    }

    func font(family: MobileFrameFontFamily, size: Double,
              weight: MobileSignatureWeight? = nil) -> CTFont {
        let clamped = min(max(size, 1), 4000)
        let weightKey = weight.map { MobileSignatureWeight.allCases.firstIndex(of: $0) ?? 1 } ?? -1
        let key = Key(family: family.rawValue, sizeKey: Int((clamped * 100).rounded()),
                      weightKey: weightKey)
        lock.lock()
        if let cached = fonts[key] { lock.unlock(); return cached }
        lock.unlock()
        let created = Self.makeFont(family: family, size: clamped, weight: weight)
        lock.lock(); fonts[key] = created; lock.unlock()
        return created
    }

    private static func makeFont(family: MobileFrameFontFamily, size: Double,
                                 weight: MobileSignatureWeight?) -> CTFont {
        if family == .system {
            let base = CTFontCreateUIFontForLanguage(.system, CGFloat(size), nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, CGFloat(size), nil)
            let traits: [CFString: Any] = [
                kCTFontWeightTrait: NSNumber(value: weight?.ctWeightTrait ?? 0)
            ]
            let weightDescriptor = CTFontDescriptorCreateCopyWithAttributes(
                CTFontCopyFontDescriptor(base),
                [kCTFontTraitsAttribute: traits] as CFDictionary)
            let weighted = CTFontCreateWithFontDescriptor(weightDescriptor, CGFloat(size), nil)
            let cascadeNames = ["PingFang SC", "Hiragino Sans GB", "Songti SC"]
            let cascade = cascadeNames.map {
                CTFontDescriptorCreateWithNameAndSize($0 as CFString, CGFloat(size))
            }
            let descriptor = CTFontCopyFontDescriptor(weighted)
            let attributes: [CFString: Any] = [kCTFontCascadeListAttribute: cascade]
            let updated = CTFontDescriptorCreateCopyWithAttributes(descriptor, attributes as CFDictionary)
            return CTFontCreateWithFontDescriptor(updated, CGFloat(size), nil)
        }
        let choice = MobileFrameFontRegistry.faceChoice(for: family)
        let name: String
        if MobileFrameFontRegistry.isAvailable(choice.designName) {
            name = choice.designName
        } else if let bundled = choice.bundledName,
                  MobileFrameFontRegistry.isAvailable(bundled) {
            name = bundled
        } else {
            name = choice.designName
        }
        var base = CTFontCreateWithName(name as CFString, CGFloat(size), nil)
        if family == .italic {
            // The design's no.04 author line is italic; ask for the italic
            // member rather than a synthetic slant when the face has one.
            let traits = CTFontSymbolicTraits.italicTrait
            if let descriptor = CTFontDescriptorCreateCopyWithSymbolicTraits(
                CTFontCopyFontDescriptor(base), traits, traits) {
                base = CTFontCreateWithFontDescriptor(descriptor, CGFloat(size), nil)
            }
        }
        // Chinese text must keep the design's own CJK fallback even when the
        // Latin face has no Han glyphs. The cascade is explicit and mirrors the
        // design's font stack, so output never depends on an arbitrary locally
        // installed face.
        let cascade = choice.cascades.map {
            CTFontDescriptorCreateWithNameAndSize($0 as CFString, CGFloat(size))
        }
        let descriptor = CTFontCopyFontDescriptor(base)
        let attributes: [CFString: Any] = [kCTFontCascadeListAttribute: cascade]
        let updated = CTFontDescriptorCreateCopyWithAttributes(descriptor, attributes as CFDictionary)
        return CTFontCreateWithFontDescriptor(updated, CGFloat(size), nil)
    }
}

/// Drawing primitives for resolved placements. The context is expected to use a
/// top-left origin with y growing downward, and a CTM mapping design units to
/// device pixels.
enum MobileFrameTypography {
    static let measurer = MobileFrameCoreTextMeasurer()

    /// Machine-readable typography assignment used by the frame validation
    /// experiment and by the human validation report. The CJK run family is
    /// resolved through the same Core Text cascade the compositor uses, so the
    /// report proves which fallback actually supplies Han glyphs.
    static func diagnostics() -> [[String: Any]] {
        MobileFrameFontRegistry.diagnostics()
            .filter { ($0["family"] as? String) != MobileFrameFontFamily.system.rawValue }
            .map { record in
            var updated = record
            if let raw = record["family"] as? String,
               let family = MobileFrameFontFamily(rawValue: raw) {
                updated["cjkRunFamily"] = cjkRunFamily(for: family)
            }
            return updated
        }
    }

    private static func cjkRunFamily(for family: MobileFrameFontFamily) -> String {
        let font = measurer.font(family: family, size: 24)
        let attributed = NSAttributedString(string: "测试作者",
                                            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributed)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], let first = runs.first else {
            return ""
        }
        let attributes = CTRunGetAttributes(first)
        let key = Unmanaged.passUnretained(kCTFontAttributeName as CFString).toOpaque()
        guard let value = CFDictionaryGetValue(attributes, key) else { return "" }
        let runFont = Unmanaged<CTFont>.fromOpaque(value).takeUnretainedValue()
        return (CTFontCopyFamilyName(runFont) as String)
    }

    private static func font(family: MobileFrameFontFamily, size: Double,
                             weight: MobileSignatureWeight? = nil) -> CTFont {
        measurer.font(family: family, size: size, weight: weight)
    }

    /// Draws one resolved horizontal text block. Rotated blocks rotate around
    /// their first line's origin, which is how the resolver positioned them.
    static func draw(_ text: MobileFrameResolvedText, in context: CGContext,
                     ink override: MobileFrameColor? = nil, alpha: Double = 1) {
        guard !text.lines.isEmpty, alpha > 0 else { return }
        let ink = override ?? text.color
        context.saveGState()
        context.setFillColor(ink.cgColor)
        context.setAlpha(CGFloat(min(max(alpha, 0), 1)))
        let font = font(family: text.family, size: text.size, weight: text.weight)
        for line in text.lines {
            guard !line.text.isEmpty else { continue }
            context.saveGState()
            context.translateBy(x: line.origin.x, y: line.origin.y)
            let rotation = line.rotation != 0 ? line.rotation : text.rotation
            if rotation != 0 { context.rotate(by: rotation) }
            let attributed = NSAttributedString(string: line.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            // line.origin is already the left edge of the shaped box: the
            // resolver's placer baked the alignment into it. Re-applying the
            // alignment here would shift centered/trailing text left by half or
            // one whole line width (the 04 title and signature specifically).
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: 0, y: line.baseline)
            CTLineDraw(ctLine, context)
            context.restoreGState()
            _ = text.size
        }
        context.restoreGState()
    }

    static func draw(_ vertical: MobileFrameVerticalText, in context: CGContext, alpha: Double = 1) {
        guard !vertical.glyphs.isEmpty, alpha > 0 else { return }
        context.saveGState()
        context.setAlpha(CGFloat(min(max(alpha, 0), 1)))
        for glyph in vertical.glyphs {
            guard !glyph.text.isEmpty else { continue }
            let font = font(family: vertical.family, size: glyph.size)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ]
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: glyph.text,
                                                                             attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
            context.saveGState()
            context.setFillColor(glyph.color.cgColor)
            context.translateBy(x: glyph.center.x, y: glyph.center.y)
            if glyph.rotation != 0 { context.rotate(by: glyph.rotation) }
            let baseline = Double((ascent - descent) / 2)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: -width / 2, y: baseline)
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
        context.restoreGState()
    }

}

// MARK: - Colour bridge

extension MobileFrameColor {
    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }
}


private extension MobileSignatureWeight {
    /// Core Text's normalized system weight trait. The system face picks the
    /// nearest available weight on both iOS and the macOS headless gate.
    var ctWeightTrait: Double {
        switch self {
        case .light: -0.4
        case .regular: 0
        case .medium: 0.23
        case .semibold: 0.3
        case .bold: 0.4
        }
    }
}
