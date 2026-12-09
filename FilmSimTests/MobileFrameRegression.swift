// Headless pure-model gate for the picture frame ("片边与画框").
//
// No app target, SwiftUI, UIKit, engine, fixtures or network. Foundation and
// CoreGraphics only; text measurement is a deterministic stub so the resolver
// output is stable at every run. The production Core Text measurer and the plan
// builder are compiled in only so the unchanged "unknown preset returns nil"
// contract can be checked.
//
// xcrun swiftc -swift-version 5 -D MOBILE_FRAME_REGRESSION -parse-as-library \
//   -target arm64-apple-macos15.0 -warnings-as-errors -strict-concurrency=complete \
//   -module-cache-path /tmp/filmsim-frame-model-module-cache \
//   FilmSim/Model/MobileFrameSettings.swift \
//   FilmSim/Model/MobileFrameCatalog.swift \
//   FilmSim/Model/MobileFrameLayout.swift \
//   FilmSim/Model/MobileFrameText.swift \
//   FilmSim/Model/MobileExposure.swift \
//   FilmSim/Model/MobileEdit.swift \
//   FilmSim/Rendering/MobileFrameTypography.swift \
//   FilmSim/Rendering/MobileFramePlanBuilder.swift \
//   FilmSimTests/MobileFrameRegression.swift \
//   -o /tmp/filmsim-frame-model-check
// /tmp/filmsim-frame-model-check --output /tmp/FilmSimFrameModel.json
//
// Exit status 0 means every requirement check passed. A production deviation
// (documented expectation not implemented by the current sources) is reported
// as FAIL with the observed values instead of being silently accepted.
#if MOBILE_FRAME_REGRESSION
import CoreGraphics
import Darwin
import Foundation

// MARK: - Harness

private struct FrameRegressionFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: @autoclosure () -> Bool,
                     _ message: @autoclosure () -> String) throws {
    if !condition() {
        throw FrameRegressionFailure(description: message())
    }
}

/// Compares after optional promotion so plain values, optionals and nil all
/// share one call-site shape.
private func requireEqual<T: Equatable>(_ actual: T?, _ expected: T?,
                                        _ label: String) throws {
    guard actual == expected else {
        throw FrameRegressionFailure(
            description: "\(label): expected \(String(describing: expected)), got \(String(describing: actual))")
    }
}

private func requireClose(_ actual: Double, _ expected: Double,
                          _ label: String, tolerance: Double = 0.0001) throws {
    guard abs(actual - expected) <= tolerance else {
        throw FrameRegressionFailure(
            description: String(format: "%@: expected %.4f, got %.4f", label, expected, actual))
    }
}

private func requireClose(_ actual: CGFloat, _ expected: CGFloat,
                          _ label: String, tolerance: CGFloat = 0.0001) throws {
    guard abs(actual - expected) <= tolerance else {
        throw FrameRegressionFailure(
            description: String(format: "%@: expected %.4f, got %.4f", label,
                                 Double(expected), Double(actual)))
    }
}

/// Deterministic stand-in for Core Text. Width is a fixed per-grapheme estimate
/// (ASCII 0.55 em, everything else 1.0 em), height is 1.2 em and the baseline is
/// one em. The same input always produces the same output.
private struct DeterministicTextMeasurer: MobileFrameTextMeasuring {
    func measureLine(_ text: String, family: MobileFrameFontFamily,
                     size: Double) -> MobileFrameMeasuredLine {
        var units = 0.0
        for character in text {
            units += character.isASCII ? 0.55 : 1.0
        }
        return MobileFrameMeasuredLine(width: size * units, height: size * 1.2, baseline: size)
    }
}

/// Documented parameter table (section 3.1). Kept as literals so the production
/// catalog is compared against the design document, not against itself.
private struct DocumentedPreset: Sendable {
    let id: String
    let number: Int
    let name: String
    let group: MobileFrameGroup
    let rail: MobileFrameRail
    let painting: MobileFrameTreatment
    let railWidth: Int
    let sideMargin: Int
    let topMargin: Int
    let bottomMargin: Int
    let background: String
    let extraRight: Int
}

private struct FrameCheckResult {
    let name: String
    let status: String
    let message: String
}

@main
private enum MobileFrameRegression {
    // MARK: - Documented reference table

    private static let documentedPresets: [DocumentedPreset] = [
        .init(id: "museumBlack", number: 1, name: "经典黑框", group: .classic, rail: .black,
              painting: .bevel, railWidth: 24, sideMargin: 128, topMargin: 122, bottomMargin: 159,
              background: "#f6f4ed", extraRight: 0),
        .init(id: "naturalOak", number: 2, name: "浅橡原木", group: .woodMetal, rail: .oak,
              painting: .bevel, railWidth: 42, sideMargin: 85, topMargin: 85, bottomMargin: 85,
              background: "#f5f1e6", extraRight: 0),
        .init(id: "shadowBox", number: 3, name: "悬浮暗盒", group: .floatFrame, rail: .graphite,
              painting: .shadow, railWidth: 28, sideMargin: 106, topMargin: 106, bottomMargin: 119,
              background: "#393937", extraRight: 0),
        .init(id: "signedEdition", number: 4, name: "铅笔签名", group: .exhibit, rail: .black,
              painting: .signature, railWidth: 14, sideMargin: 102, topMargin: 98, bottomMargin: 170,
              background: "#f6f3ea", extraRight: 0),
        .init(id: "silverKeyline", number: 5, name: "黑卡银线", group: .classic, rail: .black,
              painting: .silverline, railWidth: 22, sideMargin: 142, topMargin: 138, bottomMargin: 165,
              background: "#222321", extraRight: 0),
        .init(id: "brushedSilver", number: 6, name: "拉丝银铝", group: .woodMetal, rail: .silver,
              painting: .bevel, railWidth: 25, sideMargin: 60, topMargin: 60, bottomMargin: 72,
              background: "#f0f1f0", extraRight: 0),
        .init(id: "deckleEdge", number: 7, name: "毛边棉纸", group: .floatFrame, rail: .maple,
              painting: .deckle, railWidth: 30, sideMargin: 142, topMargin: 135, bottomMargin: 151,
              background: "#b7ad99", extraRight: 0),
        .init(id: "vermilionSeal", number: 8, name: "朱印小品", group: .exhibit, rail: .walnut,
              painting: .seal, railWidth: 19, sideMargin: 84, topMargin: 86, bottomMargin: 108,
              background: "#ede6d5", extraRight: 132),
        .init(id: "whiteOnWhite", number: 9, name: "白中白", group: .classic, rail: .white,
              painting: .bevel, railWidth: 34, sideMargin: 54, topMargin: 54, bottomMargin: 54,
              background: "#fbfaf6", extraRight: 0),
        .init(id: "walnutLinen", number: 10, name: "胡桃与麻", group: .woodMetal, rail: .walnut,
              painting: .linen, railWidth: 53, sideMargin: 118, topMargin: 118, bottomMargin: 138,
              background: "#d6cbb4", extraRight: 0),
        .init(id: "acrylicFloat", number: 11, name: "透明夹层", group: .floatFrame, rail: .clear,
              painting: .acrylic, railWidth: 9, sideMargin: 93, topMargin: 93, bottomMargin: 93,
              background: "transparent", extraRight: 0),
        .init(id: "exhibitionIndex", number: 12, name: "展览图录", group: .exhibit, rail: .none,
              painting: .index, railWidth: 0, sideMargin: 64, topMargin: 64, bottomMargin: 188,
              background: "#f7f5ed", extraRight: 0),
        .init(id: "quietMargin", number: 13, name: "宽幅留白", group: .classic, rail: .ivory,
              painting: .bevel, railWidth: 25, sideMargin: 252, topMargin: 240, bottomMargin: 318,
              background: "#f5f0e4", extraRight: 0),
        .init(id: "antiqueGilt", number: 14, name: "古金线脚", group: .woodMetal, rail: .gold,
              painting: .goldline, railWidth: 56, sideMargin: 115, topMargin: 112, bottomMargin: 136,
              background: "#abae9e", extraRight: 0),
        .init(id: "trayFrame", number: 15, name: "窄缝浮框", group: .floatFrame, rail: .oak,
              painting: .tray, railWidth: 36, sideMargin: 29, topMargin: 29, bottomMargin: 29,
              background: "#29251f", extraRight: 0),
        .init(id: "archiveRecord", number: 16, name: "馆藏档案", group: .exhibit, rail: .none,
              painting: .archive, railWidth: 0, sideMargin: 79, topMargin: 79, bottomMargin: 156,
              background: "#e2dfd3", extraRight: 0),
        .init(id: "bordeauxDouble", number: 17, name: "酒红双卡", group: .classic, rail: .wine,
              painting: .double, railWidth: 29, sideMargin: 138, topMargin: 133, bottomMargin: 158,
              background: "#f3efdf", extraRight: 0),
        .init(id: "signalRed", number: 18, name: "朱漆细框", group: .woodMetal, rail: .red,
              painting: .bevel, railWidth: 23, sideMargin: 157, topMargin: 157, bottomMargin: 181,
              background: "#e5e5de", extraRight: 0),
        .init(id: "photoCorners", number: 19, name: "相册角贴", group: .floatFrame, rail: .walnut,
              painting: .corners, railWidth: 24, sideMargin: 126, topMargin: 126, bottomMargin: 149,
              background: "#837463", extraRight: 0),
        .init(id: "midnightPlaque", number: 20, name: "靛蓝题签", group: .exhibit, rail: .black,
              painting: .plaque, railWidth: 23, sideMargin: 111, topMargin: 111, bottomMargin: 191,
              background: "#1f3042", extraRight: 0)
    ]

    // MARK: - Shared helpers

    private static var resolver: MobileFrameTextResolver {
        MobileFrameTextResolver(measurer: DeterministicTextMeasurer())
    }

    private static func preset(_ id: String) throws -> MobileFramePreset {
        guard let preset = MobileFrameCatalog.preset(id: id) else {
            throw FrameRegressionFailure(description: "missing production preset \(id)")
        }
        return preset
    }

    /// Production post-processing equivalent: the requested inner long edge is
    /// the photo width and the height is rounded from the native aspect. This
    /// mirrors post.dimensions without the engine, which is all the layout
    /// solver is allowed to see.
    private static func innerDimensions(longEdge: Int, nativeWidth: Int,
                                        nativeHeight: Int) -> (width: Int, height: Int)? {
        guard longEdge > 0, nativeWidth > 0, nativeHeight > 0 else { return nil }
        let nativeLongEdge = max(nativeWidth, nativeHeight)
        let aspect = Double(nativeWidth) / Double(nativeHeight)
        let long = min(longEdge, nativeLongEdge)
        let width: Int
        let height: Int
        if aspect >= 1 {
            width = long
            height = max(1, Int((Double(long) / aspect).rounded()))
        } else {
            height = long
            width = max(1, Int((Double(long) * aspect).rounded()))
        }
        return (min(width, nativeWidth), min(height, nativeHeight))
    }

    private static func makeDesign(_ preset: MobileFramePreset, margin: Int,
                                   photoWidth: Int, photoHeight: Int) -> MobileFrameDesignLayout {
        MobileFrameDesignLayout.design(
            preset: preset, marginPercent: margin,
            photoDesignSize: MobileFrameDesignLayout.photoDesignSize(
                pixelWidth: photoWidth, pixelHeight: photoHeight))
    }

    private static func makePlan(_ settings: MobileFrameSettings, _ preset: MobileFramePreset,
                                 width: Int = 6000, height: Int = 4000,
                                 signatureAvailable: Bool = true,
                                 defaultYear: String? = nil) -> MobileFrameCompositionPlan {
        resolver.plan(settings: settings, preset: preset,
                      photoPixelWidth: width, photoPixelHeight: height,
                      signatureAvailable: signatureAvailable,
                      defaultYear: defaultYear)
    }

    /// What the editor/export canvas would be: the resolved mount when on,
    /// otherwise the untouched inner photo with zero offsets.
    private static func outputGeometry(_ settings: MobileFrameSettings?,
                                       photoWidth: Int = 6000,
                                       photoHeight: Int = 4000)
        -> (canvasWidth: Int, canvasHeight: Int, photoX: Int, photoY: Int,
            photoWidth: Int, photoHeight: Int) {
        guard let settings,
              let resolved = MobileFramePlanBuilder.plan(settings: settings,
                                                         photoPixelWidth: photoWidth,
                                                         photoPixelHeight: photoHeight) else {
            return (photoWidth, photoHeight, 0, 0, photoWidth, photoHeight)
        }
        let pixel = MobileFramePixelLayout(design: resolved.design,
                                           photoWidth: photoWidth, photoHeight: photoHeight)
        return (pixel.canvasWidth, pixel.canvasHeight,
                pixel.photoX, pixel.photoY, pixel.photoWidth, pixel.photoHeight)
    }

    private static func textBounds(_ line: MobileFrameTextLine, rotation: Double) -> CGRect {
        let cosr = cos(rotation)
        let sinr = sin(rotation)
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: line.width, y: 0),
            CGPoint(x: 0, y: line.height),
            CGPoint(x: line.width, y: line.height)
        ]
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for corner in corners {
            let x = line.origin.x + corner.x * cosr - corner.y * sinr
            let y = line.origin.y + corner.x * sinr + corner.y * cosr
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func requireInside(_ rect: CGRect, canvas: CGSize, _ label: String) throws {
        let bounds = CGRect(origin: .zero, size: canvas)
        try require(bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect),
                    "\(label) outside canvas \(canvas): \(rect)")
    }

    // MARK: - 1. Catalog identity

    private static func checkCatalogPresets() throws -> String {
        let all = MobileFrameCatalog.all
        try requireEqual(all.count, 20, "preset count")
        try requireEqual(Set(all.map { $0.id }).count, 20, "stable IDs unique")
        try requireEqual(all.map { $0.number }, Array(1...20), "preset numbers")
        try requireEqual(all.map { $0.id }, documentedPresets.map { $0.id },
                         "catalog order / stable IDs against the documented table")
        try requireEqual(Set(all.map { $0.group }).count, 4, "group count")
        for group in MobileFrameGroup.allCases {
            try requireEqual(MobileFrameCatalog.presets(in: group).count, 5,
                             "group \(group.rawValue) preset count")
        }
        try requireEqual(Set(all.map { $0.rail }).count, 13, "rail families represented")
        return "20 presets, 20 unique IDs, four groups of five, numbers 1...20"
    }

    private static func checkCatalogMatchesDocument() throws -> String {
        for expected in documentedPresets {
            let actual = try preset(expected.id)
            try requireEqual(actual.number, expected.number, "\(expected.id) number")
            try requireEqual(actual.name, expected.name, "\(expected.id) display name")
            try requireEqual(actual.group, expected.group, "\(expected.id) group")
            try requireEqual(actual.rail, expected.rail, "\(expected.id) rail")
            try requireEqual(actual.painting, expected.painting, "\(expected.id) painting")
            try requireEqual(actual.railWidth, expected.railWidth, "\(expected.id) r")
            try requireEqual(actual.sideMargin, expected.sideMargin, "\(expected.id) s")
            try requireEqual(actual.topMargin, expected.topMargin, "\(expected.id) t")
            try requireEqual(actual.bottomMargin, expected.bottomMargin, "\(expected.id) b")
            try requireEqual(actual.extraRightDesign, expected.extraRight, "\(expected.id) extraRight")
            if expected.background == "transparent" {
                try require(actual.backgroundColour == nil,
                            "\(expected.id) must expose no backing colour")
                try requireEqual(actual.background, "transparent", "\(expected.id) background literal")
            } else {
                try requireEqual(actual.backgroundColour?.hexString, expected.background,
                                 "\(expected.id) background colour")
            }
            // 12/16 are frameless and 11 is clear acrylic: no rail gradient.
            if actual.rail == .none || actual.rail == .clear {
                try require(MobileFrameCatalog.railPalettes[actual.rail] == nil,
                            "\(expected.id) must not define a rail palette")
            } else {
                try require((MobileFrameCatalog.railPalettes[actual.rail]?.count ?? 0) >= 7,
                            "\(expected.id) rail palette missing")
            }
        }
        // Spot checks named by the acceptance criteria: 01/04/08/11/20.
        try requireEqual(try preset("museumBlack").railWidth, 24, "01 r")
        try requireEqual(try preset("museumBlack").sideMargin, 128, "01 s")
        try requireEqual(try preset("museumBlack").topMargin, 122, "01 t")
        try requireEqual(try preset("museumBlack").bottomMargin, 159, "01 b")
        try requireEqual(try preset("signedEdition").painting, .signature, "04 painting")
        try requireEqual(try preset("signedEdition").bottomMargin, 170, "04 b")
        try requireEqual(try preset("vermilionSeal").extraRightDesign, 132, "08 extra right")
        try requireEqual(try preset("acrylicFloat").background, "transparent", "11 backing")
        try requireEqual(try preset("acrylicFloat").railWidth, 9, "11 r")
        try requireEqual(try preset("midnightPlaque").bottomMargin, 191, "20 b")
        try requireEqual(try preset("midnightPlaque").painting, .plaque, "20 painting")
        return "all 20 presets match section 3.1 rails, treatments, r/s/t/b, backing and 08 extraRight"
    }

    // MARK: - 2. Template default text

    private static func checkCatalogTemplateDefaults() throws -> String {
        let signature = try preset("signedEdition")
        let seal = try preset("vermilionSeal")
        let index = try preset("exhibitionIndex")
        let archive = try preset("archiveRecord")
        let plaque = try preset("midnightPlaque")
        try requireEqual(signature.templateDefaultTexts,
                         [.edition: "3 / 25", .title: "照片标题", .author: "FilmSim"],
                         "04 design sample defaults")
        try requireEqual(seal.templateDefaultTexts,
                         [.title: "照片标题", .author: "FilmSim", .year: "2026",
                          .sealText: "影"], "08 design sample defaults")
        try requireEqual(index.templateDefaultTexts,
                         [.indexNumber: "01", .title: "照片标题", .author: "FilmSim",
                          .series: "PHOTOGRAPHIC  STUDIES", .year: "2026"],
                         "12 design sample defaults")
        try requireEqual(archive.templateDefaultTexts,
                         [.title: "照片标题", .year: "2026", .author: "FilmSim",
                          .archiveID: "FS – A  /  01"], "16 design sample defaults")
        try requireEqual(plaque.templateDefaultTexts,
                         [.title: "照片标题", .author: "FilmSim", .year: "2026"],
                         "20 design sample defaults")
        for documented in documentedPresets
        where !["signedEdition", "vermilionSeal", "exhibitionIndex", "archiveRecord", "midnightPlaque"]
            .contains(documented.id) {
            try requireEqual(try preset(documented.id).templateDefaultTexts,
                             [.title: "照片标题"],
                             "\(documented.id) generic caption title default")
        }

        func rendered(_ plan: MobileFrameCompositionPlan,
                      _ field: MobileFrameTextField) -> String? {
            plan.texts.first { $0.field == field }?
                .lines.map { $0.text }.joined(separator: "\n")
        }
        let fresh = MobileFrameSettings()
        let signaturePlan = makePlan(fresh, signature)
        try requireEqual(rendered(signaturePlan, .title), "照片标题", "04 default title")
        try requireEqual(rendered(signaturePlan, .author), "FilmSim", "04 default author")
        try requireEqual(rendered(signaturePlan, .edition), "3 / 25", "04 default edition")
        try requireEqual(signaturePlan.verticalTexts.count, 0, "04 default has no vertical text")
        if let titleLine = signaturePlan.texts.first(where: { $0.field == .title })?.lines.first {
            try require(abs(titleLine.origin.x + titleLine.width / 2
                            - signaturePlan.design.photoRect.midX) < 0.01,
                        "04 title box is not centered on the photo")
        }
        if let authorLine = signaturePlan.texts.first(where: { $0.field == .author })?.lines.first {
            try require(abs(authorLine.origin.x + authorLine.width
                            - signaturePlan.design.photoRect.maxX) < 0.01,
                        "04 signature box right edge is not aligned to the photo right edge")
        }

        let sealPlan = makePlan(fresh, seal)
        try requireEqual(sealPlan.verticalTexts.first?.glyphs.map { $0.text }.joined(),
                         "照片标题", "08 default vertical title")
        try requireEqual(sealPlan.texts.first?.lines.map { $0.text }.joined(), "FilmSim 2026",
                         "08 default author+year subtitle")
        try requireEqual(sealPlan.seal?.text, "影", "08 default seal text")

        // Year slots inherit the photo date instead of the catalogue's sample
        // year. A custom year still wins, and the photo-level fallback is EXIF
        // capture date, then library-added date.
        let datedPlan = makePlan(MobileFrameSettings(), seal, defaultYear: "2019")
        try requireEqual(datedPlan.texts.first?.lines.map { $0.text }.joined(),
                         "FilmSim 2019", "08 inherited year did not use the photo date")
        var customYear = MobileFrameSettings()
        customYear.setText(MobileFrameTextOverride(mode: .custom, value: "2001"),
                           for: .year, presetID: seal.id)
        let customYearPlan = makePlan(customYear, seal, defaultYear: "2019")
        try requireEqual(customYearPlan.texts.first?.lines.map { $0.text }.joined(),
                         "FilmSim 2001", "custom year was overwritten by the photo date")
        var components = DateComponents()
        components.year = 2019
        components.month = 7
        components.day = 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let captureDate = calendar.date(from: components)!
        components.year = 2024
        let addedDate = calendar.date(from: components)!
        try requireEqual(MobileFrameYear.text(capturedAt: captureDate, addedAt: addedDate), "2019",
                         "EXIF capture year did not win")
        try requireEqual(MobileFrameYear.text(capturedAt: nil, addedAt: addedDate), "2024",
                         "library-added year was not used without EXIF")

        let indexPlan = makePlan(fresh, index)
        try requireEqual(rendered(indexPlan, .indexNumber), "01", "12 default index number")
        try requireEqual(rendered(indexPlan, .title), "照片标题", "12 default title")
        try requireEqual(rendered(indexPlan, .author), "FilmSim", "12 default author")
        try requireEqual(rendered(indexPlan, .series), "PHOTOGRAPHIC  STUDIES", "12 default series")
        try requireEqual(rendered(indexPlan, .year), "2026", "12 default year")

        let archivePlan = makePlan(fresh, archive)
        try requireEqual(rendered(archivePlan, .title), "照片标题   /   2026",
                         "16 default combined title/year line")
        try requireEqual(rendered(archivePlan, .author), "FilmSim", "16 default author")
        try requireEqual(rendered(archivePlan, .archiveID), "FS – A  /  01", "16 default archive id")

        let plaquePlan = makePlan(fresh, plaque)
        try requireEqual(rendered(plaquePlan, .title), "照片标题", "20 default title")
        try requireEqual(rendered(plaquePlan, .author), "FilmSim   ·   2026",
                         "20 default combined author/year line")

        // A generic caption stays off until the user enables it; its template
        // title is the same placeholder and does not add author/year copy.
        let generic = try preset("museumBlack")
        try requireEqual(makePlan(fresh, generic).texts.count, 0,
                         "generic caption off by default")
        return "mockup defaults: 04 3 / 25+FilmSim, 08 山+FilmSim 2026, 12 01+series, 16 FS – A / 01, 20 plaque; title=照片标题"
    }

    // MARK: - 3. Geometry reference

    /// The frame-library detail preview only carries designed copy for the
    /// 展签与版式 group. Other mounts must preview as pure materials, even when
    /// the source photo currently has text or a generic caption enabled.
    private static func checkCataloguePreviewText() throws -> String {
        var base = MobileFrameSettings()
        base.setText(MobileFrameTextOverride(mode: .custom, value: "不应出现"),
                     for: .title, presetID: MobileFrameSettings.defaultPresetID)
        base.setText(MobileFrameTextOverride(mode: .custom, value: "不应出现"),
                     for: .author, presetID: MobileFrameSettings.defaultPresetID)
        base.setSwitch(.genericCaption, on: true, presetID: "museumBlack")
        var exhibitTextCount = 0
        for preset in MobileFrameCatalog.all {
            var source = base
            source.setText(MobileFrameTextOverride(mode: .custom, value: "不应出现"),
                           for: .title, presetID: preset.id)
            source.setSwitch(.genericCaption, on: true, presetID: preset.id)
            let settings = MobileFrameCataloguePreview.settings(base: source,
                                                                preset: preset,
                                                                marginPercent: 100)
            let plan = makePlan(settings, preset)
            if preset.group == .exhibit {
                let hasText = !plan.texts.isEmpty || !plan.verticalTexts.isEmpty || plan.seal != nil
                try require(hasText, "\(preset.id) exhibit preview lost its text")
                exhibitTextCount += 1
            } else {
                try require(plan.texts.isEmpty && plan.verticalTexts.isEmpty && plan.seal == nil,
                            "\(preset.id) non-exhibit preview must not draw text")
            }
        }
        try requireEqual(exhibitTextCount, 5, "exhibit preview text coverage")
        return "catalogue preview: 5 exhibit frames keep designed text; 15 material-only frames stay text-free"
    }

    /// The original design assigns concrete faces per text block; the catalog
    /// must keep those assignments rather than flattening everything to serif.
    private static func checkDesignFontAssignments() throws -> String {
        let signature = try preset("signedEdition")
        let seal = try preset("vermilionSeal")
        let index = try preset("exhibitionIndex")
        let archive = try preset("archiveRecord")
        guard let author = signature.textSlots.first(where: { $0.field == .author }),
              let sealTitle = seal.textSlots.first(where: { $0.field == .title }),
              let indexTitle = index.textSlots.first(where: { $0.field == .title }),
              let archiveTitle = archive.textSlots.first(where: { $0.field == .title }) else {
            throw FrameRegressionFailure(description: "missing documented text slot for font check")
        }
        try require(author.style.family == .handwriting,
                    "04 author must use the design's Snell Roundhand family")
        try requireEqual(author.style.size, 34, "04 author design size")
        try requireEqual(author.style.rotation, 0, "04 author signature stays horizontal")
        try require(sealTitle.style.family == .kai,
                    "08 vertical title must use the design's Kaiti family")
        try requireEqual(sealTitle.style.size, 35, "08 title design size")
        try require(indexTitle.style.family == .sans,
                    "12 index title must use the design's sans family")
        try require(archiveTitle.style.family == .mono,
                    "16 archive title must use the design's mono family")
        return "04=handwriting/34, 08=kai/35, 12=sans, 16=mono"
    }

    private static func checkGeometryReference() throws -> String {
        let p01 = try preset("museumBlack")
        let settings = MobileFrameSettings()
        let resolved = makePlan(settings, p01)
        try requireEqual(resolved.texts.count, 0, "01 reference must have no extra text")
        let layout = resolved.design
        try requireClose(layout.rail, 24, "01 rail")
        try requireClose(layout.side, 152, "01 design side")
        try requireClose(layout.head, 146, "01 design head")
        try requireClose(layout.foot, 159, "01 design foot")
        try requireClose(layout.extraRight, 0, "01 design extraRight")
        try requireClose(layout.extraBottom, 0, "01 design extraBottom")
        try requireEqual(layout.photoRect.origin.x, 152, "01 design photo x")
        try requireEqual(layout.photoRect.origin.y, 146, "01 design photo y")
        try requireEqual(layout.photoRect.width, 1000, "01 design photo width")
        try requireClose(layout.photoRect.height, 666.6666666666666, "01 design photo height")

        let pixel = MobileFramePixelLayout(design: layout, photoWidth: 6000, photoHeight: 4000)
        // Documented formula (section 7.1), evaluated independently from the
        // production catalog: round((r + s * k) * u).
        let u = 6000.0 / 1000.0
        let k = 100.0 / 100.0
        let documentedLeft = Int(((24.0 + 128.0 * k) * u).rounded())
        let documentedRight = Int(((24.0 + 128.0 * k + 0) * u).rounded())
        let documentedTop = Int(((24.0 + 122.0 * k) * u).rounded())
        let documentedBottom = Int(((24.0 + 159.0 * k + 0) * u).rounded())
        try requireEqual(pixel.photoX, 912, "01 left inset")
        try requireEqual(pixel.photoY, 876, "01 top inset")
        try requireEqual(pixel.canvasWidth - pixel.photoX - pixel.photoWidth, 912, "01 right inset")
        try requireEqual(pixel.canvasHeight - pixel.photoY - pixel.photoHeight, 1098, "01 bottom inset")
        try requireEqual(pixel.photoX, documentedLeft, "01 left matches documented formula")
        try requireEqual(pixel.canvasWidth - pixel.photoX - pixel.photoWidth, documentedRight,
                         "01 right matches documented formula")
        try requireEqual(pixel.photoY, documentedTop, "01 top matches documented formula")
        try requireEqual(pixel.canvasHeight - pixel.photoY - pixel.photoHeight, documentedBottom,
                         "01 bottom matches documented formula")
        try requireEqual(pixel.canvasWidth, 7824, "01 framed canvas width")
        try requireEqual(pixel.canvasHeight, 5974, "01 framed canvas height")
        try requireEqual(pixel.photoWidth, 6000, "01 inner photo width")
        try requireEqual(pixel.photoHeight, 4000, "01 inner photo height")
        try requireEqual(pixel.photoX + pixel.photoWidth - 1, 6911, "01 last photo pixel x")
        try requireEqual(pixel.photoY + pixel.photoHeight - 1, 4875, "01 last photo pixel y")
        try requireClose(pixel.scale, 6, "01 pixels per design unit")

        // Turning the frame off returns the untouched photo with zero offsets.
        var disabled = MobileFrameSettings()
        disabled.enabled = false
        try requireEqual(disabled.enabled, false, "disabled flag")
        let off = outputGeometry(disabled)
        try requireEqual(off.canvasWidth, 6000, "disabled canvas width")
        try requireEqual(off.canvasHeight, 4000, "disabled canvas height")
        try requireEqual(off.photoX, 0, "disabled photo x offset")
        try requireEqual(off.photoY, 0, "disabled photo y offset")
        try requireEqual(off.photoWidth, 6000, "disabled photo width")
        try requireEqual(off.photoHeight, 4000, "disabled photo height")
        try require(MobileFramePlanBuilder.plan(settings: disabled, photoPixelWidth: 6000,
                                                photoPixelHeight: 4000) == nil,
                    "disabled frame must produce no composition plan")
        try require(MobileFramePlanBuilder.plan(settings: nil, photoPixelWidth: 6000,
                                                photoPixelHeight: 4000) == nil,
                    "absent frame settings must produce no composition plan")
        return "01 6000x4000 -> insets 912/876/912/1098, canvas 7824x5974, photo (912,876)...(6911,4875); off = 6000x4000 at zero"
    }

    private static func checkGeometryExtraRight() throws -> String {
        let p08 = try preset("vermilionSeal")
        let plan08 = makePlan(MobileFrameSettings(), p08)
        try requireClose(plan08.design.extraRight, 132, "08 design extraRight")
        try requireClose(plan08.design.side, 103, "08 design side")
        try requireClose(plan08.design.head, 105, "08 design head")
        try requireClose(plan08.design.foot, 108, "08 design foot")
        let pixel = MobileFramePixelLayout(design: plan08.design,
                                           photoWidth: 6000, photoHeight: 4000)
        try requireEqual(pixel.photoX, 618, "08 left inset")
        let right = pixel.canvasWidth - pixel.photoX - pixel.photoWidth
        try requireEqual(right, 1410, "08 right inset")
        try requireEqual(right - pixel.photoX, 792, "08 right is 132 design units wider than left")
        try requireEqual(pixel.photoY, 630, "08 top inset")
        try requireEqual(pixel.canvasHeight - pixel.photoY - pixel.photoHeight, 762, "08 bottom inset")
        try requireEqual(pixel.canvasWidth, 8028, "08 framed canvas width")
        try requireEqual(pixel.canvasHeight, 5392, "08 framed canvas height")
        for documented in documentedPresets where documented.id != "vermilionSeal" {
            let current = try preset(documented.id)
            let currentPlan = makePlan(MobileFrameSettings(), current)
            try requireClose(currentPlan.design.extraRight, 0,
                             "\(documented.id) must not carry extraRight")
            let currentPixel = MobileFramePixelLayout(design: currentPlan.design,
                                                      photoWidth: 6000, photoHeight: 4000)
            let currentRight = currentPixel.canvasWidth - currentPixel.photoX - currentPixel.photoWidth
            try requireEqual(currentRight, currentPixel.photoX,
                             "\(documented.id) must keep equal side insets")
        }
        return "08 at 6000 wide: right inset 1410 vs left 618, difference 792; all other presets symmetric"
    }

    // MARK: - 4. Long-edge solving

    private static func checkLongEdge4096() throws -> String {
        let p01 = try preset("museumBlack")
        let layout = makeDesign(p01, margin: 100, photoWidth: 6000, photoHeight: 4000)
        let dimensions: (Int) -> (width: Int, height: Int)? = {
            innerDimensions(longEdge: $0, nativeWidth: 6000, nativeHeight: 4000)
        }
        guard let solution = MobileFrameLayoutSolver.solve(
            nativeLongEdge: 6000, limit: 4096, designLayout: layout,
            innerDimensions: dimensions) else {
            throw FrameRegressionFailure(description: "4096 limit produced no solution")
        }
        try requireEqual(solution.requestedInnerLongEdge, 3141, "4096 requested inner long edge")
        try requireEqual(solution.innerWidth, 3141, "4096 inner width")
        try requireEqual(solution.innerHeight, 2094, "4096 inner height")
        try requireEqual(solution.pixelLayout.canvasWidth, 4095, "4096 framed canvas width")
        try requireEqual(solution.pixelLayout.canvasHeight, 3128, "4096 framed canvas height")
        try require(solution.pixelLayout.outerLongEdge <= 4096, "4096 solution exceeds the limit")
        try requireEqual(solution.pixelLayout.photoX, 477, "4096 left inset")
        try requireEqual(solution.pixelLayout.photoY, 459, "4096 top inset")
        guard let next = dimensions(3142) else {
            throw FrameRegressionFailure(description: "3:2 rounding produced no 3142 dimensions")
        }
        try requireEqual(next.width, 3142, "3142 inner width")
        try requireEqual(next.height, 2095, "3142 inner height")
        let over = MobileFramePixelLayout(design: layout,
                                          photoWidth: next.width, photoHeight: next.height)
        try require(over.outerLongEdge > 4096,
                    "3142 inner long edge unexpectedly still fits 4096 (canvas \(over.canvasWidth)x\(over.canvasHeight))")
        guard let nextUp = dimensions(solution.requestedInnerLongEdge + 1) else {
            throw FrameRegressionFailure(description: "one pixel above the solution has no dimensions")
        }
        let nextUpPixel = MobileFramePixelLayout(design: layout, photoWidth: nextUp.width,
                                                 photoHeight: nextUp.height)
        try require(nextUpPixel.outerLongEdge > 4096,
                    "solver did not return the maximal fitting size")
        return "limit 4096 -> inner 3141x2094, framed 4095x3128; 3142x2095 exceeds the limit"
    }

    private static func checkLongEdgeSmallerLimits() throws -> String {
        let p01 = try preset("museumBlack")
        let layout = makeDesign(p01, margin: 100, photoWidth: 6000, photoHeight: 4000)
        let dimensions: (Int) -> (width: Int, height: Int)? = {
            innerDimensions(longEdge: $0, nativeWidth: 6000, nativeHeight: 4000)
        }
        var requested: [Int] = []
        for limit in [1080, 2048, 4096] {
            guard let solution = MobileFrameLayoutSolver.solve(
                nativeLongEdge: 6000, limit: limit, designLayout: layout,
                innerDimensions: dimensions) else {
                throw FrameRegressionFailure(description: "\(limit) limit produced no solution")
            }
            try require(solution.pixelLayout.outerLongEdge <= limit,
                        "\(limit) solution exceeds the limit")
            try require(solution.innerWidth > 0 && solution.innerHeight > 0,
                        "\(limit) solution has an empty inner photo")
            requested.append(solution.requestedInnerLongEdge)
            guard let next = dimensions(solution.requestedInnerLongEdge + 1) else {
                throw FrameRegressionFailure(description: "\(limit) next request has no dimensions")
            }
            let nextPixel = MobileFramePixelLayout(design: layout, photoWidth: next.width,
                                                   photoHeight: next.height)
            try require(nextPixel.outerLongEdge > limit,
                        "\(limit) solution \(solution.requestedInnerLongEdge) is not maximal")
            let native = MobileFramePixelLayout(design: layout, photoWidth: 6000, photoHeight: 4000)
            try require(native.outerLongEdge > limit,
                        "\(limit) native-size layout unexpectedly fits the limit")
        }
        try requireEqual(requested, requested.sorted(),
                         "requested inner long edge must be monotonic in the limit")
        // A closure that ignores the request (always the native size) must
        // produce nil instead of an over-limit solution.
        let fixed: (Int) -> (width: Int, height: Int)? = { _ in (width: 6000, height: 4000) }
        try require(MobileFrameLayoutSolver.solve(nativeLongEdge: 6000, limit: 4096,
                                                  designLayout: layout,
                                                  innerDimensions: fixed) == nil,
                    "an impossible request must produce no solution")
        // Requests that the post-processor rejects must be skipped, not forced.
        let evenOnly: (Int) -> (width: Int, height: Int)? = { edge in
            guard edge % 2 == 0 else { return nil }
            return innerDimensions(longEdge: edge, nativeWidth: 6000, nativeHeight: 4000)
        }
        guard let even = MobileFrameLayoutSolver.solve(nativeLongEdge: 6000, limit: 4096,
                                                       designLayout: layout,
                                                       innerDimensions: evenOnly) else {
            throw FrameRegressionFailure(description: "even-only closure produced no solution")
        }
        try require(even.requestedInnerLongEdge % 2 == 0,
                    "solver reported a rejected odd request \(even.requestedInnerLongEdge)")
        try require(even.pixelLayout.outerLongEdge <= 4096, "even-only solution exceeds the limit")
        try requireEqual(even.requestedInnerLongEdge, 3140, "even-only maximal request")
        return "4096/2048/1080 monotonic and maximal; impossible and rejected requests corrected downward"
    }

    // MARK: - 5. Scenario grid

    private static func checkScenarioGrid() throws -> String {
        let aspects: [(width: Int, height: Int)] = [
            (6000, 4000),
            (4000, 5000),
            (4000, 4000)
        ]
        let margins = [60, 100, 160]
        var scenarios = 0
        for documented in documentedPresets {
            let current = try preset(documented.id)
            for aspect in aspects {
                for margin in margins {
                    scenarios += 1
                    var settings = MobileFrameSettings()
                    settings.enabled = true
                    settings.setMargin(margin, for: current.id)
                    let resolved = makePlan(settings, current,
                                            width: aspect.width, height: aspect.height)
                    let layout = resolved.design
                    try requireEqual(layout.marginPercent, margin,
                                     "\(current.id) margin not normalized")
                    try requireEqual(layout.extraBottom, 0,
                                     "\(current.id) untexted grid scenario reserved extra bottom")
                    let photoWidth = aspect.width
                    let photoHeight = aspect.height
                    let u = Double(photoWidth) / 1000
                    let pixel = MobileFramePixelLayout(design: layout,
                                                       photoWidth: photoWidth,
                                                       photoHeight: photoHeight)
                    try requireEqual(pixel.photoWidth, photoWidth, "\(current.id) inner width")
                    try requireEqual(pixel.photoHeight, photoHeight, "\(current.id) inner height")
                    try require(pixel.photoX >= 0 && pixel.photoY >= 0,
                                "\(current.id) negative photo offset")
                    try require(pixel.canvasWidth > pixel.photoWidth
                                    && pixel.canvasHeight > pixel.photoHeight,
                                "\(current.id) canvas is not larger than the photo")
                    try require(pixel.photoX + pixel.photoWidth <= pixel.canvasWidth,
                                "\(current.id) photo exceeds canvas width")
                    try require(pixel.photoY + pixel.photoHeight <= pixel.canvasHeight,
                                "\(current.id) photo exceeds canvas height")
                    // Photo edges equal the design-to-pixel mapping, rounded once.
                    let left = pixel.photoX
                    let right = pixel.canvasWidth - pixel.photoX - pixel.photoWidth
                    let top = pixel.photoY
                    let bottom = pixel.canvasHeight - pixel.photoY - pixel.photoHeight
                    try requireEqual(left, Int((layout.side * u).rounded()),
                                     "\(current.id) left inset mapping")
                    try requireEqual(right, Int(((layout.side + layout.extraRight) * u).rounded()),
                                     "\(current.id) right inset mapping")
                    try requireEqual(top, Int((layout.head * u).rounded()),
                                     "\(current.id) top inset mapping")
                    try requireEqual(bottom,
                                     Int(((layout.rail + layout.foot + layout.extraBottom) * u).rounded()),
                                     "\(current.id) bottom inset mapping")
                    try requireEqual(left + photoWidth + right, pixel.canvasWidth,
                                     "\(current.id) width continuity")
                    try requireEqual(top + photoHeight + bottom, pixel.canvasHeight,
                                     "\(current.id) height continuity")
                    // The mat contains the photo and stays inside the canvas.
                    let mat = layout.matRect
                    try require(mat.minX >= -0.0001 && mat.minY >= -0.0001
                                    && mat.maxX <= layout.canvasSize.width + 0.0001
                                    && mat.maxY <= layout.canvasSize.height + 0.0001,
                                "\(current.id) mat leaves the canvas")
                    try require(layout.photoRect.minX >= mat.minX - 0.0001
                                    && layout.photoRect.minY >= mat.minY - 0.0001
                                    && layout.photoRect.maxX <= mat.maxX + 0.0001
                                    && layout.photoRect.maxY <= mat.maxY + 0.0001,
                                "\(current.id) photo leaves the mat")
                    if current.id == "vermilionSeal" {
                        try require(layout.extraRight > 0, "08 grid lost extraRight")
                        try require(right > left, "08 grid right inset must exceed left")
                        if photoWidth == 6000 {
                            try requireEqual(right - left, 792, "08 6000-wide right offset")
                        }
                    } else {
                        try requireEqual(layout.extraRight, 0, "\(current.id) extraRight must be 0")
                        try requireEqual(right, left, "\(current.id) side insets must be equal")
                    }
                }
            }
        }
        try requireEqual(scenarios, 180, "scenario count")
        return "180 scenarios (20 presets x 3 aspects x 60/100/160) in bounds, integral and continuous"
    }

    private static func checkTinyAndEdgePhotos() throws -> String {
        let margins = [60, 100, 160]
        var layouts = 0
        for documented in documentedPresets {
            let current = try preset(documented.id)
            for margin in margins {
                var settings = MobileFrameSettings()
                settings.enabled = true
                settings.setMargin(margin, for: current.id)
                let resolved = makePlan(settings, current, width: 32, height: 21)
                layouts += 1
                let pixel = MobileFramePixelLayout(design: resolved.design,
                                                   photoWidth: 32, photoHeight: 21)
                try require(pixel.photoWidth >= 1 && pixel.photoHeight >= 1,
                            "\(current.id) tiny photo became empty")
                try require(pixel.canvasWidth > pixel.photoWidth
                                && pixel.canvasHeight > pixel.photoHeight,
                            "\(current.id) tiny canvas is not larger than the photo")
                try require(pixel.photoX >= 0 && pixel.photoY >= 0,
                            "\(current.id) tiny layout has a negative offset")
                try require(pixel.photoX + pixel.photoWidth <= pixel.canvasWidth
                                && pixel.photoY + pixel.photoHeight <= pixel.canvasHeight,
                            "\(current.id) tiny photo leaves its canvas")
            }
            for size in [(1080, 1920), (1920, 1080), (6500, 2400), (5999, 4001)] {
                let resolved = makePlan(MobileFrameSettings(), current,
                                        width: size.0, height: size.1)
                layouts += 1
                let pixel = MobileFramePixelLayout(design: resolved.design,
                                                   photoWidth: size.0, photoHeight: size.1)
                try requireEqual(pixel.photoWidth, size.0, "\(current.id) odd inner width")
                try requireEqual(pixel.photoHeight, size.1, "\(current.id) odd inner height")
                try require(pixel.canvasWidth > pixel.photoWidth
                                && pixel.canvasHeight > pixel.photoHeight,
                            "\(current.id) edge-aspect canvas is not larger than the photo")
                try require(pixel.photoX + pixel.photoWidth <= pixel.canvasWidth
                                && pixel.photoY + pixel.photoHeight <= pixel.canvasHeight,
                            "\(current.id) edge-aspect photo leaves its canvas")
            }
        }
        return "\(layouts) tiny/edge-aspect layouts: photo >= 1 px, canvas larger and photo contained"
    }

    // MARK: - 6. Text resolver

    private static let sampleFieldValues: [MobileFrameTextField: String] = [
        .title: "海湾小屋",
        .author: "张三",
        .year: "2026",
        .note: "夏天，海边",
        .edition: "3 / 25",
        .sealText: "山",
        .indexNumber: "001",
        .series: "PHOTOGRAPHIC STUDIES",
        .archiveID: "FS - A 001"
    ]

    private static func populatedSettings(for preset: MobileFramePreset) -> MobileFrameSettings {
        var settings = MobileFrameSettings()
        settings.enabled = true
        for field in preset.textFields {
            settings.setText(
                MobileFrameTextOverride(mode: .custom,
                                        value: sampleFieldValues[field] ?? "示例"),
                for: field, presetID: preset.id)
        }
        if preset.supportsGenericCaption {
            settings.setSwitch(.genericCaption, on: true, presetID: preset.id)
        }
        settings.signature.kind = .text
        settings.signature.text = "Li Yang"
        return settings
    }

    private static func checkTextPlacements() throws -> String {
        var placements = 0
        for documented in documentedPresets {
            let current = try preset(documented.id)
            let resolved = makePlan(populatedSettings(for: current), current)
            let canvas = resolved.canvasSize
            try require(resolved.design.photoRect.minX >= 0
                            && resolved.design.photoRect.minY >= 0,
                        "\(current.id) photo origin is negative")
            try require(resolved.design.photoRect.maxX <= canvas.width
                            && resolved.design.photoRect.maxY <= canvas.height,
                        "\(current.id) photo leaves the canvas")
            for text in resolved.texts {
                try require(!text.lines.isEmpty,
                            "\(current.id) \(text.field.rawValue) has no lines")
                for line in text.lines {
                    try require(!line.text.isEmpty,
                                "\(current.id) \(text.field.rawValue) empty line")
                    placements += 1
                    let bounds = textBounds(line,
                                            rotation: line.rotation != 0 ? line.rotation : text.rotation)
                    try requireInside(bounds, canvas: canvas,
                                      "\(current.id) \(text.field.rawValue) line")
                }
            }
            for vertical in resolved.verticalTexts {
                for glyph in vertical.glyphs {
                    placements += 1
                    let width = glyph.size
                    let height = glyph.rotation == 0 ? glyph.size : max(glyph.size, glyph.lineWidth)
                    let bounds = CGRect(x: glyph.center.x - width / 2,
                                        y: glyph.center.y - height / 2,
                                        width: width, height: height)
                    try requireInside(bounds, canvas: canvas,
                                      "\(current.id) vertical \(glyph.text)")
                }
            }
            if let seal = resolved.seal {
                try requireInside(seal.rect, canvas: canvas, "\(current.id) seal")
            }
            if let plaque = resolved.plaqueRect {
                try requireInside(plaque, canvas: canvas, "\(current.id) plaque")
            }
            if let accent = resolved.indexAccentRect {
                try requireInside(accent, canvas: canvas, "\(current.id) index accent")
            }
            if let barcode = resolved.barcode {
                try requireInside(barcode.rect, canvas: canvas, "\(current.id) barcode")
            }
            if let signature = resolved.signature {
                placements += 1
                try requireInside(signature.rect, canvas: canvas, "\(current.id) signature")
                try require(!signature.rect.intersects(resolved.design.photoRect),
                            "\(current.id) signature overlaps the photo")
            }
        }
        return "\(placements) resolved placements stay inside the design canvas; signatures stay outside the photo"
    }

    private static func checkTextModes() throws -> String {
        let p08 = try preset("vermilionSeal")
        let p12 = try preset("exhibitionIndex")
        let p01 = try preset("museumBlack")

        // Inherit draws the template default.
        let inheritPlan = makePlan(MobileFrameSettings(), p12)
        try requireEqual(inheritPlan.texts.first { $0.field == .series }?.lines.map { $0.text },
                         ["PHOTOGRAPHIC  STUDIES"], "12 inherited series default")
        let sealPlan = makePlan(MobileFrameSettings(), p08)
        try requireEqual(sealPlan.seal?.text, "影", "08 inherited seal default")

        // Custom uses the literal value. Title/author are shared fields, so
        // use separate settings to avoid one preset overwriting the other.
        var custom08 = MobileFrameSettings()
        custom08.setText(MobileFrameTextOverride(mode: .custom, value: "山水清音"),
                         for: .title, presetID: p08.id)
        try requireEqual(makePlan(custom08, p08).verticalTexts.first?.glyphs.map { $0.text },
                         ["山", "水", "清", "音"], "08 custom vertical title")
        var custom12 = MobileFrameSettings()
        custom12.setText(MobileFrameTextOverride(mode: .custom, value: "海湾"),
                         for: .title, presetID: p12.id)
        custom12.setText(MobileFrameTextOverride(mode: .custom, value: "个人署名"),
                         for: .author, presetID: p12.id)
        let custom12Plan = makePlan(custom12, p12)
        try requireEqual(custom12Plan.texts.first { $0.field == .title }?.lines.map { $0.text },
                         ["海湾"], "12 custom title")
        try requireEqual(custom12Plan.texts.first { $0.field == .author }?.lines.map { $0.text },
                         ["个人署名"], "12 custom author")

        // Hidden draws nothing but keeps the stored value.
        var hidden = MobileFrameSettings()
        hidden.setText(MobileFrameTextOverride(mode: .hidden, value: "山水清音"),
                       for: .title, presetID: p08.id)
        hidden.setText(MobileFrameTextOverride(mode: .hidden, value: "印"),
                       for: .sealText, presetID: p08.id)
        let hiddenPlan = makePlan(hidden, p08)
        try require(hiddenPlan.verticalTexts.isEmpty, "08 hidden title was still drawn")
        try require(hiddenPlan.seal == nil, "08 hidden seal was still drawn")
        try requireEqual(hidden.textOverride(.title, presetID: p08.id).mode, .hidden,
                         "08 hidden title mode not retained")
        try requireEqual(hidden.textOverride(.title, presetID: p08.id).value, "山水清音",
                         "08 hidden title value not retained")
        try requireEqual(hidden.textOverride(.sealText, presetID: p08.id).value, "印",
                         "08 hidden seal value not retained")
        var hiddenSeries = MobileFrameSettings()
        hiddenSeries.setText(MobileFrameTextOverride(mode: .hidden,
                                                     value: "PHOTOGRAPHIC STUDIES"),
                             for: .series, presetID: p12.id)
        try require(makePlan(hiddenSeries, p12).texts.allSatisfy { $0.field != .series },
                    "12 hidden series fell back to the template default")

        // Empty custom stays empty and never back-fills the template default.
        var empty = MobileFrameSettings()
        empty.setText(MobileFrameTextOverride(mode: .custom, value: ""),
                      for: .series, presetID: p12.id)
        empty.setText(MobileFrameTextOverride(mode: .custom, value: ""),
                      for: .sealText, presetID: p08.id)
        try require(makePlan(empty, p12).texts.allSatisfy { $0.field != .series },
                    "empty custom series was back-filled")
        try require(makePlan(empty, p08).seal == nil, "empty custom seal text was back-filled")
        try requireEqual(empty.textOverride(.series, presetID: p12.id).value, "",
                         "empty custom series value lost")

        // A generic caption stays off until switched on.
        var caption = MobileFrameSettings()
        caption.setText(MobileFrameTextOverride(mode: .custom, value: "海湾"),
                        for: .title, presetID: p01.id)
        try require(makePlan(caption, p01).texts.isEmpty,
                    "01 drew a generic caption before the switch was enabled")
        caption.setSwitch(.genericCaption, on: true, presetID: p01.id)
        try requireEqual(makePlan(caption, p01).texts.first { $0.field == .title }?.lines.map { $0.text },
                         ["海湾"], "01 generic caption did not draw")

        // resetText restores inheritance.
        var reset = hidden
        reset.resetText(for: .title, presetID: p08.id)
        reset.resetText(for: .sealText, presetID: p08.id)
        try requireEqual(makePlan(reset, p08).seal?.text, "影", "08 reset seal did not inherit")
        return "inherit/custom/hidden/empty-custom and generic-caption default all correct"
    }

    private static func captionSettings(_ id: String, signature: Bool) -> MobileFrameSettings {
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.setSwitch(.genericCaption, on: true, presetID: id)
        for field in [MobileFrameTextField.title, .author, .year, .note] {
            settings.setText(MobileFrameTextOverride(mode: .custom,
                                                     value: sampleFieldValues[field] ?? "示例"),
                             for: field, presetID: id)
        }
        if signature {
            settings.signature.kind = .text
            settings.signature.text = "Li Yang"
        }
        return settings
    }

    private static func captionBlockBounds(_ plan: MobileFrameCompositionPlan)
        -> (top: Double, bottom: Double)? {
        var top = Double.infinity
        var bottom = -Double.infinity
        var found = false
        for text in plan.texts {
            for line in text.lines {
                found = true
                top = min(top, Double(line.origin.y))
                bottom = max(bottom, Double(line.origin.y + line.height))
            }
        }
        return found ? (top, bottom) : nil
    }

    /// A generic caption without a personal signature hugs the existing bottom
    /// mat edge; the band only grows when the caption itself no longer fits.
    /// The seal wording is a stamping choice, not a per-frame label. Switching
    /// 01 -> 08 -> 01 must keep the user's 印文, and older per-preset storage
    /// must migrate into the shared slot.
    private static func checkSealWordingShared() throws -> String {
        let sealPreset = try preset("vermilionSeal")
        let otherPreset = try preset("museumBlack")
        var settings = MobileFrameSettings()
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "山水"),
                         for: .sealText, presetID: sealPreset.id)
        try requireEqual(settings.textOverride(.sealText, presetID: sealPreset.id).value, "山水",
                         "seal wording missing after edit")
        settings.presetID = otherPreset.id
        try requireEqual(settings.textOverride(.sealText, presetID: otherPreset.id).value, "山水",
                         "seal wording reset after switching to 01")
        try requireEqual(makePlan(settings, otherPreset).seal, nil,
                         "01 unexpectedly rendered the seal")
        settings.presetID = sealPreset.id
        try requireEqual(makePlan(settings, sealPreset).seal?.text, "山水",
                         "seal wording lost after returning to 08")

        // Explicit reset still restores the template's 影.
        settings.resetText(for: .sealText, presetID: sealPreset.id)
        try requireEqual(makePlan(settings, sealPreset).seal?.text, "影",
                         "explicit seal reset did not inherit 影")

        let legacy = """
        {"enabled":true,"presetID":"vermilionSeal",
         "templateText":{"vermilionSeal":{"sealText":{"mode":"custom","value":"旧印"}}},
         "sharedText":{}}
        """
        let migrated = try JSONDecoder().decode(MobileFrameSettings.self, from: Data(legacy.utf8))
        try requireEqual(migrated.textOverride(.sealText, presetID: sealPreset.id).value, "旧印",
                         "legacy per-preset 印文 did not migrate")
        try requireEqual(migrated.templateText[sealPreset.id]?["sealText"], nil,
                         "legacy 印文 was left in template storage")
        return "印文 is shared across frame switching, explicit reset inherits 山, and legacy per-preset storage migrates"
    }

    private static func checkGenericCaptionOnly(_ id: String) throws -> String {
        let current = try preset(id)
        var base = MobileFrameSettings()
        base.enabled = true
        let plain = makePlan(base, current)
        let resolved = makePlan(captionSettings(id, signature: false), current)
        try requireEqual(resolved.design.photoRect, plain.design.photoRect,
                         "\(id) lone generic caption changed the photo rect")
        guard let block = captionBlockBounds(resolved), resolved.texts.count == 4 else {
            throw FrameRegressionFailure(
                description: "\(id) lone generic caption did not draw all four fields")
        }
        let photoBottom = Double(resolved.design.photoRect.maxY)
        let bandBottom = photoBottom + resolved.design.foot + resolved.design.extraBottom
            - MobileFrameTextResolver.gap
        try require(block.top >= photoBottom,
                    "\(id) lone caption starts above the photo (y=\(block.top), "
                    + "photo bottom=\(photoBottom))")
        try requireClose(block.bottom, bandBottom,
                         "\(id) lone caption is not anchored to the bottom mat edge",
                         tolerance: 0.01)
        try require(Double(resolved.design.canvasSize.height) - block.bottom
                        >= MobileFrameTextResolver.gap - 0.001,
                    "\(id) lone caption is closer than the 1.2% gap to the canvas bottom")
        for text in resolved.texts {
            for line in text.lines {
                try requireInside(textBounds(line, rotation: line.rotation),
                                  canvas: resolved.canvasSize,
                                  "\(id) lone \(text.field.rawValue) line")
            }
        }
        if id == "trayFrame" {
            // 29 design units of card cannot hold four caption lines: the band
            // must grow for the caption itself (previously only signatures did).
            try require(resolved.design.extraBottom > 0,
                        "\(id) tight bottom band did not grow for the caption "
                        + "(extraBottom=\(resolved.design.extraBottom))")
        } else {
            try requireEqual(resolved.design.extraBottom, 0,
                             "\(id) roomy bottom band unnecessarily grew for a lone caption")
        }
        return "\(id) lone caption bottom-anchored at \(block.bottom) (photo bottom \(photoBottom)), "
            + "extraBottom=\(resolved.design.extraBottom)"
    }

    /// A generic caption plus a personal signature stack in the bottom band:
    /// the caption starts below the photo, the signature follows it, and the
    /// band grows by whatever both need.
    private static func checkGenericCaptionWithSignature(_ id: String) throws -> String {
        let current = try preset(id)
        var base = MobileFrameSettings()
        base.enabled = true
        let plain = makePlan(base, current)
        let resolved = makePlan(captionSettings(id, signature: true), current)
        try requireEqual(resolved.design.photoRect, plain.design.photoRect,
                         "\(id) caption+signature changed the photo rect")
        guard let signature = resolved.signature else {
            throw FrameRegressionFailure(
                description: "\(id) caption+signature resolved no signature")
        }
        guard let block = captionBlockBounds(resolved), resolved.texts.count == 4 else {
            throw FrameRegressionFailure(
                description: "\(id) caption+signature did not draw all four caption fields")
        }
        let photoBottom = Double(resolved.design.photoRect.maxY)
        try requireClose(block.top, photoBottom + MobileFrameTextResolver.gap,
                         "\(id) stacked caption does not start right below the photo",
                         tolerance: 0.01)
        try require(signature.rect.minY >= block.bottom - 0.001,
                    "\(id) signature overlaps the caption (signature y="
                    + "\(signature.rect.minY), caption bottom=\(block.bottom))")
        try require(resolved.design.extraBottom > 0,
                    "\(id) caption+signature did not grow the bottom band "
                    + "(extraBottom=\(resolved.design.extraBottom))")
        try requireClose(Double(resolved.design.canvasSize.height
                                    - plain.design.canvasSize.height),
                         resolved.design.extraBottom,
                         "\(id) caption+signature extraBottom did not enlarge the canvas",
                         tolerance: 0.001)
        try requireInside(signature.rect, canvas: resolved.canvasSize,
                          "\(id) stacked signature")
        for text in resolved.texts {
            for line in text.lines {
                try requireInside(textBounds(line, rotation: line.rotation),
                                  canvas: resolved.canvasSize,
                                  "\(id) stacked \(text.field.rawValue) line")
            }
        }
        return "\(id) caption below photo at \(block.top), signature at \(signature.rect.minY) "
            + "below caption bottom \(block.bottom), extraBottom=\(resolved.design.extraBottom)"
    }

    private static func checkLongTitleWarning() throws -> String {
        let p01 = try preset("museumBlack")
        let p12 = try preset("exhibitionIndex")
        var settings = MobileFrameSettings()
        settings.setSwitch(.genericCaption, on: true, presetID: p01.id)
        // 41 extended grapheme clusters: 20 decomposed accented letters plus 21
        // flag emoji (two scalars each). The resolver must never split them.
        let title = String(repeating: "e\u{301}", count: 20)
            + String(repeating: "🇨🇳", count: 21)
        try requireEqual(title.count, 41, "grapheme fixture count")
        settings.setText(MobileFrameTextOverride(mode: .custom, value: title),
                         for: .title, presetID: p01.id)
        try requireEqual(settings.textOverride(.title, presetID: p01.id).value, title,
                         "sanitizer unexpectedly changed the grapheme fixture")
        let resolved = makePlan(settings, p01)
        let warning = resolved.warnings.first { $0.field == .title }
        try require(warning != nil, "over-long title produced no warning")
        try require(warning?.message.contains("作品名") == true,
                    "warning does not name the field")
        try require(warning?.message.contains("40") == true,
                    "warning does not name the 40 limit")
        guard let titleText = resolved.texts.first(where: { $0.field == .title }) else {
            throw FrameRegressionFailure(description: "over-long title was not laid out at all")
        }
        let joined = titleText.lines.map { $0.text }.joined()
        try requireEqual(joined, title, "title was silently truncated or split inside a grapheme")
        try require(titleText.lines.count <= 2, "title exceeded the documented two-line slot")

        // A fixed single-line field reports overflow too, without truncating.
        let index = String(repeating: "0", count: 25)
        var indexSettings = MobileFrameSettings()
        indexSettings.setText(MobileFrameTextOverride(mode: .custom, value: index),
                              for: .indexNumber, presetID: p12.id)
        let indexPlan = makePlan(indexSettings, p12)
        try require(indexPlan.warnings.contains { $0.field == .indexNumber },
                    "over-long index number produced no warning")
        let indexText = indexPlan.texts.first { $0.field == .indexNumber }
        try requireEqual(indexText?.lines.map { $0.text }.joined(), index,
                         "fixed single-line text was truncated")
        return "41-grapheme title warns and keeps every cluster; fixed 25-character index warns and is intact"
    }

    private static func checkSealAppearance() throws -> String {
        let p08 = try preset("vermilionSeal")
        let defaults = makePlan(MobileFrameSettings(), p08)
        guard let seal = defaults.seal else {
            throw FrameRegressionFailure(description: "08 default seal missing")
        }
        try requireEqual(seal.text, "影", "08 default seal text")
        try requireEqual(seal.font, .chongxi, "08 default seal font")
        try requireEqual(seal.style, .cinnabar, "08 default seal style")
        try require(abs(seal.rect.width - 30.4) < 0.01 && abs(seal.rect.height - 40) < 0.01,
                    "08 default seal size")
        try requireInside(seal.rect, canvas: defaults.canvasSize, "08 default seal rect")

        try requireEqual(MobileSealText.sanitize("AB影1朱印山水清音"), "影朱印山水清",
                         "seal text must keep Han characters and cap at six")
        try requireEqual(MobileSealText.sanitize("。，、"), "",
                         "seal punctuation must be rejected")

        var custom = MobileFrameSettings()
        custom.setText(MobileFrameTextOverride(mode: .custom, value: "李洋之印"),
                       for: .sealText, presetID: p08.id)
        custom.sealPreset = nil
        custom.sealFont = .shuowen
        custom.sealStyle = .oldCinnabar
        custom.setSealScale(1.4)
        custom.clamp()
        let customPlan = makePlan(custom, p08)
        guard let customSeal = customPlan.seal else {
            throw FrameRegressionFailure(description: "08 custom seal missing")
        }
        try requireEqual(customSeal.text, "李洋之印", "08 custom seal text")
        try requireEqual(customSeal.font, .shuowen, "08 custom seal font")
        try requireEqual(customSeal.style, .oldCinnabar, "08 custom seal style")
        try require(abs(customSeal.rect.width - 44.8) < 0.01,
                    "08 seal scale must resize the square")
        try requireInside(customSeal.rect, canvas: customPlan.canvasSize,
                          "08 scaled seal rect")

        // Stored seal appearance survives the same Codable path as the photo.
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(MobileFrameSettings.self, from: encoded)
        try requireEqual(decoded.sealFont, .shuowen, "seal font round-trip")
        try requireEqual(decoded.sealStyle, .oldCinnabar, "seal style round-trip")
        try requireEqual(decoded.sealScale, 1.4, "seal scale round-trip")

        var clamped = custom
        clamped.sealScale = 99
        clamped.clamp()
        try requireEqual(clamped.sealScale, 1.6, "seal scale upper clamp")
        clamped.sealScale = 0.01
        clamped.clamp()
        try requireEqual(clamped.sealScale, 0.6, "seal scale lower clamp")
        let old = try JSONDecoder().decode(MobileFrameSettings.self,
            from: Data(#"{"presetID":"vermilionSeal","enabled":true}"#.utf8))
        try requireEqual(makePlan(old, p08).seal?.text, "影", "legacy inherited stamp")
        try requireEqual(old.sealPreset, nil, "legacy stamp rendering")
        for style in SealDesign.Style.allCases {
            var fresh = MobileFrameSettings()
            fresh.presetID = p08.id
            fresh.sealPreset = style
            fresh.setText(.init(mode: .custom, value: "清風明月入懷"), for: .sealText, presetID: p08.id)
            let saved = try JSONDecoder().decode(MobileFrameSettings.self, from: JSONEncoder().encode(fresh))
            let placement = makePlan(saved, p08).seal
            try requireEqual(placement?.preset, style, "seal preset round trip")
            try requireEqual(placement?.text, "清風明月入懷", "six-character round trip")
        }
        return "08 SwiftSeal: 1-6 Han, three presets, legacy square and scale"
    }

    private static func checkSealAndVerticalText() throws -> String {
        let p08 = try preset("vermilionSeal")
        var settings = MobileFrameSettings()
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "山水清音"),
                         for: .title, presetID: p08.id)
        let resolved = makePlan(settings, p08)
        guard let vertical = resolved.verticalTexts.first(where: { $0.field == .title }) else {
            throw FrameRegressionFailure(description: "08 did not resolve a vertical title")
        }
        try requireEqual(vertical.glyphs.map { $0.text }, ["山", "水", "清", "音"],
                         "08 vertical glyph order")
        let ys = vertical.glyphs.map { $0.center.y }
        try requireEqual(ys, ys.sorted(), "08 vertical glyphs are not ordered top to bottom")
        try require(vertical.glyphs.allSatisfy { $0.size > 0 }, "08 vertical glyph size")
        // Non-CJK titles are one rotated line, never split character by
        // character. The same layout applies to digits and other scripts.
        var latin = MobileFrameSettings()
        latin.setText(MobileFrameTextOverride(mode: .custom, value: "AB 12"),
                      for: .title, presetID: p08.id)
        let latinPlan = makePlan(latin, p08)
        guard let latinTitle = latinPlan.verticalTexts.first(where: { $0.field == .title }) else {
            throw FrameRegressionFailure(description: "08 did not resolve Latin title")
        }
        try requireEqual(latinTitle.glyphs.map { $0.text }, ["AB 12"],
                         "08 Latin/digit title must stay one run")
        try requireEqual(latinTitle.glyphs.count, 1, "08 Latin title was split")
        try require(abs(latinTitle.glyphs[0].rotation - .pi / 2) < 0.0001,
                    "08 Latin title must rotate 90° clockwise")

        // Japanese kana/kanji and Korean Hangul set vertically one character
        // per line, exactly like Chinese.
        for (name, value) in [("Japanese", "写真日記"), ("Korean", "사진일기")] {
            var settings = MobileFrameSettings()
            settings.setText(MobileFrameTextOverride(mode: .custom, value: value),
                             for: .title, presetID: p08.id)
            guard let title = makePlan(settings, p08).verticalTexts.first(where: { $0.field == .title })
            else { throw FrameRegressionFailure(description: "08 did not resolve \(name) title") }
            try requireEqual(title.glyphs.map { $0.text },
                             Array(value).map(String.init), "\(name) title must set vertically")
            try require(title.glyphs.allSatisfy { $0.rotation == 0 },
                        "\(name) title rotated a CJK glyph")
        }

        // Mixed CJK + non-CJK: CJK remains vertical and the Latin run rotates.
        var mixed = MobileFrameSettings()
        mixed.setText(MobileFrameTextOverride(mode: .custom, value: "山 AB"),
                      for: .title, presetID: p08.id)
        guard let mixedTitle = makePlan(mixed, p08).verticalTexts.first(where: { $0.field == .title })
        else { throw FrameRegressionFailure(description: "08 did not resolve mixed title") }
        try requireEqual(mixedTitle.glyphs.map { $0.text }, ["山", "AB"],
                         "08 mixed title units")
        try require(mixedTitle.glyphs[0].rotation == 0
                    && abs(mixedTitle.glyphs[1].rotation - .pi / 2) < 0.0001,
                    "08 mixed title rotation")

        // A long non-CJK title stays one rotated line and shrinks instead of
        // wrapping per character.
        var long = MobileFrameSettings()
        long.setText(MobileFrameTextOverride(mode: .custom,
                                             value: "A PHOTOGRAPHIC STUDY OF LIGHT"),
                     for: .title, presetID: p08.id)
        let longPlan = makePlan(long, p08)
        guard let longTitle = longPlan.verticalTexts.first(where: { $0.field == .title })
        else { throw FrameRegressionFailure(description: "08 did not resolve long English title") }
        try requireEqual(longTitle.glyphs.count, 1, "long English title was split")
        let longGlyph = longTitle.glyphs[0]
        try require(abs(longGlyph.rotation - .pi / 2) < 0.0001,
                    "long English title is not rotated")
        try require(longGlyph.size < latinTitle.glyphs[0].size,
                    "long English title did not shrink to fit")
        let available = longPlan.design.photoRect.height * 0.61
        try require(longGlyph.lineWidth <= available + 1,
                    "long English title exceeds the vertical rail")

        // Seal text keeps every one of the documented 1...4 graphemes.
        for characters in [["山"], ["朱", "印"], ["山", "水", "清"], ["山", "水", "清", "音"], Array("山水有清音").map(String.init), Array("清風明月入懷").map(String.init)] {
            let sealText = characters.joined()
            var sealSettings = MobileFrameSettings()
            sealSettings.setText(MobileFrameTextOverride(mode: .custom, value: sealText),
                                 for: .sealText, presetID: p08.id)
            let sealPlan = makePlan(sealSettings, p08)
            try requireEqual(sealPlan.seal?.text, sealText, "08 seal text \(sealText)")
            try requireEqual(sealPlan.seal?.text.count, characters.count,
                             "08 seal grapheme count")
            if let seal = sealPlan.seal {
                try requireInside(seal.rect, canvas: sealPlan.canvasSize, "08 seal \(sealText)")
                try requireEqual(seal.font, .chongxi, "08 default seal face")
                try requireEqual(seal.style, .cinnabar, "08 default seal ink")
                try requireEqual(seal.preset, .long, "08 default seal preset")
            }
        }
        return "08 vertical order, Latin grouping and 1-6 grapheme seal texts preserved"
    }

    private static func checkIndexNumberString() throws -> String {
        let p12 = try preset("exhibitionIndex")
        var settings = MobileFrameSettings()
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "001"),
                         for: .indexNumber, presetID: p12.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "海湾"),
                         for: .title, presetID: p12.id)
        let resolved = makePlan(settings, p12)
        try requireEqual(resolved.texts.first { $0.field == .indexNumber }?.lines.map { $0.text },
                         ["001"], "12 index number string with leading zeros")
        try requireEqual(resolved.texts.first { $0.field == .title }?.lines.map { $0.text },
                         ["海湾"], "12 title")
        try require(resolved.indexAccentRect != nil, "12 red index block is missing")
        // Design printText uses textBaseline="middle": verify the resolved box
        // centres match the reference y values (not one ascent too high).
        let foot = resolved.design.foot
        let cy = resolved.design.photoRect.maxY + foot * 0.53
        let designCentres: [(MobileFrameTextField, Double)] = [
            (.indexNumber, cy), (.title, cy - 9), (.author, cy + 24),
            (.series, cy - 10), (.year, cy + 20)
        ]
        for (field, centre) in designCentres {
            guard let line = resolved.texts.first(where: { $0.field == field })?.lines.first else {
                throw FrameRegressionFailure(description: "12 missing \(field.rawValue) line")
            }
            try require(abs(line.origin.y + line.height / 2 - centre) < 0.01,
                        "12 \(field.rawValue) is not vertically centred like the design")
        }
        // A fresh photo starts with the design mockup's number, and the red
        // decorative block must remain independent from the text.
        let fresh = makePlan(MobileFrameSettings(), p12)
        try requireEqual(fresh.texts.first { $0.field == .indexNumber }?.lines.map { $0.text },
                         ["01"], "12 design default index number")
        try require(fresh.indexAccentRect != nil,
                    "12 decorative index block must not depend on text")
        return "12 keeps a custom 001 string and defaults to the design mockup 01"
    }

    private static func checkArchiveBarcode() throws -> String {
        let p16 = try preset("archiveRecord")
        let archiveID = "FS - A 001"
        var settings = MobileFrameSettings()
        settings.setText(MobileFrameTextOverride(mode: .custom, value: archiveID),
                         for: .archiveID, presetID: p16.id)
        let resolved = makePlan(settings, p16)
        guard let barcode = resolved.barcode else {
            throw FrameRegressionFailure(
                description: "16 did not generate a barcode for a non-empty archive ID")
        }
        try requireEqual(barcode.seed, archiveID, "16 barcode seed")
        try requireEqual(resolved.texts.first { $0.field == .archiveID }?.lines.map { $0.text },
                         [archiveID], "16 printed archive ID")
        let foot = resolved.design.foot
        let s = min(1, foot / 130)
        let cy = resolved.design.photoRect.maxY + foot * 0.56
        for (field, centre) in [(MobileFrameTextField.title, cy - 13 * s),
                                (.author, cy + 16 * s),
                                (.archiveID, cy)] {
            guard let line = resolved.texts.first(where: { $0.field == field })?.lines.first else {
                throw FrameRegressionFailure(description: "16 missing \(field.rawValue) line")
            }
            try require(abs(line.origin.y + line.height / 2 - centre) < 0.01,
                        "16 \(field.rawValue) is not vertically centred like the design")
        }
        try requireInside(barcode.rect, canvas: resolved.canvasSize, "16 barcode")

        var empty = MobileFrameSettings()
        empty.setText(MobileFrameTextOverride(mode: .custom, value: ""),
                      for: .archiveID, presetID: p16.id)
        try require(makePlan(empty, p16).barcode == nil,
                    "16 drew a barcode for an empty archive ID")
        // The decorative barcode can be switched off independently.
        var off = settings
        off.setSwitch(.showBarcode, on: false, presetID: p16.id)
        try require(makePlan(off, p16).barcode == nil, "16 barcode switch ignored")
        return "16 barcode seed equals the archive ID; empty ID and disabled switch omit it"
    }

    // MARK: - 7. Signatures

    private static func validAsset() -> MobileFrameSignatureAsset {
        MobileFrameSignatureAsset(sha256: String(repeating: "a", count: 64),
                                  pixelWidth: 100, pixelHeight: 50,
                                  visibleLeft: 10, visibleTop: 5,
                                  visibleWidth: 60, visibleHeight: 30)
    }

    private static func checkSignatureDefaults() throws -> String {
        let placement = SignaturePlacement()
        try requireEqual(placement.kind, MobileSignatureKind.none, "signature default kind")
        try requireEqual(placement.text, "", "signature default text")
        try requireEqual(placement.font, .system, "signature default font")
        try requireEqual(MobileSignatureFont.allCases, [.system], "signature font choices must be system only")
        try requireEqual(MobileSignatureWeight.allCases.count, 5, "signature weight choices")
        try requireEqual(placement.weight, .regular, "signature default weight")
        var weighted = SignaturePlacement()
        weighted.kind = .text
        weighted.weight = .semibold
        let weightData = try JSONEncoder().encode(weighted)
        let weightRoundTrip = try JSONDecoder().decode(SignaturePlacement.self, from: weightData)
        try requireEqual(weightRoundTrip.weight, .semibold, "signature weight round-trip")
        try requireEqual(placement.color.mode, .automatic, "signature default colour")
        try require(placement.png == nil, "signature default PNG")
        try requireEqual(placement.pngTint, .original, "signature default tint")
        try requireEqual(placement.trimTransparentPadding, true, "signature default trim")
        try requireEqual(placement.anchor, .auto, "signature default anchor")
        try requireEqual(placement.widthPercent, 10, "signature default width")
        try requireEqual(placement.opacityPercent, 100, "signature default opacity")
        try requireEqual(placement.offsetX, 0, "signature default offsetX")
        try requireEqual(placement.offsetY, 0, "signature default offsetY")
        try requireEqual(placement.ownLine, false, "signature default ownLine")
        try require(placement.savedSignatureID == nil, "signature default saved id")
        try requireEqual(placement.isActive, false, "signature default isActive")
        try requireEqual(placement.effectiveKind, MobileSignatureKind.none, "signature default effective kind")
        try requireEqual(SignaturePlacement.widthRange, 4...18, "signature width range")
        try requireEqual(SignaturePlacement.opacityRange, 10...100, "signature opacity range")
        try requireEqual(SignaturePlacement.offsetRange, -100...100, "signature offset range")
        try requireEqual(MobileFrameSettings.defaultPresetID, "museumBlack", "default preset")
        try requireEqual(MobileFrameSettings.defaultMargin, 100, "default margin")
        try requireEqual(MobileFrameSettings.marginRange, 60...160, "margin range")
        try requireEqual(MobileFrameSettings.marginStep, 5, "margin step")
        try requireEqual(MobileAcrylicBacking.fallback, .warmGray, "acrylic fallback")
        try requireEqual(MobileAcrylicBacking.warmGray.hex, "#d5d2ca", "acrylic default backing")
        try requireEqual(MobileAcrylicBacking.allCases.count, 4, "acrylic backing options")
        return "none defaults, system face, 4-18 / 10-100 / -100...100 ranges and 100% margin default"
    }

    private static func checkSignatureDecodeClamps() throws -> String {
        let high = """
        {"kind":"text","text":"Li","font":"nope","color":"#zzzzzz","pngTint":"nope",
         "anchor":"nope","widthPercent":999,"opacityPercent":-5,
         "offsetX":1e9,"offsetY":-1e9,"ownLine":true}
        """
        let decodedHigh = try JSONDecoder().decode(SignaturePlacement.self,
                                                   from: Data(high.utf8))
        try requireEqual(decodedHigh.widthPercent, 18, "decoded width high clamp")
        try requireEqual(decodedHigh.opacityPercent, 10, "decoded opacity low clamp")
        try requireEqual(decodedHigh.offsetX, 100, "decoded offsetX high clamp")
        try requireEqual(decodedHigh.offsetY, -100, "decoded offsetY low clamp")
        try requireEqual(decodedHigh.font, .system, "unknown font falls back")
        try requireEqual(decodedHigh.weight, .regular, "unknown weight falls back")
        try requireEqual(decodedHigh.color.mode, .automatic, "invalid stored colour falls back")
        try requireEqual(decodedHigh.pngTint, .original, "unknown tint falls back")
        try requireEqual(decodedHigh.anchor, .auto, "unknown anchor falls back")
        try requireEqual(decodedHigh.kind, .text, "decoded kind")

        let low = """
        {"kind":"nope","widthPercent":-10,"opacityPercent":250,"offsetX":-1e9,"offsetY":1e9}
        """
        let decodedLow = try JSONDecoder().decode(SignaturePlacement.self,
                                                  from: Data(low.utf8))
        try requireEqual(decodedLow.kind, MobileSignatureKind.none, "unknown kind falls back to none")
        try requireEqual(decodedLow.widthPercent, 4, "decoded width low clamp")
        try requireEqual(decodedLow.opacityPercent, 100, "decoded opacity high clamp")
        try requireEqual(decodedLow.offsetX, -100, "decoded offsetX low clamp")
        try requireEqual(decodedLow.offsetY, 100, "decoded offsetY high clamp")

        var clamped = SignaturePlacement()
        clamped.widthPercent = 1000
        clamped.opacityPercent = 0
        clamped.offsetX = 1e9
        clamped.offsetY = -1e9
        clamped.clamp()
        try requireEqual(clamped.widthPercent, 18, "clamp() width")
        try requireEqual(clamped.opacityPercent, 10, "clamp() opacity")
        try requireEqual(clamped.offsetX, 100, "clamp() offsetX")
        try requireEqual(clamped.offsetY, -100, "clamp() offsetY")
        var infinite = SignaturePlacement()
        infinite.offsetX = .infinity
        infinite.offsetY = -.infinity
        infinite.clamp()
        try requireEqual(infinite.offsetX, 0, "non-finite offsetX reset")
        try requireEqual(infinite.offsetY, 0, "non-finite offsetY reset")

        // A png kind without a validated asset is not an active signature.
        let pngWithoutAsset = """
        {"kind":"png","text":"x"}
        """
        let decodedPNG = try JSONDecoder().decode(SignaturePlacement.self,
                                                  from: Data(pngWithoutAsset.utf8))
        try require(decodedPNG.png == nil, "png kind without asset gained an asset")
        try requireEqual(decodedPNG.effectiveKind, MobileSignatureKind.none,
                         "png kind without asset must not be active")
        return "decoded ranges clamp to 4-18 / 10-100 / -100...100 and unknown values fall back safely"
    }

    private static func checkSignaturePNGValidation() throws -> String {
        let digest = String(repeating: "a", count: 64)
        try require(MobileFrameSignatureAsset.isSHA256(digest), "valid 64-hex digest rejected")
        try require(!MobileFrameSignatureAsset.isSHA256(""), "empty digest accepted")
        try require(!MobileFrameSignatureAsset.isSHA256(String(repeating: "a", count: 63)),
                    "63-character digest accepted")
        try require(!MobileFrameSignatureAsset.isSHA256(String(repeating: "a", count: 65)),
                    "65-character digest accepted")
        try require(!MobileFrameSignatureAsset.isSHA256(String(repeating: "A", count: 64)),
                    "uppercase digest accepted")
        try require(!MobileFrameSignatureAsset.isSHA256(String(repeating: "g", count: 64)),
                    "non-hex digest accepted")
        try require(!MobileFrameSignatureAsset.isSHA256("../../escape"),
                    "path traversal digest accepted")

        try require(validAsset().isValid, "valid signature asset rejected")
        let invalidAssets: [MobileFrameSignatureAsset] = [
            MobileFrameSignatureAsset(sha256: "short", pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 0, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: -1, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: -1,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: 0,
                                      visibleWidth: 0, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 0),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 95, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                      visibleLeft: 0, visibleTop: 45,
                                      visibleWidth: 10, visibleHeight: 10),
            MobileFrameSignatureAsset(sha256: digest, pixelWidth: 8193, pixelHeight: 10,
                                      visibleLeft: 0, visibleTop: 0,
                                      visibleWidth: 10, visibleHeight: 10)
        ]
        for asset in invalidAssets where asset.isValid {
            throw FrameRegressionFailure(
                description: "invalid signature asset accepted: \(asset.sha256.prefix(8)) "
                + "\(asset.pixelWidth)x\(asset.pixelHeight) visible "
                + "\(asset.visibleLeft),\(asset.visibleTop) "
                + "\(asset.visibleWidth)x\(asset.visibleHeight)")
        }
        // Visible rectangle extending one pixel past the image.
        let offImage = MobileFrameSignatureAsset(sha256: digest, pixelWidth: 100, pixelHeight: 50,
                                                 visibleLeft: 41, visibleTop: 20,
                                                 visibleWidth: 60, visibleHeight: 30)
        try require(!offImage.isValid, "visible rect extending past the image accepted")

        // A damaged PNG reference is isolated to the signature, not the photo.
        let damagedSettings = """
        {"enabled":true,"presetID":"museumBlack","signature":{"kind":"png","png":{
         "sha256":"xyz","pixelWidth":100,"pixelHeight":50,
         "visibleLeft":0,"visibleTop":0,"visibleWidth":10,"visibleHeight":10}}}
        """
        let decoded = try JSONDecoder().decode(MobileFrameSettings.self,
                                               from: Data(damagedSettings.utf8))
        try require(decoded.signature.png == nil, "damaged PNG reference was not isolated")
        try requireEqual(decoded.signature.kind, .png, "damaged PNG reference lost the kind")
        try requireEqual(decoded.enabled, true, "damaged PNG reference lost the frame flag")
        try requireEqual(decoded.presetID, "museumBlack", "damaged PNG reference lost the preset")

        // A valid PNG reference survives the same decode path.
        let validSettings = """
        {"enabled":true,"signature":{"kind":"png","png":{"sha256":"\(digest)",
         "pixelWidth":100,"pixelHeight":50,"visibleLeft":10,"visibleTop":5,
         "visibleWidth":60,"visibleHeight":30}}}
        """
        let valid = try JSONDecoder().decode(MobileFrameSettings.self,
                                             from: Data(validSettings.utf8))
        try requireEqual(valid.signature.png?.sha256, digest, "valid PNG reference lost")
        return "digest restricted to 64 lowercase hex and visible rect constrained to the image"
    }

    private static func checkSignature04RightSlot() throws -> String {
        let current = try preset("signedEdition")
        try requireEqual(current.signatureRule.slot, .rightCaption, "04 signature slot")
        try requireEqual(current.signatureReplacesAuthor, true, "04 replaces printed author")
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "An Author"),
                         for: .author, presetID: current.id)
        settings.signature.kind = .text
        settings.signature.text = "Personal"
        let resolved = makePlan(settings, current)
        guard let signature = resolved.signature else {
            throw FrameRegressionFailure(description: "04 resolved no signature")
        }
        try require(signature.rect.minY >= resolved.design.photoRect.maxY,
                    "04 signature overlaps the photo")
        try requireClose(Double(resolved.design.photoRect.maxX)
                            - MobileFrameTextResolver.signatureGap,
                         Double(signature.rect.maxX),
                         "04 signature trailing edge", tolerance: 0.001)
        try require(resolved.design.photoRect.midX < signature.rect.minX,
                    "04 signature is not in the right caption slot")
        try requireInside(signature.rect, canvas: resolved.canvasSize, "04 signature")
        try requireEqual(resolved.texts.contains { $0.field == .author }, false,
                         "04 printed the author although the signature replaces it")
        try requireEqual(signature.text, "Personal", "04 signature text")
        try requireEqual(signature.kind, .text, "04 signature kind")

        // Removing the signature restores the printed author.
        settings.signature.kind = .none
        let restored = makePlan(settings, current)
        try requireEqual(restored.texts.first { $0.field == .author }?.lines.map { $0.text },
                         ["An Author"],
                         "04 printed author not restored after removing the signature")

        // ownLine keeps the printed author and adds the signature line.
        settings.signature.kind = .text
        settings.signature.text = "Personal"
        settings.signature.ownLine = true
        let ownLine = makePlan(settings, current)
        try require(ownLine.texts.contains { $0.field == .author },
                    "04 ownLine dropped the printed author")
        try require(ownLine.signature != nil, "04 ownLine lost the signature")
        return "04 uses the right caption slot, replaces/restores the author and supports ownLine"
    }

    private static func checkSignature11Acrylic() throws -> String {
        let current = try preset("acrylicFloat")
        try requireEqual(current.signatureRule.slot, .acrylicInterior, "11 signature slot")
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.signature.kind = .text
        settings.signature.text = "Li Yang"
        let resolved = makePlan(settings, current)
        guard let signature = resolved.signature else {
            throw FrameRegressionFailure(description: "11 resolved no signature")
        }
        try require(!signature.rect.intersects(resolved.design.photoRect),
                    "11 signature entered the photo (acrylic stud/reflection safe area)")
        try require(signature.rect.minY >= resolved.design.photoRect.maxY,
                    "11 signature is not below the photo")
        try requireInside(signature.rect, canvas: resolved.canvasSize, "11 signature")
        try requireEqual(resolved.acrylicBacking, .warmGray, "11 default acrylic backing")
        try requireEqual(resolved.acrylicBackingColour.hexString, "#d5d2ca",
                         "11 default acrylic backing colour")
        var charcoal = settings
        charcoal.acrylicBacking = .charcoal
        try requireEqual(makePlan(charcoal, current).acrylicBackingColour.hexString, "#393a38",
                         "11 charcoal backing colour")
        return "11 signature stays below the photo and inside the acrylic sheet; backing colours resolve"
    }

    private static func checkSignature15BottomBand() throws -> String {
        let current = try preset("trayFrame")
        try requireEqual(current.signatureRule.slot, .bottomTrailing, "15 signature slot")
        let plain = makePlan(MobileFrameSettings(), current)
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.signature.kind = .text
        settings.signature.text = "Li Yang"
        let resolved = makePlan(settings, current)
        guard let signature = resolved.signature else {
            throw FrameRegressionFailure(description: "15 resolved no signature")
        }
        try requireEqual(resolved.design.photoRect, plain.design.photoRect,
                         "15 signature changed the photo rect")
        try require(resolved.design.extraBottom > 0,
                    "15 did not add a bottom signature band (extraBottom=\(resolved.design.extraBottom))")
        try requireClose(Double(resolved.design.canvasSize.height
                                    - plain.design.canvasSize.height),
                         resolved.design.extraBottom,
                         "15 extraBottom did not enlarge the canvas", tolerance: 0.001)
        try require(signature.rect.minY >= resolved.design.photoRect.maxY,
                    "15 signature overlaps the photo")
        try requireInside(signature.rect, canvas: resolved.canvasSize, "15 signature")
        try requireEqual(resolved.signature?.kind, .text, "15 signature kind")
        return "15 grows only the bottom band by \(resolved.design.extraBottom) design units; photo rect is unchanged"
    }

    private static func checkSignature20BelowPlaque() throws -> String {
        let current = try preset("midnightPlaque")
        try requireEqual(current.signatureRule.slot, .belowPlaque, "20 signature slot")
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.signature.kind = .text
        settings.signature.text = "Li Yang"
        let resolved = makePlan(settings, current)
        guard let plaque = resolved.plaqueRect else {
            throw FrameRegressionFailure(description: "20 resolved no plaque")
        }
        guard let signature = resolved.signature else {
            throw FrameRegressionFailure(description: "20 resolved no signature")
        }
        try requireInside(plaque, canvas: resolved.canvasSize, "20 plaque")
        try require(signature.rect.minY >= plaque.maxY,
                    "20 signature is not below the plaque (signature y="
                    + "\(signature.rect.minY)...\(signature.rect.maxY), "
                    + "plaque bottom=\(plaque.maxY))")
        try requireInside(signature.rect, canvas: resolved.canvasSize, "20 signature")

        // A transparent PNG signature follows the same rule.
        var pngSettings = MobileFrameSettings()
        pngSettings.enabled = true
        pngSettings.signature.kind = .png
        pngSettings.signature.png = validAsset()
        let pngPlan = makePlan(pngSettings, current)
        guard let pngPlaque = pngPlan.plaqueRect,
              let pngSignature = pngPlan.signature else {
            throw FrameRegressionFailure(description: "20 PNG signature or plaque missing")
        }
        try require(pngSignature.rect.minY >= pngPlaque.maxY,
                    "20 PNG signature is not below the plaque (y=\(pngSignature.rect.minY), "
                    + "plaque bottom=\(pngPlaque.maxY))")
        return "20 plaque and signature placements clear each other"
    }

    private static func checkSignatureMissingPNG() throws -> String {
        let p01 = try preset("museumBlack")
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.signature.kind = .png
        settings.signature.png = validAsset()
        let missing = makePlan(settings, p01, signatureAvailable: false)
        try require(missing.signature == nil,
                    "missing PNG still produced a signature placement")
        try require(missing.signatureUnavailable, "missing PNG was not flagged as unavailable")
        let warning = missing.warnings.first {
            $0.field == .author && $0.message.contains("签名文件不可用")
        }
        try require(warning != nil, "missing PNG produced no 签名文件不可用 warning")
        try requireEqual(settings.signature.kind, .png, "missing PNG changed the stored kind")
        try requireEqual(settings.signature.png?.sha256, validAsset().sha256,
                         "missing PNG changed the stored asset reference")
        // When the bytes are available the same settings render normally.
        let available = makePlan(settings, p01, signatureAvailable: true)
        try require(available.signature != nil, "available PNG did not resolve a placement")
        try require(!available.signatureUnavailable, "available PNG was flagged unavailable")
        return "missing PNG keeps settings, produces no placement and reports 签名文件不可用"
    }

    private static func checkSignatureAutoColour() throws -> String {
        let cases: [(String, String)] = [
            ("museumBlack", "#1c1c1a"),
            ("silverKeyline", "#f8f6f0"),
            ("midnightPlaque", "#f8f6f0"),
            ("vermilionSeal", "#1c1c1a"),
            ("acrylicFloat", "#1c1c1a")
        ]
        for (id, expected) in cases {
            let current = try preset(id)
            var settings = MobileFrameSettings()
            settings.enabled = true
            settings.signature.kind = .text
            settings.signature.text = "Li"
            let resolved = makePlan(settings, current)
            try requireEqual(resolved.signature?.color.hexString, expected,
                             "\(id) automatic signature ink")
        }
        // A literal sRGB value is used as stored.
        var literal = MobileFrameSettings()
        literal.enabled = true
        literal.signature.kind = .text
        literal.signature.text = "Li"
        literal.signature.color = MobileSignatureColor(stored: "#ff0000")!
        let literalPlan = makePlan(literal, try preset("museumBlack"))
        try requireEqual(literalPlan.signature?.color.hexString, "#ff0000",
                         "literal signature colour")
        return "auto ink picks dark on light mounts and light on dark mounts; literal colours persist"
    }

    // MARK: - 8. Settings, compatibility, copy and wire identity

    private static func checkCompatLegacyJSON() throws -> String {
        let legacy = """
        {"filmStock":"kodak_portra_400","printStock":"kodak_portra_endura","contrast":0.4,
         "edgeEnabled":true,"edgeFormat":"135_full","dateEnabled":true}
        """
        let edit = try JSONDecoder().decode(MobileEdit.self, from: Data(legacy.utf8))
        try require(edit.pictureFrame == nil, "legacy JSON invented a picture frame")
        try requireEqual(edit.filmStock, "kodak_portra_400", "legacy film stock")
        try requireEqual(edit.contrast, 0.4, "legacy contrast")
        try requireEqual(edit.edgeEnabled, true, "legacy edge flag")
        try requireEqual(edit.dateEnabled, true, "legacy date flag")
        // A fresh edit does not write a pictureFrame key at all.
        let encoded = try JSONEncoder().encode(MobileEdit())
        guard let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw FrameRegressionFailure(description: "MobileEdit did not encode as a JSON object")
        }
        try require(object["pictureFrame"] == nil, "fresh MobileEdit encoded a null pictureFrame")
        // An explicit empty settings object is still a valid, decodable mount.
        var framed = MobileEdit()
        framed.pictureFrame = MobileFrameSettings()
        let roundTrip = try JSONDecoder().decode(MobileEdit.self,
                                                 from: JSONEncoder().encode(framed))
        try require(roundTrip.pictureFrame != nil,
                    "explicit empty pictureFrame did not round-trip")
        return "legacy JSON decodes with pictureFrame nil; nil stays omitted; explicit settings round-trip"
    }

    private static func checkCompatCorruptFrameIsolation() throws -> String {
        let asString = """
        {"filmStock":"kodak_tri_x_400","contrast":0.25,"pictureFrame":"broken"}
        """
        let stringEdit = try JSONDecoder().decode(MobileEdit.self, from: Data(asString.utf8))
        try require(stringEdit.pictureFrame == nil, "string pictureFrame was not isolated")
        try requireEqual(stringEdit.filmStock, "kodak_tri_x_400",
                         "corrupt frame lost film stock")
        try requireEqual(stringEdit.contrast, 0.25, "corrupt frame lost contrast")

        let asNumber = """
        {"filmStock":"kodak_tri_x_400","pictureFrame":42}
        """
        let numberEdit = try JSONDecoder().decode(MobileEdit.self, from: Data(asNumber.utf8))
        try require(numberEdit.pictureFrame == nil, "numeric pictureFrame was not isolated")
        try requireEqual(numberEdit.filmStock, "kodak_tri_x_400",
                         "numeric corrupt frame lost film stock")

        let nested = """
        {"filmStock":"kodak_tri_x_400","contrast":0.3,"edgeEnabled":true,
         "pictureFrame":{"enabled":"yes","presetID":7,"margins":{"museumBlack":999},
                         "sharedText":"x","switches":[1,2],"acrylicBacking":"lava",
                         "signature":{"widthPercent":"wide","opacityPercent":-3}}}
        """
        let nestedEdit = try JSONDecoder().decode(MobileEdit.self, from: Data(nested.utf8))
        guard let frame = nestedEdit.pictureFrame else {
            throw FrameRegressionFailure(
                description: "nested pictureFrame prevented the edit from decoding")
        }
        try requireEqual(nestedEdit.contrast, 0.3, "nested corrupt frame lost contrast")
        try requireEqual(nestedEdit.edgeEnabled, true, "nested corrupt frame lost edge flag")
        try requireEqual(frame.enabled, false, "damaged enabled decoded to a non-default value")
        try requireEqual(frame.presetID, "museumBlack", "damaged presetID lost the default")
        try requireEqual(frame.margin(for: "museumBlack"), 160, "damaged margin was not clamped")
        try require(frame.signature.kind == .none, "damaged signature kind")
        try requireEqual(frame.signature.widthPercent, 10, "damaged signature width")
        try requireEqual(frame.signature.opacityPercent, 10, "damaged signature opacity clamp")
        try requireEqual(frame.acrylicBacking, .warmGray, "damaged acrylic backing")
        try requireEqual(frame.sharedText.isEmpty, true, "damaged shared text")
        return "damaged pictureFrame stays isolated: the edit keeps every other field and the mount falls back safely"
    }

    private static func checkCompatUnknownPreset() throws -> String {
        let json = """
        {"filmStock":"kodak_portra_400","pictureFrame":{"enabled":true,
         "presetID":"futureFrame","margins":{"futureFrame":140},
         "sharedText":{"title":{"mode":"custom","value":"未来"}}}}
        """
        let edit = try JSONDecoder().decode(MobileEdit.self, from: Data(json.utf8))
        guard let settings = edit.pictureFrame else {
            throw FrameRegressionFailure(description: "unknown preset prevented decoding")
        }
        try requireEqual(settings.presetID, "futureFrame",
                         "unknown preset ID was not preserved")
        try requireEqual(settings.margin(for: "futureFrame"), 140,
                         "unknown preset margin was not preserved")
        try requireEqual(settings.textOverride(.title, presetID: "futureFrame").value, "未来",
                         "unknown preset text was not preserved")
        try require(MobileFrameCatalog.preset(id: "futureFrame") == nil,
                    "unknown preset became known")
        try requireEqual(MobileFramePlanBuilder.isKnownPreset(settings), false,
                         "unknown preset reported as known")
        try require(MobileFramePlanBuilder.plan(settings: settings, photoPixelWidth: 6000,
                                                photoPixelHeight: 4000) == nil,
                    "unknown preset plan did not return nil; it may have been replaced by 01")
        try requireEqual(settings.presetID, "futureFrame",
                         "planning mutated the stored unknown preset ID")
        // Pasting the style from an unknown preset keeps the target's known preset.
        var target = MobileEdit()
        target.pictureFrame = MobileFrameSettings()
        target.pictureFrame?.enabled = true
        target.paste(edit, selection: MobileCopySelection(frameStyle: true))
        try requireEqual(target.pictureFrame?.presetID, "museumBlack",
                         "pasting an unknown preset replaced the target preset")
        try requireEqual(target.pictureFrame?.enabled, true,
                         "pasting an unknown preset lost styles")
        return "unknown preset ID preserved, plan returns nil and never substitutes 01"
    }

    private static func checkMarginClamp() throws -> String {
        let expected: [(Int, Int)] = [
            (5, 60), (57, 60), (60, 60), (61, 60), (62, 60), (63, 65),
            (100, 100), (157, 155), (158, 160), (159, 160), (160, 160), (163, 160)
        ]
        for (input, output) in expected {
            try requireEqual(MobileFrameSettings.normalizedMargin(input), output,
                             "margin \(input) normalization")
        }
        var settings = MobileFrameSettings()
        try requireEqual(settings.margin(for: "museumBlack"), 100, "default margin")
        settings.setMargin(140, for: "museumBlack")
        settings.setMargin(100, for: "naturalOak")
        try requireEqual(settings.margin(for: "museumBlack"), 140, "stored margin")
        try requireEqual(settings.margin(for: "naturalOak"), 100, "default margin")
        try requireEqual(settings.margins["naturalOak"], nil,
                         "default margin should not be stored")
        settings.resetMargin(for: "museumBlack")
        try requireEqual(settings.margin(for: "museumBlack"), 100, "reset margin")
        var decoded = MobileFrameSettings()
        decoded.margins = ["a": 1, "b": 999]
        decoded.clamp()
        try requireEqual(decoded.margins["a"], 60, "clamped low margin")
        try requireEqual(decoded.margins["b"], 160, "clamped high margin")
        return "60...160 in 5% steps, per-preset memory, reset and decode clamping"
    }

    private static func checkCopyPaste() throws -> String {
        var source = MobileEdit()
        source.filmStock = "kodak_tri_x_400"
        var sourceFrame = MobileFrameSettings()
        sourceFrame.enabled = true
        sourceFrame.presetID = "vermilionSeal"
        sourceFrame.setMargin(140, for: "vermilionSeal")
        sourceFrame.setText(MobileFrameTextOverride(mode: .custom, value: "源标题"),
                            for: .title, presetID: "vermilionSeal")
        sourceFrame.setText(MobileFrameTextOverride(mode: .custom, value: "源印"),
                            for: .sealText, presetID: "vermilionSeal")
        sourceFrame.setSwitch(.showSeal, on: false, presetID: "vermilionSeal")
        sourceFrame.acrylicBacking = .sage
        sourceFrame.signature.kind = .text
        sourceFrame.signature.text = "Source Sig"
        sourceFrame.signature.widthPercent = 16
        source.pictureFrame = sourceFrame

        func target() -> MobileEdit {
            var edit = MobileEdit()
            edit.filmStock = "kodak_portra_400"
            var frame = MobileFrameSettings()
            frame.enabled = true
            frame.presetID = "signedEdition"
            frame.setMargin(120, for: "signedEdition")
            frame.setText(MobileFrameTextOverride(mode: .custom, value: "目标标题"),
                          for: .title, presetID: "signedEdition")
            frame.setText(MobileFrameTextOverride(mode: .custom, value: "1 / 5"),
                          for: .edition, presetID: "signedEdition")
            frame.setSwitch(.genericCaption, on: true, presetID: "signedEdition")
            frame.acrylicBacking = .porcelain
            frame.signature.kind = .png
            frame.signature.png = validAsset()
            edit.pictureFrame = frame
            return edit
        }

        let base = target()
        guard let baseFrame = base.pictureFrame else {
            throw FrameRegressionFailure(description: "target fixture lost its frame")
        }

        // Copy only the text block.
        var textOnly = base
        textOnly.paste(source, selection: MobileCopySelection(frameText: true))
        guard let textFrame = textOnly.pictureFrame else {
            throw FrameRegressionFailure(description: "text-only paste removed the target frame")
        }
        try requireEqual(textFrame.enabled, baseFrame.enabled, "text-only paste changed enabled")
        try requireEqual(textFrame.presetID, baseFrame.presetID, "text-only paste changed preset")
        try requireEqual(textFrame.margins, baseFrame.margins, "text-only paste changed margins")
        try requireEqual(textFrame.acrylicBacking, baseFrame.acrylicBacking,
                         "text-only paste changed acrylic backing")
        try requireEqual(textFrame.signature, baseFrame.signature,
                         "text-only paste changed signature")
        try requireEqual(textFrame.sharedText, sourceFrame.sharedText, "text-only paste text")
        try requireEqual(textFrame.templateText, sourceFrame.templateText,
                         "text-only paste template text")
        try requireEqual(textFrame.switches, sourceFrame.switches, "text-only paste switches")

        // Copy only the style.
        var styleOnly = base
        styleOnly.paste(source, selection: MobileCopySelection(frameStyle: true))
        guard let styleFrame = styleOnly.pictureFrame else {
            throw FrameRegressionFailure(description: "style-only paste removed the target frame")
        }
        try requireEqual(styleFrame.enabled, sourceFrame.enabled, "style-only paste enabled")
        try requireEqual(styleFrame.presetID, sourceFrame.presetID, "style-only paste preset")
        try requireEqual(styleFrame.margins, sourceFrame.margins, "style-only paste margins")
        try requireEqual(styleFrame.acrylicBacking, sourceFrame.acrylicBacking,
                         "style-only paste acrylic backing")
        try requireEqual(styleFrame.sharedText, baseFrame.sharedText,
                         "style-only paste text changed")
        try requireEqual(styleFrame.templateText, baseFrame.templateText,
                         "style-only paste template text changed")
        try requireEqual(styleFrame.signature, baseFrame.signature,
                         "style-only paste signature changed")

        // Copy only the signature.
        var signatureOnly = base
        signatureOnly.paste(source, selection: MobileCopySelection(signature: true))
        guard let signatureFrame = signatureOnly.pictureFrame else {
            throw FrameRegressionFailure(
                description: "signature-only paste removed the target frame")
        }
        try requireEqual(signatureFrame.signature, sourceFrame.signature,
                         "signature-only paste signature")
        try requireEqual(signatureFrame.enabled, baseFrame.enabled,
                         "signature-only paste enabled")
        try requireEqual(signatureFrame.presetID, baseFrame.presetID,
                         "signature-only paste preset")
        try requireEqual(signatureFrame.sharedText, baseFrame.sharedText,
                         "signature-only paste text changed")

        // Copying text onto a photo without a frame stores it but never turns
        // the frame on.
        var unframed = MobileEdit()
        unframed.paste(source, selection: MobileCopySelection(frameText: true))
        guard let stored = unframed.pictureFrame else {
            throw FrameRegressionFailure(
                description: "text paste to an unframed photo stored nothing")
        }
        try requireEqual(stored.enabled, false, "text-only paste turned a frame on")
        try requireEqual(stored.presetID, "museumBlack", "text-only paste invented a preset")
        try requireEqual(stored.sharedText, sourceFrame.sharedText, "stored text missing")
        try requireEqual(stored.signature.kind, MobileSignatureKind.none, "text-only paste copied a signature")
        try require(unframed.isFrameEnabled == false, "text-only paste enabled the mount")

        // A source without a mount never changes the target mount.
        let framelessSource = MobileEdit()
        var untouched = base
        untouched.paste(framelessSource,
                        selection: MobileCopySelection(frameStyle: true,
                                                       frameText: true,
                                                       signature: true))
        try requireEqual(untouched.pictureFrame, base.pictureFrame,
                         "copying from a photo without a mount changed the target")

        // Ordinary edit groups still paste independently of the mount.
        var groupOnly = base
        groupOnly.paste(source, selection: MobileCopySelection(groups: [.film]))
        try requireEqual(groupOnly.filmStock, "kodak_tri_x_400", "film group paste")
        try requireEqual(groupOnly.pictureFrame, base.pictureFrame,
                         "group paste changed the mount")

        // Copying all three mount sections updates all of them.
        var all = base
        all.paste(source,
                  selection: MobileCopySelection(frameStyle: true,
                                                 frameText: true,
                                                 signature: true))
        try requireEqual(all.pictureFrame, Optional(sourceFrame), "full mount paste")
        try requireEqual(MobileCopySelection.none.isEmpty, true, "empty copy selection")
        return "frameStyle/frameText/signature paste independently; text-only never enables a frame"
    }

    private static func checkWireUnchangedByFrame() throws -> String {
        var edit = MobileEdit()
        edit.filmStock = "kodak_portra_400"
        edit.printStock = "kodak_portra_endura"
        edit.filmFormatMM = 35
        edit.edgeEnabled = true
        edit.edgeFormat = "135_full"
        edit.edgeFrame = 12
        edit.edgeCameraSeed = 7
        edit.edgeFrameSeed = 7
        edit.edgeFog = 1.5
        edit.dateEnabled = true
        edit.dateUseShot = true
        edit.dateStyle = "ymd"
        edit.dateSize = 0.03
        edit.postExposure = 0.4
        edit.contrast = 0.2
        edit.cropX = 0.1
        edit.cropY = 0.1
        edit.cropWidth = 0.8
        edit.cropHeight = 0.8
        edit.quarterTurns = 1
        edit.dateDate = Date(timeIntervalSince1970: 1_500_000_000)
        let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)
        guard let timeZone = TimeZone(identifier: "Asia/Shanghai") else {
            throw FrameRegressionFailure(description: "fixed test timezone unavailable")
        }
        let catalog = [
            MobileStock(id: "kodak_portra_400", name: "Portra 400", isFilm: true,
                        isMonochrome: false, isPositive: false,
                        targetPrint: "kodak_portra_endura")
        ]
        let before = try edit.wire(capturedAt: capturedAt, catalog: catalog,
                                   timeZone: timeZone, filmExposureEV: MobileExposure.rawDefaultEV)
        var framed = edit
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.presetID = "vermilionSeal"
        settings.setMargin(140, for: "vermilionSeal")
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "海湾"),
                         for: .title, presetID: "vermilionSeal")
        settings.signature.kind = .text
        settings.signature.text = "Li Yang"
        settings.acrylicBacking = .charcoal
        framed.pictureFrame = settings
        let after = try framed.wire(capturedAt: capturedAt, catalog: catalog,
                                    timeZone: timeZone, filmExposureEV: MobileExposure.rawDefaultEV)
        try requireEqual(Data(before.utf8), Data(after.utf8),
                         "pictureFrame changed the engine wire payload")
        // The same holds when the mount is explicitly stored but disabled.
        var disabled = edit
        settings.enabled = false
        disabled.pictureFrame = settings
        let disabledWire = try disabled.wire(capturedAt: capturedAt, catalog: catalog,
                                             timeZone: timeZone, filmExposureEV: MobileExposure.rawDefaultEV)
        try requireEqual(Data(before.utf8), Data(disabledWire.utf8),
                         "a stored disabled mount changed the engine wire payload")
        return "engine wire JSON is byte-identical with and without a stored pictureFrame"
    }

    private static func checkWithoutPictureFrame() throws -> String {
        var edit = MobileEdit()
        edit.filmStock = "kodak_tri_x_400"
        edit.edgeEnabled = true
        edit.edgeFrame = 3
        edit.dateEnabled = true
        edit.contrast = 0.3
        edit.quarterTurns = 2
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.presetID = "signedEdition"
        settings.setMargin(135, for: "signedEdition")
        settings.signature.kind = .text
        settings.signature.text = "Li"
        edit.pictureFrame = settings
        try require(edit.isFrameEnabled, "frame flag")
        let stripped = edit.withoutPictureFrame
        try require(stripped.pictureFrame == nil, "withoutPictureFrame kept the mount")
        try require(!stripped.isFrameEnabled,
                    "withoutPictureFrame kept the frame enabled")
        var expected = edit
        expected.pictureFrame = nil
        try requireEqual(stripped, expected,
                         "withoutPictureFrame changed another edit field")
        let timeZone = TimeZone(identifier: "UTC")!
        let before = try edit.wire(capturedAt: nil, catalog: [], timeZone: timeZone,
                                   filmExposureEV: MobileExposure.rawDefaultEV)
        let after = try stripped.wire(capturedAt: nil, catalog: [], timeZone: timeZone,
                                      filmExposureEV: MobileExposure.rawDefaultEV)
        try requireEqual(Data(before.utf8), Data(after.utf8),
                         "withoutPictureFrame changed the engine wire payload")
        return "withoutPictureFrame clears only pictureFrame and keeps wire/edge/date/crop intact"
    }

    // MARK: - Entry point

    private static func writeReport(_ results: [FrameCheckResult],
                                    to path: String) throws {
        let checks: [[String: String]] = results.map {
            ["name": $0.name, "status": $0.status, "message": $0.message]
        }
        let failedChecks: [[String: String]] = results.filter { $0.status == "FAIL" }.map {
            ["name": $0.name, "message": $0.message]
        }
        let passed = results.count - failedChecks.count
        let report: [String: Any] = [
            "suite": "MobileFrameRegression",
            "scope": "pure picture-frame model: catalog, design/pixel geometry, long-edge solving, text resolver, signature placement, settings/paste/wire compatibility; no rendering, Metal, device, Photos or fixture claim",
            "coverage": results.map { $0.name },
            "checks": checks,
            "failedChecks": failedChecks,
            "summary": ["total": results.count, "passed": passed, "failed": failedChecks.count],
            "commandLine": CommandLine.arguments
        ]
        let data = try JSONSerialization.data(withJSONObject: report,
                                              options: [.prettyPrinted, .sortedKeys])
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func main() {
        var outputPath: String?
        var arguments = Array(CommandLine.arguments.dropFirst())
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            if argument == "--output", !arguments.isEmpty {
                outputPath = arguments.removeFirst()
            } else if argument.hasPrefix("--output=") {
                outputPath = String(argument.dropFirst("--output=".count))
            } else {
                print("NOTE ignoring argument \(argument)")
            }
        }

        let checks: [(String, () throws -> String)] = [
            ("catalog-presets", checkCatalogPresets),
            ("catalog-document-table", checkCatalogMatchesDocument),
            ("catalog-template-defaults", checkCatalogTemplateDefaults),
            ("catalog-design-font-assignments", checkDesignFontAssignments),
            ("catalogue-preview-text", checkCataloguePreviewText),
            ("geometry-01-reference", checkGeometryReference),
            ("geometry-08-extra-right", checkGeometryExtraRight),
            ("long-edge-4096", checkLongEdge4096),
            ("long-edge-2048-1080", checkLongEdgeSmallerLimits),
            ("grid-180", checkScenarioGrid),
            ("grid-tiny-edge", checkTinyAndEdgePhotos),
            ("text-placements-in-canvas", checkTextPlacements),
            ("text-modes", checkTextModes),
            ("seal-wording-shared", checkSealWordingShared),
            ("text-generic-caption-only-01", { try checkGenericCaptionOnly("museumBlack") }),
            ("text-generic-caption-only-15", { try checkGenericCaptionOnly("trayFrame") }),
            ("text-generic-caption-signature-01", { try checkGenericCaptionWithSignature("museumBlack") }),
            ("text-generic-caption-signature-15", { try checkGenericCaptionWithSignature("trayFrame") }),
            ("text-long-title-warning", checkLongTitleWarning),
            ("text-08-vertical-seal", checkSealAndVerticalText),
            ("seal-appearance", checkSealAppearance),
            ("text-12-index-string", checkIndexNumberString),
            ("text-16-barcode-seed", checkArchiveBarcode),
            ("signature-defaults-ranges", checkSignatureDefaults),
            ("signature-decode-clamps", checkSignatureDecodeClamps),
            ("signature-png-digest-bounds", checkSignaturePNGValidation),
            ("signature-04-right-slot", checkSignature04RightSlot),
            ("signature-11-acrylic", checkSignature11Acrylic),
            ("signature-15-bottom-band", checkSignature15BottomBand),
            ("signature-20-below-plaque", checkSignature20BelowPlaque),
            ("signature-missing-png-warning", checkSignatureMissingPNG),
            ("signature-auto-colour", checkSignatureAutoColour),
            ("compat-legacy-json", checkCompatLegacyJSON),
            ("compat-corrupt-frame", checkCompatCorruptFrameIsolation),
            ("compat-unknown-preset", checkCompatUnknownPreset),
            ("compat-margin-clamp", checkMarginClamp),
            ("copy-paste-independence", checkCopyPaste),
            ("wire-unchanged-by-frame", checkWireUnchangedByFrame),
            ("without-picture-frame", checkWithoutPictureFrame)
        ]

        var results: [FrameCheckResult] = []
        for (name, body) in checks {
            do {
                let detail = try body()
                print("PASS \(name): \(detail)")
                results.append(FrameCheckResult(name: name, status: "PASS", message: detail))
            } catch {
                let message = (error as? FrameRegressionFailure)?.description
                    ?? error.localizedDescription
                print("FAIL \(name): \(message)")
                results.append(FrameCheckResult(name: name, status: "FAIL", message: message))
            }
        }
        let failed = results.filter { $0.status == "FAIL" }.map { $0.name }
        let passed = results.count - failed.count
        print("SUMMARY \(passed)/\(results.count) checks passed, \(failed.count) failed")
        if !failed.isEmpty {
            print("FAILED-CHECKS \(failed.joined(separator: ","))")
        }
        if let outputPath {
            do {
                try writeReport(results, to: outputPath)
                print("REPORT \(outputPath)")
            } catch {
                print("FAIL report: could not write \(outputPath): \(error.localizedDescription)")
                exit(2)
            }
        }
        if failed.isEmpty {
            print("PASS picture-frame model regression")
            exit(0)
        } else {
            print("FAIL picture-frame model regression: \(failed.count) requirement check(s) failed")
            exit(1)
        }
    }
}
#endif
