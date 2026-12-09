// Headless gate for the native picture-frame compositor:
// xcrun swiftc -D MOBILE_FRAME_COMPOSITOR_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-frame-compositor-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileFrameSettings.swift' ... \
//   'FilmSim/Rendering/MobileFrameCompositor.swift' \
//   'FilmSimTests/MobileFrameCompositorRegression.swift' \
//   -o /tmp/filmsim-frame-compositor-check
// /tmp/filmsim-frame-compositor-check
import CoreGraphics
import CoreText
import Foundation
#if !MOBILE_FRAME_COMPOSITOR_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct MobileFrameCompositorFailure: Error, CustomStringConvertible {
    let description: String
}

/// One built mount plan plus the pixel layout used to rasterise it.
private struct FrameCase {
    let preset: MobileFramePreset
    let plan: MobileFrameCompositionPlan
    let pixel: MobileFramePixelLayout
    let photoWidth: Int
    let photoHeight: Int
}

private enum MobileFrameCompositorCases {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw MobileFrameCompositorFailure(description: message)
        }
    }

    // MARK: - Fixtures

    static let signatureSHA = String(repeating: "a", count: 64)

    /// Synthetic transparent PNG signature: opaque red left half, half-alpha
    /// red right half. Generated in memory; no files, no network.
    static func signatureImage(width: Int = 24, height: Int = 12) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return context.makeImage()!
    }

    /// Fully transparent signature of the same dimensions.
    static func transparentImage(width: Int = 24, height: Int = 12) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func signatureAsset() -> MobileFrameSignatureAsset {
        MobileFrameSignatureAsset(sha256: signatureSHA, pixelWidth: 24, pixelHeight: 12,
                                  visibleLeft: 0, visibleTop: 0,
                                  visibleWidth: 24, visibleHeight: 12)
    }

    static func pngSignature(tint: MobileSignatureTint = .original,
                             opacity: Int = 100,
                             widthPercent: Int = 24) -> SignaturePlacement {
        var placement = SignaturePlacement()
        placement.kind = .png
        placement.png = signatureAsset()
        placement.pngTint = tint
        placement.opacityPercent = opacity
        placement.widthPercent = widthPercent
        return placement
    }

    static func textSignature(_ text: String) -> SignaturePlacement {
        var placement = SignaturePlacement()
        placement.kind = .text
        placement.text = text
        placement.font = .system
        placement.opacityPercent = 80
        return placement
    }

    /// A plan with sample content for every editable template field.
    static func caseFor(_ preset: MobileFramePreset,
                        photoWidth: Int = 240, photoHeight: Int = 180,
                        margin: Int = 100,
                        signature: SignaturePlacement? = nil,
                        caption: Bool = false,
                        title: String = "Harbour House",
                        author: String = "Test Author",
                        sealText: String = "Test Seal",
                        archiveID: String = "FS - A 001") -> FrameCase {
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.presetID = preset.id
        settings.setMargin(margin, for: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: title), for: .title, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: author), for: .author, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "2026"), for: .year, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "3 / 25"), for: .edition, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "001"), for: .indexNumber, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "FIELD NOTES"), for: .series, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: archiveID), for: .archiveID, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: sealText), for: .sealText, presetID: preset.id)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: "Short note"), for: .note, presetID: preset.id)
        if caption, preset.supportsGenericCaption {
            settings.setSwitch(.genericCaption, on: true, presetID: preset.id)
        }
        if let signature { settings.signature = signature }
        let resolver = MobileFrameTextResolver(measurer: MobileFrameCoreTextMeasurer())
        let plan = resolver.plan(settings: settings, preset: preset,
                                 photoPixelWidth: photoWidth, photoPixelHeight: photoHeight)
        let pixel = MobileFramePixelLayout(design: plan.design,
                                           photoWidth: photoWidth, photoHeight: photoHeight)
        return FrameCase(preset: preset, plan: plan, pixel: pixel,
                         photoWidth: photoWidth, photoHeight: photoHeight)
    }

    static func allCases() -> [FrameCase] {
        MobileFrameCatalog.all.map { preset in
            caseFor(preset, photoWidth: preset.number % 2 == 0 ? 200 : 240,
                    photoHeight: preset.number % 3 == 0 ? 300 : (preset.number % 2 == 0 ? 300 : 180),
                    margin: preset.number % 3 == 0 ? 160 : 100,
                    caption: preset.number % 4 == 0)
        }
    }

    // MARK: - Rendering helpers

    static func render(_ frame: FrameCase, rows: Range<Int>, sixteenBit: Bool = false,
                       signatureImage: CGImage? = nil,
                       plan override: MobileFrameCompositionPlan? = nil) -> Data? {
        guard let context = MobileFrameCompositor.makeContext(width: frame.pixel.canvasWidth,
                                                              height: rows.count,
                                                              sixteenBit: sixteenBit) else { return nil }
        MobileFrameCompositor.drawDecorations(plan: override ?? frame.plan,
                                              pixel: frame.pixel,
                                              signatureImage: signatureImage,
                                              in: context, rowRange: rows)
        return MobileFrameCompositor.packedRows(from: context,
                                                width: frame.pixel.canvasWidth,
                                                rows: rows.count,
                                                layout: sixteenBit ? .rgb16LittleEndian : .rgba8)
    }

    static func renderFull(_ frame: FrameCase, sixteenBit: Bool = false,
                           signatureImage: CGImage? = nil,
                           plan override: MobileFrameCompositionPlan? = nil) -> Data? {
        render(frame, rows: 0..<frame.pixel.canvasHeight, sixteenBit: sixteenBit,
               signatureImage: signatureImage, plan: override)
    }

    static func renderChunks(_ frame: FrameCase, chunk: Int,
                             sixteenBit: Bool = false,
                             signatureImage: CGImage? = nil) -> Data? {
        let bytesPerPixel = sixteenBit ? 6 : 4
        let rowBytes = frame.pixel.canvasWidth * bytesPerPixel
        var assembled = Data(count: rowBytes * frame.pixel.canvasHeight)
        var y = 0
        while y < frame.pixel.canvasHeight {
            let rows = min(chunk, frame.pixel.canvasHeight - y)
            guard let strip = render(frame, rows: y..<(y + rows), sixteenBit: sixteenBit,
                                     signatureImage: signatureImage) else { return nil }
            guard strip.count == rowBytes * rows else { return nil }
            assembled.withUnsafeMutableBytes { destination in
                strip.withUnsafeBytes { source in
                    guard let target = destination.baseAddress,
                          let input = source.baseAddress else { return }
                    memcpy(target.advanced(by: y * rowBytes), input, rowBytes * rows)
                }
            }
            y += rows
        }
        return assembled
    }

    /// The context's raw pixel bytes for one canvas pixel; decorations are
    /// opaque outside the photo, so the parked RGBA layout is the sample.
    static func pixel(_ data: Data, canvasWidth: Int, row: Int, column: Int) -> (Int, Int, Int, Int) {
        let offset = (row * canvasWidth + column) * 4
        let bytes = data.withUnsafeBytes { raw -> (UInt8, UInt8, UInt8, UInt8) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return (0, 0, 0, 0)
            }
            return (base[offset], base[offset + 1], base[offset + 2], base[offset + 3])
        }
        return (Int(bytes.0), Int(bytes.1), Int(bytes.2), Int(bytes.3))
    }

    static func stableHash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for index in 0..<raw.count {
                hash ^= UInt64(base[index])
                hash = hash &* 1099511628211
            }
        }
        return hash
    }

    // MARK: - Checks

    /// Every preset must draw a distinct, non-blank mount with deterministic
    /// textures; a fixed seed plus fixed call order must reproduce bytes.
    static func determinism() throws {
        var hashes = Set<UInt64>()
        for frame in allCases() {
            guard let first = renderFull(frame) else {
                throw MobileFrameCompositorFailure(description:
                    "determinism: \(frame.preset.id) produced no bitmap")
            }
            guard let second = renderFull(frame) else {
                throw MobileFrameCompositorFailure(description:
                    "determinism: \(frame.preset.id) produced no bitmap on the second pass")
            }
            try require(first == second,
                        "determinism: two identical renders of \(frame.preset.id) were not byte-identical; texture seeds are unstable")
            try require(first.count == frame.pixel.canvasWidth * frame.pixel.canvasHeight * 4,
                        "determinism: \(frame.preset.id) packed the wrong number of bytes")
            hashes.insert(stableHash(first))
        }
        try require(hashes.count == MobileFrameCatalog.all.count,
                    "determinism: the 20 presets did not produce 20 distinct mounts; some treatments fall through to the same drawing")
    }

    static func presetCoverage() throws {
        for preset in MobileFrameCatalog.all {
            for (photoWidth, photoHeight) in [(240, 160), (160, 200), (180, 180)] {
                for margin in [60, 160] {
                    let frame = caseFor(preset, photoWidth: photoWidth, photoHeight: photoHeight,
                                        margin: margin)
                    guard let data = renderFull(frame) else {
                        throw MobileFrameCompositorFailure(description:
                            "coverage: \(preset.id) \(photoWidth)x\(photoHeight) margin \(margin) produced no bitmap")
                    }
                    try require(data.count == frame.pixel.canvasWidth * frame.pixel.canvasHeight * 4,
                                "coverage: \(preset.id) packed the wrong number of bytes")
                    let area = frame.pixel.canvasWidth * frame.pixel.canvasHeight
                    let photoArea = frame.pixel.photoWidth * frame.pixel.photoHeight
                    var colours = Set<UInt32>()
                    var opaque = 0
                    data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        var index = 0
                        while index < raw.count {
                            let alpha = base[index + 3]
                            if alpha == 255 { opaque += 1 }
                            if colours.count < 32 {
                                colours.insert(UInt32(base[index]) << 24
                                               | UInt32(base[index + 1]) << 16
                                               | UInt32(base[index + 2]) << 8
                                               | UInt32(alpha))
                            }
                            index += 4
                        }
                    }
                    try require(opaque * 100 >= (area - photoArea) * 90,
                                "coverage: \(preset.id) left part of the mount transparent outside the photo")
                    try require(colours.count >= 8,
                                "coverage: \(preset.id) drew fewer than 8 distinct colours; the treatment looks flattened")
                }
            }
        }
    }

    /// The same canvas rendered as 1, 7, 31 and 64 row strips must equal the
    /// full render row for row, including shadow, pattern and glyph edges.
    static func stripSeams() throws {
        for preset in MobileFrameCatalog.all {
            let large = caseFor(preset, photoWidth: 200, photoHeight: 150, margin: 130)
            guard let full = renderFull(large) else {
                throw MobileFrameCompositorFailure(description:
                    "strip rows: \(preset.id) produced no full render")
            }
            for chunk in [7, 31, 64] {
                guard let chunks = renderChunks(large, chunk: chunk) else {
                    throw MobileFrameCompositorFailure(description:
                        "strip rows: \(preset.id) produced no \(chunk)-row strips")
                }
                guard chunks == full else {
                    throw MobileFrameCompositorFailure(description:
                        "strip rows: \(preset.id) \(chunk)-row strips differ from the full render")
                }
            }
            let single = caseFor(preset, photoWidth: 160, photoHeight: 120, margin: 100)
            guard let singleFull = renderFull(single),
                  let singleRows = renderChunks(single, chunk: 1) else {
                throw MobileFrameCompositorFailure(description:
                    "strip rows: \(preset.id) produced no one-row strips")
            }
            guard singleRows == singleFull else {
                throw MobileFrameCompositorFailure(description:
                    "strip rows: \(preset.id) one-row strips differ from the full render")
            }
        }
        // Every preset carries a text signature and, where allowed, a generic
        // caption through a 31-row strip pass.
        for preset in MobileFrameCatalog.all {
            let frame = caseFor(preset, photoWidth: 200, photoHeight: 150, margin: 120,
                                signature: textSignature("Test Signature"),
                                caption: true)
            guard let full = renderFull(frame),
                  let chunks = renderChunks(frame, chunk: 31) else {
                throw MobileFrameCompositorFailure(description:
                    "strip rows: \(preset.id) signed render failed")
            }
            try require(chunks == full,
                        "strip rows: \(preset.id) signature and caption bands differ between 31-row strips and the full render")
        }
        // PNG signature bands cross strip boundaries on purpose.
        for id in ["signedEdition", "vermilionSeal", "midnightPlaque", "museumBlack"] {
            guard let preset = MobileFrameCatalog.preset(id: id) else { continue }
            let frame = caseFor(preset, photoWidth: 220, photoHeight: 160, margin: 140,
                                signature: pngSignature(tint: .black), caption: true)
            guard let full = renderFull(frame, signatureImage: signatureImage()),
                  let chunks = renderChunks(frame, chunk: 7, signatureImage: signatureImage()) else {
                throw MobileFrameCompositorFailure(description:
                    "strip rows: \(id) signature render failed")
            }
            try require(chunks == full,
                        "strip rows: \(id) signature/text band seams differ between strips and the full render")
        }
    }

    /// Decorations must never overwrite photo pixels: the renderer copies the
    /// developed inner photograph into that rectangle afterwards.
    static func photoProtection() throws {
        for preset in MobileFrameCatalog.all {
            for (photoWidth, photoHeight) in [(240, 160), (160, 240)] {
                let frame = caseFor(preset, photoWidth: photoWidth, photoHeight: photoHeight,
                                    signature: pngSignature(tint: .black))
                guard let context = MobileFrameCompositor.makeContext(width: frame.pixel.canvasWidth,
                                                                      height: frame.pixel.canvasHeight,
                                                                      sixteenBit: false),
                      let pixels = context.data else {
                    throw MobileFrameCompositorFailure(description:
                        "photoRect protection: \(preset.id) produced no bitmap")
                }
                MobileFrameCompositor.drawDecorations(plan: frame.plan, pixel: frame.pixel,
                                                      signatureImage: signatureImage(),
                                                      in: context,
                                                      rowRange: 0..<frame.pixel.canvasHeight)
                let bytes = pixels.assumingMemoryBound(to: UInt8.self)
                let rowBytes = context.bytesPerRow
                for row in frame.pixel.photoY..<(frame.pixel.photoY + frame.pixel.photoHeight) {
                    for column in frame.pixel.photoX..<(frame.pixel.photoX + frame.pixel.photoWidth) {
                        let offset = row * rowBytes + column * 4
                        if bytes[offset] != 0 || bytes[offset + 1] != 0
                            || bytes[offset + 2] != 0 || bytes[offset + 3] != 0 {
                            throw MobileFrameCompositorFailure(description:
                                "photoRect protection: decorations modified the inner photo rectangle of \(preset.id) at (\(column), \(row))")
                        }
                    }
                }
                // The mat next to the photo must have been painted, otherwise
                // the check above would pass on an empty canvas.
                guard frame.pixel.photoX >= 2 else { continue }
                let marginRow = frame.pixel.photoY + frame.pixel.photoHeight / 2
                let marginColumn = frame.pixel.photoX - 2
                let offset = marginRow * rowBytes + marginColumn * 4
                try require(bytes[offset + 3] == 255,
                            "photoRect protection: \(preset.id) left the mat next to the photo transparent")
            }
        }
    }

    /// All visible text must come from the plan. Two plans that differ only in
    /// resolved strings must produce different pixels, and an emptied plan must
    /// remove exactly those glyphs.
    static func contentDrivesDrawing() throws {
        for id in ["signedEdition", "vermilionSeal", "exhibitionIndex", "archiveRecord", "midnightPlaque"] {
            guard let preset = MobileFrameCatalog.preset(id: id) else { continue }
            let first = caseFor(preset, photoWidth: 240, photoHeight: 180,
                                title: "Harbour House", author: "AAA", sealText: "AB")
            let second = caseFor(preset, photoWidth: 240, photoHeight: 180,
                                 title: "Quiet Field", author: "BBB", sealText: "CD")
            guard let firstData = renderFull(first),
                  let secondData = renderFull(second, plan: second.plan) else {
                throw MobileFrameCompositorFailure(description:
                    "content: \(id) produced no bitmap")
            }
            try require(firstData != secondData,
                        "content: \(id) drew identical pixels for different resolved text; visible text is not coming from the plan")
        }
        // A plan whose content is emptied must lose the glyphs but keep the
        // mount: compare against the same plan with text removed.
        guard let preset = MobileFrameCatalog.preset(id: "midnightPlaque") else { return }
        let frame = caseFor(preset, photoWidth: 240, photoHeight: 180)
        guard let withText = renderFull(frame) else {
            throw MobileFrameCompositorFailure(description: "content: plaque render failed")
        }
        let emptyPlan = MobileFrameCompositionPlan(
            design: frame.plan.design,
            acrylicBacking: frame.plan.acrylicBacking,
            acrylicBackingColour: frame.plan.acrylicBackingColour,
            texts: [],
            verticalTexts: [],
            seal: nil,
            plaqueRect: frame.plan.plaqueRect,
            indexAccentRect: frame.plan.indexAccentRect,
            barcode: nil,
            signature: nil,
            warnings: frame.plan.warnings)
        guard let withoutText = renderFull(frame, plan: emptyPlan) else {
            throw MobileFrameCompositorFailure(description: "content: empty plaque render failed")
        }
        try require(withText != withoutText,
                    "content: the plaque plate was identical with and without resolved text; the visible strings are hard-coded")
    }

    /// PNG signatures keep their alpha, are tinted through that alpha and
    /// respect opacity. A missing image must draw nothing.
    static func signatureTinting() throws {
        guard let preset = MobileFrameCatalog.preset(id: "signedEdition") else { return }
        let image = signatureImage()
        let transparent = transparentImage()
        func sample(_ data: Data, _ frame: FrameCase, _ fraction: CGFloat) -> (Int, Int, Int, Int) {
            guard let signature = frame.plan.signature else { return (0, 0, 0, 0) }
            let rect = signature.rect
            let designX = rect.minX + rect.width * fraction
            let designY = rect.midY
            let scale = frame.pixel.scale
            let column = Int((CGFloat(frame.pixel.photoX)
                              + (designX - frame.plan.design.photoRect.minX) * CGFloat(scale)).rounded())
            let row = Int((CGFloat(frame.pixel.photoY)
                           + (designY - frame.plan.design.photoRect.minY) * CGFloat(scale)).rounded())
            return pixel(data, canvasWidth: frame.pixel.canvasWidth, row: row, column: column)
        }
        func render(_ signature: SignaturePlacement) throws -> (Data, FrameCase, Data) {
            let frame = caseFor(preset, photoWidth: 400, photoHeight: 300, signature: signature)
            guard let backgroundData = renderFull(frame, signatureImage: transparent),
                  let drawn = renderFull(frame, signatureImage: image) else {
                throw MobileFrameCompositorFailure(description: "signature: render failed")
            }
            return (backgroundData, frame, drawn)
        }
        // Original colour: left half is opaque red, right half is half alpha red.
        let (originalBackground, originalFrame, original) = try render(pngSignature(tint: .original))
        let left = sample(original, originalFrame, 0.25)
        let right = sample(original, originalFrame, 0.75)
        try require(left.0 > 240 && left.1 < 8 && left.2 < 8,
                    "signature: original PNG colour was not preserved (left half \(left))")
        let backgroundLeft = sample(originalBackground, originalFrame, 0.25)
        let backgroundRight = sample(originalBackground, originalFrame, 0.75)
        let expectedRed = Int(0.5 * 255 + 0.5 * Double(backgroundRight.0))
        let expectedGreen = Int(0.5 * Double(backgroundRight.1))
        let expectedBlue = Int(0.5 * Double(backgroundRight.2))
        try require(abs(right.0 - expectedRed) <= 4
                    && abs(right.1 - expectedGreen) <= 4
                    && abs(right.2 - expectedBlue) <= 4,
                    "signature: half-alpha PNG pixels were not composited once (right half \(right), expected \(expectedRed),\(expectedGreen),\(expectedBlue), background \(backgroundRight))")
        try require(left.0 != backgroundLeft.0 || left.1 != backgroundLeft.1 || left.2 != backgroundLeft.2,
                    "signature: transparent reference and drawn signature were identical")
        // Black tint replaces the image colour with the ink through its alpha.
        let (blackBackground, blackFrame, black) = try render(pngSignature(tint: .black))
        let blackLeft = sample(black, blackFrame, 0.25)
        let blackRight = sample(black, blackFrame, 0.75)
        let blackBackgroundLeft = sample(blackBackground, blackFrame, 0.25)
        let blackBackgroundRight = sample(blackBackground, blackFrame, 0.75)
        try require(blackLeft.0 < 6 && blackLeft.1 < 6 && blackLeft.2 < 6,
                    "signature: black tint did not replace the PNG colour (left half \(blackLeft))")
        let tintExpectedRed = Int(0.5 * Double(blackBackgroundRight.0))
        try require(abs(blackRight.0 - tintExpectedRed) <= 4,
                    "signature: black tint ignored the PNG alpha (right half \(blackRight), expected \(tintExpectedRed))")
        _ = blackBackgroundLeft
        // White tint likewise.
        let (_, whiteFrame, white) = try render(pngSignature(tint: .white))
        let whiteLeft = sample(white, whiteFrame, 0.25)
        try require(whiteLeft.0 > 249 && whiteLeft.1 > 249 && whiteLeft.2 > 249,
                    "signature: white tint did not replace the PNG colour (left half \(whiteLeft))")
        // Opacity multiplies the alpha.
        let (opacityBackground, opacityFrame, opacityData) = try render(pngSignature(tint: .black, opacity: 50))
        let opacityLeft = sample(opacityData, opacityFrame, 0.25)
        let opacityBackgroundLeft = sample(opacityBackground, opacityFrame, 0.25)
        let opacityExpected = Int(Double(opacityBackgroundLeft.0) * 0.5)
        try require(abs(opacityLeft.0 - opacityExpected) <= 5,
                    "signature: opacity did not multiply the PNG alpha (got \(opacityLeft), expected around \(opacityExpected))")
        // A missing image must draw nothing at all.
        let frame = caseFor(preset, photoWidth: 400, photoHeight: 300, signature: pngSignature())
        guard let missing = renderFull(frame, signatureImage: nil),
              let transparentRender = renderFull(frame, signatureImage: transparent) else {
            throw MobileFrameCompositorFailure(description: "signature: missing-image render failed")
        }
        try require(missing == transparentRender,
                    "signature: a missing PNG reference drew pixels instead of nothing")
        // Text signatures come from the plan.
        let textFrame = caseFor(preset, photoWidth: 400, photoHeight: 300,
                                signature: textSignature("Test Signature"))
        let otherFrame = caseFor(preset, photoWidth: 400, photoHeight: 300,
                                 signature: textSignature("Another Mark"))
        guard let textData = renderFull(textFrame),
              let otherData = renderFull(otherFrame) else {
            throw MobileFrameCompositorFailure(description: "signature: text render failed")
        }
        try require(textData != otherData,
                    "signature: different text signatures produced identical pixels")
    }

    /// The packed strip must match the ExportRaster contract for both layouts.
    static func packedRowsContract() throws {
        guard let preset = MobileFrameCatalog.preset(id: "museumBlack") else { return }
        let frame = caseFor(preset, photoWidth: 120, photoHeight: 90)
        guard let context = MobileFrameCompositor.makeContext(width: frame.pixel.canvasWidth,
                                                              height: frame.pixel.canvasHeight,
                                                              sixteenBit: false) else {
            throw MobileFrameCompositorFailure(description: "packing: no 8-bit context")
        }
        MobileFrameCompositor.drawDecorations(plan: frame.plan, pixel: frame.pixel,
                                              signatureImage: nil, in: context,
                                              rowRange: 0..<frame.pixel.canvasHeight)
        guard let rgba = MobileFrameCompositor.packedRows(from: context,
                                                          width: frame.pixel.canvasWidth,
                                                          rows: frame.pixel.canvasHeight,
                                                          layout: .rgba8) else {
            throw MobileFrameCompositorFailure(description: "packing: rgba8 returned nil")
        }
        try require(rgba.count == frame.pixel.canvasWidth * frame.pixel.canvasHeight * 4,
                    "packing: rgba8 byte count does not match width x height x 4")
        guard let rgb16 = MobileFrameCompositor.packedRows(from: context,
                                                           width: frame.pixel.canvasWidth,
                                                           rows: frame.pixel.canvasHeight,
                                                           layout: .rgb16LittleEndian) else {
            throw MobileFrameCompositorFailure(description: "packing: rgb16 widening returned nil")
        }
        try require(rgb16.count == frame.pixel.canvasWidth * frame.pixel.canvasHeight * 6,
                    "packing: rgb16 byte count does not match width x height x 6")
        // One mat pixel: an 8-bit sample widened by 257, RGB only.
        let column = max(0, frame.pixel.photoX - 2)
        let row = frame.pixel.photoY + 2
        let rgbaPixel = pixel(rgba, canvasWidth: frame.pixel.canvasWidth, row: row, column: column)
        try require(rgbaPixel.3 == 255,
                    "packing: decorations were not opaque next to the photo")
        let offset = (row * frame.pixel.canvasWidth + column) * 6
        var packingProblem: String?
        rgb16.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let red = Int(base[offset]) | (Int(base[offset + 1]) << 8)
            let green = Int(base[offset + 2]) | (Int(base[offset + 3]) << 8)
            let blue = Int(base[offset + 4]) | (Int(base[offset + 5]) << 8)
            if abs(red - rgbaPixel.0 * 257) > 2
                || abs(green - rgbaPixel.1 * 257) > 2
                || abs(blue - rgbaPixel.2 * 257) > 2 {
                packingProblem = "packing: 8-bit samples were not widened by 257: RGB16 \(red),\(green),\(blue) from rgba8 \(rgbaPixel)"
            }
        }
        try require(packingProblem == nil, packingProblem ?? "packing: widening failed")
        try require(MobileFrameCompositor.packedRows(from: context,
                                                     width: frame.pixel.canvasWidth + 1,
                                                     rows: frame.pixel.canvasHeight,
                                                     layout: .rgba8) == nil,
                    "packing: a mismatched width was accepted")
        try require(MobileFrameCompositor.packedRows(from: context,
                                                     width: frame.pixel.canvasWidth,
                                                     rows: frame.pixel.canvasHeight + 1,
                                                     layout: .rgba8) == nil,
                    "packing: a mismatched row count was accepted")
    }


    /// 16-bit context: format support, strip consistency, packing and evidence
    /// that the path really carries more than 8 bits.
    static func sixteenBitPath() throws {
        guard MobileFrameCompositor.supportsSixteenBitBitmapContext else {
            print("Frame compositor note: 16-bit RGBA bitmap contexts are unavailable on this host; the TIFF rgb16 export path must be verified on the target OS")
            return
        }
        guard let preset = MobileFrameCatalog.preset(id: "naturalOak") else { return }
        let frame = caseFor(preset, photoWidth: 320, photoHeight: 240, margin: 120)
        guard let eight = renderFull(frame),
              let sixteen = renderFull(frame, sixteenBit: true) else {
            throw MobileFrameCompositorFailure(description: "16-bit: render failed")
        }
        try require(sixteen.count == frame.pixel.canvasWidth * frame.pixel.canvasHeight * 6,
                    "16-bit: rgb16 strip byte count is wrong")
        guard let sixteenAgain = renderFull(frame, sixteenBit: true) else {
            throw MobileFrameCompositorFailure(description: "16-bit: render failed on the second pass")
        }
        try require(sixteen == sixteenAgain,
                    "16-bit: two identical renders were not byte-identical")
        for chunk in [7, 31, 64] {
            guard let chunks = renderChunks(frame, chunk: chunk, sixteenBit: true) else {
                throw MobileFrameCompositorFailure(description: "16-bit: chunked render failed")
            }
            try require(chunks == sixteen,
                        "16-bit: \(chunk)-row strips differ from the full render")
        }
        var precise = 0
        eight.withUnsafeBytes { low in
            sixteen.withUnsafeBytes { high in
                guard let lowBytes = low.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let highBytes = high.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let pixels = frame.pixel.canvasWidth * frame.pixel.canvasHeight
                var index = 0
                while index < pixels {
                    let offset8 = index * 4
                    let offset16 = index * 6
                    let red16 = Int(highBytes[offset16]) | (Int(highBytes[offset16 + 1]) << 8)
                    if abs(red16 - Int(lowBytes[offset8]) * 257) > 4 { precise += 1 }
                    index += 3
                }
            }
        }
        try require(precise > 100,
                    "16-bit: the high-precision path collapsed to 8-bit samples (only \(precise) differing samples)")
        print("Frame compositor note: 16-bit path used RGBA16 sRGB bitmap contexts; \(precise) sampled pixels differ from the widened 8-bit render")
    }

    // MARK: - Entry point

    // MARK: - Seal (08 印泥)

    /// Builds the 08 frame with explicit seal settings at a size where the
    /// seal is large enough to inspect (the normal regression cases are tiny).
    static func sealCase(text: String = "影", font: MobileSealFont = .chongxi,
                         style: MobileSealStyle = .cinnabar, scale: Double = 1, sealPreset: SealDesign.Style? = nil) -> FrameCase {
        let preset = MobileFrameCatalog.preset(id: "vermilionSeal")!
        var settings = MobileFrameSettings()
        settings.enabled = true
        settings.presetID = preset.id
        settings.sealPreset = sealPreset
        settings.sealFont = font
        settings.sealStyle = style
        settings.setSealScale(scale)
        settings.setText(MobileFrameTextOverride(mode: .custom, value: text),
                         for: .sealText, presetID: preset.id)
        let resolver = MobileFrameTextResolver(measurer: MobileFrameCoreTextMeasurer())
        let plan = resolver.plan(settings: settings, preset: preset,
                                 photoPixelWidth: 1200, photoPixelHeight: 800)
        let pixel = MobileFramePixelLayout(design: plan.design,
                                           photoWidth: 1200, photoHeight: 800)
        return FrameCase(preset: preset, plan: plan, pixel: pixel, photoWidth: 1200, photoHeight: 800)
    }

    private static func sealPixelRect(_ frame: FrameCase) -> (x: Int, y: Int, width: Int, height: Int)? {
        guard let seal = frame.plan.seal else { return nil }
        let design = frame.plan.design.photoRect
        let scale = frame.pixel.scale
        let x = Int((Double(frame.pixel.photoX) + (seal.rect.minX - design.minX) * scale).rounded())
        let y = Int((Double(frame.pixel.photoY) + (seal.rect.minY - design.minY) * scale).rounded())
        let width = Int((seal.rect.width * scale).rounded())
        let height = Int((seal.rect.height * scale).rounded())
        return (x, y, max(1, width), max(1, height))
    }

    static func sealRendering() throws {
        let defaultStamp = try MobileSealRenderer.shared.stamp("李洋", .long)
        try require(!defaultStamp.usesKai, "default seal font must cover 李洋")
        try require(defaultStamp.fontName == "ChongXiSmallSeal",
                    "default seal face must be 崇羲篆體")
        let kaiStamp = try MobileSealRenderer.shared.stamp("龘", .long)
        try require(kaiStamp.usesKai, "missing glyph must switch to WenKai, got \(kaiStamp.fontName)")

        // Simplified input uses the traditional glyph when the seal face has
        // that form but not the simplified one.
        let simplified = try MobileSealRenderer.shared.stamp("发风", .long)
        try require(!simplified.usesKai, "simplified seal text should not fall back to WenKai")
        try require(simplified.fontName == "ChongXiSmallSeal",
                    "simplified seal text should stay on the default seal face")
        let traditional = try MobileSealRenderer.shared.stamp("發風", .long)
        let simplifiedData = simplified.image.dataProvider?.data as Data?
        let traditionalData = traditional.image.dataProvider?.data as Data?
        try require(simplifiedData != nil && simplifiedData == traditionalData,
                    "simplified seal text did not use the traditional glyph")
        for preset in SealDesign.Style.allCases {
            for text in ["山", "聽雨", "山中人", "清風明月", "山水有清音", "清風明月入懷"] {
                let stamp = try MobileSealRenderer.shared.stamp(text, preset)
                try require(!stamp.usesKai && stamp.image.height == 768, "seal font or size mismatch")
            }
            let trial = sealCase(text: "清風明月入懷", sealPreset: preset)
            guard let full = renderFull(trial), let strips = renderChunks(trial, chunk: 137),
                  let box = sealPixelRect(trial) else {
                throw MobileFrameCompositorFailure(description: "new seal missing")
            }
            try require(full == strips, "SwiftSeal strip rows differ")
            var red = 0
            for y in box.y..<(box.y + box.height) {
                for x in box.x..<(box.x + box.width) {
                    let i = (y * trial.pixel.canvasWidth + x) * 4
                    if Int(full[i]) - Int(full[i+1]) > 32 { red += 1 }
                }
            }
            try require(red > 30, "SwiftSeal ink missing")
        }
        let frame = sealCase()
        guard let data = renderFull(frame) else {
            throw MobileFrameCompositorFailure(description: "seal render failed")
        }
        guard let rect = sealPixelRect(frame) else {
            throw MobileFrameCompositorFailure(description: "seal plan missing")
        }
        let width = frame.pixel.canvasWidth
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let offset = (y * width + x) * 4
            return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
        }
        func isRed(_ rgb: (Int, Int, Int)) -> Bool {
            rgb.0 > 80 && Double(rgb.0) > Double(rgb.1) * 1.35 && Double(rgb.0) > Double(rgb.2) * 1.35
        }
        func isInk(_ rgb: (Int, Int, Int)) -> Bool {
            rgb.0 > 205 && rgb.1 > 190 && rgb.2 > 170
        }
        var redCount = 0, inkCount = 0, samples = 0
        var inkMinX = Int.max, inkMaxX = -1, inkMinY = Int.max, inkMaxY = -1
        var redR = 0, redG = 0, redB = 0
        for y in rect.y..<(rect.y + rect.height) where y >= 0 && y < frame.pixel.canvasHeight {
            for x in rect.x..<(rect.x + rect.width) where x >= 0 && x < width {
                samples += 1
                let rgb = pixel(x, y)
                if isRed(rgb) {
                    redCount += 1
                    redR += rgb.0; redG += rgb.1; redB += rgb.2
                }
                if isInk(rgb) {
                    inkCount += 1
                    inkMinX = min(inkMinX, x); inkMaxX = max(inkMaxX, x)
                    inkMinY = min(inkMinY, y); inkMaxY = max(inkMaxY, y)
                }
            }
        }
        try require(samples > 0, "seal rect outside canvas")
        let redFraction = Double(redCount) / Double(samples)
        let inkFraction = Double(inkCount) / Double(samples)
        try require(redFraction > 0.72, "seal ground too sparse (\(redFraction))")
        try require(inkFraction > 0.012, "seal character ink missing (\(inkFraction))")
        let inkWidth = inkMaxX - inkMinX + 1, inkHeight = inkMaxY - inkMinY + 1
        try require(inkWidth > rect.width / 3 && inkHeight > rect.height / 3,
                    "single-character seal does not fill the seal centre")

        // Four characters occupy a 2×2 field: ink spans both axes.
        let four = sealCase(text: "李洋之印")
        guard let fourData = renderFull(four), let fourRect = sealPixelRect(four) else {
            throw MobileFrameCompositorFailure(description: "four-character seal render failed")
        }
        var fourInkX = Int.max, fourInkMaxX = -1, fourInkY = Int.max, fourInkMaxY = -1
        for y in fourRect.y..<(fourRect.y + fourRect.height) where y >= 0 && y < four.pixel.canvasHeight {
            for x in fourRect.x..<(fourRect.x + fourRect.width) where x >= 0 && x < four.pixel.canvasWidth {
                let offset = (y * four.pixel.canvasWidth + x) * 4
                let rgb = (Int(fourData[offset]), Int(fourData[offset + 1]), Int(fourData[offset + 2]))
                if isInk(rgb) {
                    fourInkX = min(fourInkX, x); fourInkMaxX = max(fourInkMaxX, x)
                    fourInkY = min(fourInkY, y); fourInkMaxY = max(fourInkMaxY, y)
                }
            }
        }
        try require(fourInkMaxX - fourInkX > fourRect.width * 3 / 5 &&
                        fourInkMaxY - fourInkY > fourRect.height * 3 / 5,
                    "four-character seal does not use the 2×2 field")

        // Scale changes the rendered seal footprint roughly proportionally.
        let scaled = sealCase(scale: 1.5)
        guard let scaledData = renderFull(scaled), let scaledRect = sealPixelRect(scaled) else {
            throw MobileFrameCompositorFailure(description: "scaled seal render failed")
        }
        var scaledRed = 0
        for y in scaledRect.y..<(scaledRect.y + scaledRect.height) where y >= 0 && y < scaled.pixel.canvasHeight {
            for x in scaledRect.x..<(scaledRect.x + scaledRect.width) where x >= 0 && x < scaled.pixel.canvasWidth {
                let offset = (y * scaled.pixel.canvasWidth + x) * 4
                let rgb = (Int(scaledData[offset]), Int(scaledData[offset + 1]), Int(scaledData[offset + 2]))
                if isRed(rgb) { scaledRed += 1 }
            }
        }
        let baseRed = redCount
        try require(scaledRed > baseRed * 2,
                    "seal scale did not grow the cinnabar footprint")

        // Font and style are actually consumed by the drawing, not just stored.
        let kai = sealCase(font: .kai)
        guard let kaiData = renderFull(kai) else {
            throw MobileFrameCompositorFailure(description: "kai seal render failed")
        }
        var fontDiff = 0
        for y in rect.y..<(rect.y + rect.height) where y >= 0 && y < kai.pixel.canvasHeight {
            for x in rect.x..<(rect.x + rect.width) where x >= 0 && x < kai.pixel.canvasWidth {
                let offset = (y * width + x) * 4
                let other = (y * kai.pixel.canvasWidth + x) * 4
                if data[offset] != kaiData[other] || data[offset + 1] != kaiData[other + 1]
                    || data[offset + 2] != kaiData[other + 2] {
                    fontDiff += 1
                }
            }
        }
        try require(fontDiff > 40, "changing seal font did not change the glyphs")
        let oldStyle = sealCase(style: .oldCinnabar)
        guard let oldData = renderFull(oldStyle) else {
            throw MobileFrameCompositorFailure(description: "old cinnabar seal render failed")
        }
        var mixed = 0
        for y in rect.y..<(rect.y + rect.height) where y >= 0 && y < oldStyle.pixel.canvasHeight {
            for x in rect.x..<(rect.x + rect.width) where x >= 0 && x < oldStyle.pixel.canvasWidth {
                let offset = (y * width + x) * 4
                let other = (y * oldStyle.pixel.canvasWidth + x) * 4
                if data[offset] != oldData[other] || data[offset + 1] != oldData[other + 1]
                    || data[offset + 2] != oldData[other + 2] {
                    mixed += 1
                }
            }
        }
        try require(mixed > 60, "changing seal style did not change the cinnabar")
    }

    static func run() throws {
        try determinism()
        try stripSeams()
        try photoProtection()
        try presetCoverage()
        try contentDrivesDrawing()
        try sealRendering()
        try signatureTinting()
        try packedRowsContract()
        try sixteenBitPath()
        print("Frame compositor PASS: 20 presets with native treatments, deterministic textures, 1/7/31/64-row strip seams, photoRect protection, resolved text and signature alpha/tint, rgba8/rgb16 packing"
            + (MobileFrameCompositor.supportsSixteenBitBitmapContext ? ", 16-bit context path" : " (16-bit context unavailable on this host)"))
    }
}

#if MOBILE_FRAME_COMPOSITOR_REGRESSION
@main enum MobileFrameCompositorRegression {
    static func main() {
        do {
            try MobileFrameCompositorCases.run()
        } catch {
            print("Frame compositor FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class MobileFrameCompositorRegression: XCTestCase {
    func testDeterminism() throws { try MobileFrameCompositorCases.determinism() }
    func testStripSeams() throws { try MobileFrameCompositorCases.stripSeams() }
    func testPhotoProtection() throws { try MobileFrameCompositorCases.photoProtection() }
    func testPresetCoverage() throws { try MobileFrameCompositorCases.presetCoverage() }
    func testContentDrivesDrawing() throws { try MobileFrameCompositorCases.contentDrivesDrawing() }
    func testSealRendering() throws { try MobileFrameCompositorCases.sealRendering() }
    func testSignatureTinting() throws { try MobileFrameCompositorCases.signatureTinting() }
    func testPackedRowsContract() throws { try MobileFrameCompositorCases.packedRowsContract() }
    func testSixteenBitPath() throws { try MobileFrameCompositorCases.sixteenBitPath() }
}
#endif
