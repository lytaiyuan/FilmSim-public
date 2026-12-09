// Isolated personal-signature library gate; no app, Photos, Metal or user-library writes.
// python3 'Tools/check-signature-store.py'
#if SIGNATURE_STORE_REGRESSION
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

private struct SignatureFailure: Error { let message: String }
private enum SignatureInjectedFailure: Error { case expected }

private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw SignatureFailure(message: message) }
}

private func requireThrown(_ operation: () throws -> Void, because message: String,
                           containing needle: String) throws {
    try requireThrown(operation, because: message, containingAny: [needle])
}

private func requireThrown(_ operation: () throws -> Void, because message: String,
                           containingAny needles: [String]) throws {
    do {
        try operation()
    } catch {
        let description = error.localizedDescription
        guard needles.contains(where: { description.contains($0) }) else {
            throw SignatureFailure(message: "\(message); unexpected error: \(description)")
        }
        return
    }
    throw SignatureFailure(message: message)
}

private func requireRejected(_ operation: () async throws -> Void, because message: String,
                             containing needle: String) async throws {
    do {
        try await operation()
    } catch {
        guard error.localizedDescription.contains(needle) else {
            throw SignatureFailure(message: "\(message); unexpected error: \(error.localizedDescription)")
        }
        return
    }
    throw SignatureFailure(message: message)
}

private func isLowercaseSHA256(_ value: String) -> Bool {
    value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

// MARK: - Synthetic fixtures (generated in memory, never committed)

private func makeImage(width: Int, height: Int, opaqueRect: (x: Int, y: Int, w: Int, h: Int)? = nil,
                       extraAlphaPixel: (x: Int, y: Int, a: UInt8)? = nil,
                       shade: UInt8 = 30) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let index = (y * width + x) * 4
            if let rect = opaqueRect, x >= rect.x, x < rect.x + rect.w, y >= rect.y, y < rect.y + rect.h {
                bytes[index] = shade
                bytes[index + 1] = shade
                bytes[index + 2] = shade
                bytes[index + 3] = 255
            } else if let extra = extraAlphaPixel, x == extra.x, y == extra.y {
                bytes[index] = extra.a / 2
                bytes[index + 1] = extra.a / 2
                bytes[index + 2] = extra.a / 2
                bytes[index + 3] = extra.a
            }
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func solidImage(width: Int, height: Int, shade: UInt8) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: bytes.count, by: 4) {
        bytes[index] = shade
        bytes[index + 1] = shade
        bytes[index + 2] = shade
        bytes[index + 3] = 255
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func transparentContentImage() -> CGImage {
    makeImage(width: 64, height: 48, opaqueRect: (12, 10, 28, 20))
}

private func simpleSignatureImage(seed: Int) -> CGImage {
    makeImage(width: 40, height: 24, opaqueRect: (6 + seed % 5, 4, 20, 12), shade: UInt8(30 + seed * 17 % 200))
}

private func encodePNG(_ image: CGImage, frameCount: Int = 1,
                       properties: [CFString: Any]? = nil) throws -> Data {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString,
                                                             frameCount, nil) else {
        throw SignatureFailure(message: "Could not create an isolated PNG fixture")
    }
    if frameCount == 1 {
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
    } else {
        for _ in 0..<frameCount { CGImageDestinationAddImage(destination, image, nil) }
    }
    guard CGImageDestinationFinalize(destination) else {
        throw SignatureFailure(message: "Could not encode an isolated PNG fixture")
    }
    return output as Data
}

private func encodeJPEG(_ image: CGImage) throws -> Data {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw SignatureFailure(message: "Could not create an isolated JPEG fixture")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw SignatureFailure(message: "Could not encode an isolated JPEG fixture")
    }
    return output as Data
}

private func oneBitGrayPNG(width: Int, height: Int) throws -> Data {
    let rowBytes = (width + 7) / 8
    let data = Data(repeating: 0xff, count: rowBytes * height)
    let provider = CGDataProvider(data: data as CFData)!
    let image = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
                        bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return try encodePNG(image)
}

private func transparentSignatureData() throws -> Data {
    try encodePNG(transparentContentImage())
}

private func pixelBytes(_ image: CGImage) -> [UInt8]? {
    let width = image.width, height = image.height
    guard width > 0, height > 0,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return nil }
    return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
}

// MARK: - Fixture directory

private final class SignatureFixture {
    let base: URL
    let root: URL
    let outsideDirectory: URL
    let outsideFile: URL
    let outsidePayload = Data("outside-must-survive".utf8)

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilmSimSignatureStore-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent(MobileSignatureStore.directoryName, isDirectory: true)
        outsideDirectory = base.appendingPathComponent("Outside", isDirectory: true)
        outsideFile = outsideDirectory.appendingPathComponent("sentinel.dat")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: false)
        try outsidePayload.write(to: outsideFile)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func makeStore(checkpoint: (@Sendable (MobileSignatureStore.Checkpoint) throws -> Void)? = nil) -> MobileSignatureStore {
        MobileSignatureStore(root: root, checkpoint: checkpoint)
    }

    func assetDirectory() -> URL { root.appendingPathComponent(MobileSignatureStore.assetsDirectoryName) }
    func stagingDirectory() -> URL { root.appendingPathComponent(MobileSignatureStore.stagingDirectoryName) }
    func catalogURL() -> URL { root.appendingPathComponent(MobileSignatureStore.catalogFilename) }
    func backupURL() -> URL { root.appendingPathComponent(MobileSignatureStore.catalogBackupFilename) }

    func assetNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: assetDirectory().path)) ?? []
    }

    func stagingNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: stagingDirectory().path)) ?? []
    }

    func requireOutsideIntact() throws {
        try require(try Data(contentsOf: outsideFile) == outsidePayload,
                    "A signature operation changed an outside sentinel file")
        let names = try FileManager.default.contentsOfDirectory(atPath: outsideDirectory.path)
        try require(names == ["sentinel.dat"], "A signature operation created files outside its dedicated directory")
    }
}

// MARK: - Regression

@main private enum MobileSignatureStoreRegression {
    static func main() async {
        do {
            try verifyImageValidation()
            try await verifyStagedImportAndLibrary()
            try await verifyRenameReplaceAndDecode()
            try await verifyRemovalAndCleanup()
            try await verifyAtomicPublicationAndCatalogRecovery()
            try await verifyPathAndSymlinkSafety()
            print("PASS signature store: PNG validation/limits/bounds/tint/preview, staged import/dedupe/content addressing, text entries, rename/replace, removal tombstone and referenced-asset retention, atomic publication with catalog rollback, corrupt-index recovery, symlink and path-traversal refusal")
        } catch {
            print("FAIL signature store:", (error as? SignatureFailure)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    // MARK: Image validation

    static func verifyImageValidation() throws {
        let transparent = try transparentSignatureData()
        let analysis = try MobileSignatureImage.analyzePNG(transparent)
        try require(isLowercaseSHA256(analysis.sha256), "Signature digest is not 64 lowercase hexadecimal characters")
        try require(analysis.sha256 == MobileSignatureImage.sha256(of: transparent), "Signature digest is not stable")
        try require(analysis.pixelWidth == 64 && analysis.pixelHeight == 48, "Signature dimensions are wrong")
        try require(analysis.frameCount == 1 && analysis.orientation == 1, "Signature frame/orientation facts are wrong")
        try require(analysis.hasAlphaChannel && analysis.hasTransparentPixels,
                    "Transparent signature was not recorded as transparent")
        try require(analysis.visible == MobileSignatureVisibleBounds(left: 11, top: 9, width: 30, height: 22),
                    "Visible bounds did not include the one-pixel antialias guard: \(analysis.visible)")
        try require(analysis.asset.visibleLeft == 11 && analysis.asset.visibleTop == 9
                    && analysis.asset.visibleWidth == 30 && analysis.asset.visibleHeight == 22,
                    "Asset reference lost the visible bounds")
        try require(MobileSignatureImage.visibleRect(for: analysis.asset, trim: true)
                    == CGRect(x: 11, y: 9, width: 30, height: 22),
                    "Trimmed drawing rectangle is wrong")
        try require(MobileSignatureImage.visibleRect(for: analysis.asset, trim: false)
                    == CGRect(x: 0, y: 0, width: 64, height: 48),
                    "Untrimmed drawing rectangle must keep the full PNG")
        try require(MobileSignatureImage.requiresUpscaleWarning(for: analysis.asset, targetPixelWidth: 31),
                    "Upscale warning did not fire above the source width")
        try require(!MobileSignatureImage.requiresUpscaleWarning(for: analysis.asset, targetPixelWidth: 30),
                    "Upscale warning fired at the source width")

        // A single semi-transparent antialiased pixel still counts as content.
        let faint = makeImage(width: 20, height: 20, opaqueRect: (8, 8, 4, 4), extraAlphaPixel: (2, 3, 64))
        let faintAnalysis = try MobileSignatureImage.analyzePNG(try encodePNG(faint))
        try require(faintAnalysis.visible.left == 1 && faintAnalysis.visible.top == 2,
                    "Semi-transparent edge pixel was not included in the visible bounds: \(faintAnalysis.visible)")

        // Entirely transparent, animated and damaged files are rejected.
        let empty = try encodePNG(makeImage(width: 16, height: 16))
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(empty) },
                          because: "Fully transparent PNG was accepted", containing: "透明")
        let animated = try encodePNG(simpleSignatureImage(seed: 1), frameCount: 2)
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(animated) },
                          because: "Animated PNG was accepted", containing: "动画")
        let valid = try transparentSignatureData()
        for damaged in [Data(valid.prefix(valid.count / 2)),
                        Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x01])] {
            try requireThrown({ _ = try MobileSignatureImage.analyzePNG(damaged) },
                              because: "Damaged PNG was accepted",
                              containingAny: ["损坏", "无法读取", "无法解码", "不完整", "完全透明", "缺少"])
        }
        let jpeg = try encodeJPEG(simpleSignatureImage(seed: 2))
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(jpeg) },
                          because: "JPEG bytes disguised as PNG were accepted", containing: "PNG")

        // Byte, side and total-pixel limits, including overflow-safe maths.
        let oversizedBytes = Data(repeating: 0x42, count: MobileSignatureImage.maximumByteCount + 1)
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(oversizedBytes) },
                          because: "Oversized PNG bytes were accepted", containing: "过大")
        let wide = try encodePNG(solidImage(width: 9000, height: 1, shade: 200))
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(wide) },
                          because: "PNG with a side over 8192 was accepted", containing: "8192")
        let tooManyPixels = try oneBitGrayPNG(width: 8192, height: 4001)
        try requireThrown({ _ = try MobileSignatureImage.analyzePNG(tooManyPixels) },
                          because: "PNG over 32 million pixels was accepted", containing: "3200")
        try requireThrown({ try MobileSignatureImage.validatePixelDimensions(width: 8192, height: 4001) },
                          because: "Pixel count over the total limit was accepted", containing: "3200")
        // Int.max is rejected by the side limit before any multiplication, so
        // the check is overflow-safe without ever computing the product.
        try requireThrown({ try MobileSignatureImage.validatePixelDimensions(width: Int.max, height: Int.max) },
                          because: "Overflowing pixel dimensions were accepted", containing: "8192")
        try requireThrown({ try MobileSignatureImage.validatePixelDimensions(width: 0, height: 4) },
                          because: "Zero-width dimensions were accepted", containing: "尺寸")

        // A fully opaque PNG is kept unchanged and reported as a solid background.
        let opaque = try encodePNG(solidImage(width: 24, height: 12, shade: 250))
        let opaqueAnalysis = try MobileSignatureImage.analyzePNG(opaque)
        try require(opaqueAnalysis.pixelWidth == 24 && opaqueAnalysis.pixelHeight == 12,
                    "Opaque PNG dimensions were lost")
        try require(!opaqueAnalysis.hasTransparentPixels,
                    "Fully opaque PNG was reported as transparent")
        try require(opaqueAnalysis.visible == MobileSignatureVisibleBounds(left: 0, top: 0, width: 24, height: 12),
                    "Fully opaque PNG should keep the full visible rectangle")
        for background in MobileSignaturePreviewBackground.allCases {
            let preview = try MobileSignatureImage.previewImage(of: makeImage(width: 8, height: 6,
                                                                              opaqueRect: (2, 2, 3, 2)),
                                                                background: background, tint: .original,
                                                                maximumPixelSize: 12)
            try require(preview.width <= 12 && preview.height <= 12, "Preview background did not bound the image")
        }

        // Tinting uses the original alpha exactly once (no double premultiply).
        let premultipliedProvider = CGDataProvider(data: Data([64, 32, 16, 128]) as CFData)!
        let premultiplied = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: premultipliedProvider, decode: nil,
                                    shouldInterpolate: false, intent: .defaultIntent)!
        let white = try MobileSignatureImage.tinted(premultiplied, tint: .white)
        let whitePixels = try requirePixelBytes(white)
        try require(whitePixels[3] == 128, "White tint changed the original alpha")
        try require(whitePixels[0] >= 120 && whitePixels[0] <= 136,
                    "White tint applied premultiplication twice: red \(whitePixels[0])")
        let black = try MobileSignatureImage.tinted(premultiplied, tint: .black)
        let blackPixels = try requirePixelBytes(black)
        try require(blackPixels[0] == 0 && blackPixels[1] == 0 && blackPixels[2] == 0,
                    "Black tint did not zero the colour channels")
        try require(blackPixels[3] == 128, "Black tint changed the original alpha")
        let original = try MobileSignatureImage.tinted(premultiplied, tint: .original)
        try require(original === premultiplied, "Original tint should return the source image unchanged")

        // Orientation is normalised before dimensions and bounds are recorded.
        let oriented = try encodePNG(solidImage(width: 9, height: 7, shade: 90),
                                     properties: [kCGImagePropertyOrientation: 6])
        let orientedAnalysis = try MobileSignatureImage.analyzePNG(oriented)
        try require(orientedAnalysis.orientation == 6, "Orientation metadata was not recorded")
        try require(orientedAnalysis.pixelWidth == 7 && orientedAnalysis.pixelHeight == 9,
                    "Orientation-normalised dimensions are wrong")
        let orientedDecoded = try MobileSignatureImage.decodePNG(oriented, maximumPixelSize: 32)
        try require(orientedDecoded.width == 7 && orientedDecoded.height == 9,
                    "Decoded image was not orientation-normalized")

        let smallDecode = try MobileSignatureImage.decodePNG(valid, maximumPixelSize: 16)
        try require(smallDecode.width <= 16 && smallDecode.height <= 16,
                    "Downsampled decode exceeded its pixel bound")
    }

    // MARK: Staged import, text entries and dedupe

    static func verifyStagedImportAndLibrary() async throws {
        let fixture = try SignatureFixture()
        let store = fixture.makeStore()
        let data = try transparentSignatureData()
        let staged = try await store.stagePNG(data: data, name: "  虚构   签名  ")
        try require(staged.name == "虚构 签名", "Signature name was not sanitized")
        try require(staged.asset.sha256 == MobileSignatureImage.sha256(of: data),
                    "Staged import lost its content digest")
        let stagedFiles = fixture.stagingNames()
        try require(stagedFiles == [staged.id.uuidString + ".partial"],
                    "Staged import was not written to the private staging file")
        let empty = try await store.library()
        try require(empty.isEmpty, "Staged import appeared in the library before confirmation")
        let preview = try await store.stagedPreviewImage(staged, maximumPixelSize: 48)
        try require(preview.width <= 48, "Staged preview ignored its pixel bound")

        let entry = try await store.commitStagedImport(staged)
        try require(entry.source == .png, "Committed PNG entry has the wrong source")
        try require(entry.asset == staged.asset, "Committed entry lost its asset reference")
        try require(entry.hasTransparentPixels == true, "Transparent PNG entry was not marked transparent")
        let afterCommit = try await store.library()
        try require(afterCommit.count == 1 && afterCommit[0].id == entry.id,
                    "Confirmed import did not reach the library exactly once")
        try require(fixture.stagingNames().isEmpty, "Committed staging file was not removed")
        let assetURL = try await store.assetURL(sha256: staged.asset.sha256)
        try require(FileManager.default.fileExists(atPath: assetURL.path),
                    "Content-addressed asset file is missing")
        try require(try Data(contentsOf: assetURL) == data,
                    "Content-addressed asset bytes are not the validated original PNG")
        try require(assetURL.lastPathComponent == staged.asset.sha256 + ".png",
                    "Asset file is not named after its digest")

        // Duplicate content is deduplicated but keeps the immutable asset.
        let duplicate = try await store.importPNG(data: data, name: "另一个名字")
        try require(duplicate.id == entry.id, "Duplicate import created a second entry")
        let afterDuplicate = try await store.library()
        try require(afterDuplicate.count == 1, "Duplicate import changed the library count")
        try require(fixture.assetNames().count == 1, "Duplicate import created a second asset file")

        // Different content is a different immutable digest.
        let otherData = try encodePNG(simpleSignatureImage(seed: 3))
        let otherEntry = try await store.importPNG(data: otherData, name: "第二个")
        try require(otherEntry.asset?.sha256 != entry.asset?.sha256, "Different PNGs shared a digest")
        let afterSecond = try await store.library()
        try require(afterSecond.count == 2, "Second PNG was not added to the library")
        try require(fixture.assetNames().count == 2, "Second PNG did not create its own asset")

        // Text signatures are stored only when explicitly saved.
        let text = try await store.saveTextSignature(name: "题款", text: "虚构签名",
                                                    font: .system, weight: .semibold,
                                                    color: .automatic)
        try require(text.source == .text && text.asset == nil, "Text entry carries a PNG asset")
        try require(text.text == "虚构签名" && text.font == .system
                    && text.weight == .semibold && text.color == "auto",
                    "Text entry lost its content or style")
        let duplicateText = try await store.saveTextSignature(name: "重复", text: "虚构签名",
                                                             font: .system, weight: .semibold,
                                                             color: .automatic)
        try require(duplicateText.id == text.id, "Identical text signature was stored twice")
        try await requireRejected({ _ = try await store.saveTextSignature(name: "空", text: "   ") },
                                  because: "Empty text signature was accepted", containing: "不能为空")
        try await requireRejected({ _ = try await store.saveTextSignature(name: "长",
                                                                          text: String(repeating: "字", count: 40)) },
                                  because: "Overlong text signature was accepted", containing: "32")

        // Discarding a staged import leaves the library and staging untouched.
        let discarded = try await store.stagePNG(data: try encodePNG(simpleSignatureImage(seed: 4)), name: "丢弃")
        await store.discardStagedImport(discarded)
        try require(fixture.stagingNames().isEmpty, "Discarded staging file was not removed")
        let afterDiscard = try await store.library()
        try require(afterDiscard.count == 3, "Discarded import changed the library")

        // A tampered staged token is refused and the staging file is kept to retry.
        let retryable = try await store.stagePNG(data: try encodePNG(simpleSignatureImage(seed: 5)), name: "重试")
        let tampered = MobileSignatureStagedImport(id: retryable.id, name: retryable.name,
                                                   asset: retryable.asset,
                                                   hasTransparentPixels: retryable.hasTransparentPixels,
                                                   byteCount: retryable.byteCount + 1)
        try await requireRejected({ _ = try await store.commitStagedImport(tampered) },
                                  because: "Tampered staging token was committed", containing: "失效")
        try require(fixture.stagingNames() == [retryable.id.uuidString + ".partial"],
                    "Failed commit removed the retryable staging file")

        // The catalog stores identity, naming and geometry only, never paths or Base64.
        let catalogText = try String(contentsOf: fixture.catalogURL(), encoding: .utf8)
        try require(catalogText.contains(entry.asset!.sha256), "Catalog lost the content digest")
        try require(catalogText.contains("虚构 签名"), "Catalog lost the user-visible name")
        try require(!catalogText.contains(fixture.root.path), "Catalog stored an absolute path")
        try require(!catalogText.contains("base64") && !catalogText.contains("data:image"),
                    "Catalog stored image payload data")
        try fixture.requireOutsideIntact()
    }

    // MARK: Rename, replace, decode cache and leases

    static func verifyRenameReplaceAndDecode() async throws {
        let fixture = try SignatureFixture()
        let store = fixture.makeStore()
        let data = try transparentSignatureData()
        let original = try await store.importPNG(data: data, name: "原名")
        let originalAsset = try requireAsset(original)

        let renamed = try await store.rename(id: original.id, to: "新名字")
        try require(renamed.name == "新名字" && renamed.version == original.version + 1,
                    "Rename did not update the name or version")
        try require(renamed.asset == originalAsset, "Rename changed the immutable asset reference")
        let oldAssetURL = try await store.assetURL(sha256: originalAsset.sha256)
        try require(FileManager.default.fileExists(atPath: oldAssetURL.path),
                    "Rename removed the asset file")
        let decodedAfterRename = try await store.decodedImage(for: originalAsset, maximumPixelSize: 32)
        try require(decodedAfterRename.pixelWidth <= 32 && decodedAfterRename.pixelHeight <= 32,
                    "Decoded image ignored its pixel bound")

        // A saved photo reference keeps working after the library entry is renamed.
        var placement = SignaturePlacement()
        placement.kind = .png
        placement.png = originalAsset
        let roundTrip = try JSONDecoder().decode(SignaturePlacement.self,
                                                 from: JSONEncoder().encode(placement))
        try require(roundTrip.png == originalAsset,
                    "A photo's stored signature reference changed after a library rename")

        // Replacing the image creates a new digest and keeps the old asset for
        // photos that were rendered with it.
        let replacementData = try encodePNG(simpleSignatureImage(seed: 9))
        let replaced = try await store.replacePNG(id: original.id, data: replacementData)
        let replacementAsset = try requireAsset(replaced)
        try require(replacementAsset.sha256 != originalAsset.sha256,
                    "Replacing a PNG reused the old digest")
        try require(FileManager.default.fileExists(atPath: oldAssetURL.path),
                    "Replacing a PNG deleted the asset older photos still reference")
        let decodedOld = try await store.decodedImage(for: originalAsset, maximumPixelSize: 32)
        try require(decodedOld.image.width > 0, "Old asset stopped decoding after replacement")
        // Replacement adds a removal tombstone, so the old digest keeps the
        // same deletion grace period as an explicitly removed entry.
        let replaceCleaner = fixture.makeStore()
        let replaceGraceCleanup = try await replaceCleaner.cleanupUnreferencedAssets(isReferenced: { _ in false })
        try require(replaceGraceCleanup.isEmpty,
                    "Replacing a PNG made its previous asset immediately deletable")
        try require(FileManager.default.fileExists(atPath: oldAssetURL.path),
                    "Grace-period cleanup deleted the replaced asset")

        // Repeated decodes hit the bounded cache instead of decoding again.
        let firstDecode = try await store.decodedImage(for: replacementAsset, maximumPixelSize: 32)
        let secondDecode = try await store.decodedImage(for: replacementAsset, maximumPixelSize: 32)
        try require(firstDecode.image === secondDecode.image,
                    "Repeated decode did not reuse the bounded cache")
        let smallerDecode = try await store.decodedImage(for: replacementAsset, maximumPixelSize: 16)
        try require(smallerDecode.image !== firstDecode.image,
                    "A different decode size reused the wrong cache entry")
        try require(smallerDecode.pixelWidth <= 16, "Smaller decode ignored its pixel bound")

        // A lease pins a decoded image; releasing twice is safe.
        let lease = try await store.imageLease(for: replacementAsset, maximumPixelSize: 32)
        try require(lease.decoded.sha256 == replacementAsset.sha256, "Lease lost its digest")
        await lease.release()
        await lease.release()

        // Missing assets report unavailable and are repaired by a duplicate
        // import, never silently rendered from stale or foreign bytes.
        try FileManager.default.removeItem(at: try await store.assetURL(sha256: replacementAsset.sha256))
        // Drop the cache first so the missing file, not a stale decoded image,
        // is what the store has to answer.
        await store.clearDecodeCache()
        do {
            _ = try await store.decodedImage(for: replacementAsset, maximumPixelSize: 32)
            throw SignatureFailure(message: "Missing asset decoded successfully")
        } catch let failure as SignatureFailure {
            throw failure
        } catch {
            let description = error.localizedDescription
            try require(description.contains("不可用"),
                        "Missing asset did not report the user-facing unavailable message")
            try require(!description.contains(replacementAsset.sha256),
                        "Unavailable-asset error leaked the content digest")
            try require(!description.contains(fixture.root.path),
                        "Unavailable-asset error leaked a file path")
        }
        let repaired = try await store.importPNG(data: replacementData, name: "修复")
        try require(repaired.id == replaced.id, "Repair import created a second entry")
        let repairedDecoded = try await store.decodedImage(for: replacementAsset, maximumPixelSize: 32)
        try require(repairedDecoded.image.width > 0, "Duplicate import did not republish the missing asset")

        // The decode cache is bounded by count and bytes.
        for seed in 10..<18 {
            _ = try await store.importPNG(data: try encodePNG(simpleSignatureImage(seed: seed)),
                                          name: "缓存 \(seed)")
        }
        let entries = try await store.library()
        for entry in entries {
            if let asset = entry.asset {
                _ = try await store.decodedImage(for: asset, maximumPixelSize: 32)
            }
        }
        let stats = await store.decodeCacheStats()
        try require(stats.count <= MobileSignatureStore.maximumCachedImageCount,
                    "Decode cache exceeded its count bound: \(stats.count)")
        try require(stats.byteCount <= MobileSignatureStore.maximumCachedImageBytes,
                    "Decode cache exceeded its byte bound")
        await store.clearDecodeCache()
        let cleared = await store.decodeCacheStats()
        try require(cleared.count == 0 && cleared.byteCount == 0, "Clearing the decode cache did not release entries")
        try fixture.requireOutsideIntact()
    }

    // MARK: Removal, tombstone and deferred cleanup

    static func verifyRemovalAndCleanup() async throws {
        let fixture = try SignatureFixture()
        let store = fixture.makeStore()
        let data = try transparentSignatureData()
        let entry = try await store.importPNG(data: data, name: "会被移除")
        let asset = try requireAsset(entry)
        let assetURL = try await store.assetURL(sha256: asset.sha256)

        try await store.removeFromLibrary(id: entry.id)
        let afterRemoval = try await store.library()
        try require(afterRemoval.isEmpty, "Removed signature is still listed")
        try require(FileManager.default.fileExists(atPath: assetURL.path),
                    "Removing a library entry deleted the asset (older photos would lose it)")

        // The default grace period keeps the tombstoned asset.
        let defaultCleanup = try await store.cleanupUnreferencedAssets(isReferenced: { _ in false })
        try require(defaultCleanup.isEmpty, "Cleanup deleted an asset inside the removal grace period")
        try require(FileManager.default.fileExists(atPath: assetURL.path),
                    "Grace-period cleanup removed a tombstoned asset")

        // A referenced asset is never deleted, even after the grace period.
        let requested = try await store.cleanupUnreferencedAssets(
            isReferenced: { digest in digest == asset.sha256 },
            minimumAge: 0,
            now: Date().addingTimeInterval(8 * 24 * 60 * 60))
        try require(requested.isEmpty, "Cleanup deleted an asset the reference callback still needs")

        // With the grace period over and no remaining reference the asset goes.
        let removed = try await store.cleanupUnreferencedAssets(
            isReferenced: { _ in false },
            minimumAge: 0,
            now: Date().addingTimeInterval(8 * 24 * 60 * 60))
        try require(removed == [asset.sha256], "Cleanup did not report the deleted digest")
        try require(!FileManager.default.fileExists(atPath: assetURL.path),
                    "Unreferenced asset survived cleanup after the grace period")
        try fixture.requireOutsideIntact()

        // Text entries have no asset and are removed immediately.
        let text = try await store.saveTextSignature(name: "文字", text: "虚构题款")
        try await store.removeFromLibrary(id: text.id)
        let afterText = try await store.library()
        try require(afterText.isEmpty, "Removed text signature is still listed")
        try require(fixture.assetNames().isEmpty, "Text removal created an asset file")

        // Unknown files and symlinked assets make cleanup refuse instead of
        // deleting something it does not own.
        let foreign = fixture.assetDirectory().appendingPathComponent("notes.txt")
        try Data("foreign".utf8).write(to: foreign)
        try await requireRejected({ _ = try await store.cleanupUnreferencedAssets(isReferenced: { _ in false },
                                                                                  minimumAge: -1) },
                                  because: "Cleanup accepted an unknown asset file", containing: "未知文件")
        try require(FileManager.default.fileExists(atPath: foreign.path),
                    "Cleanup deleted an unknown foreign file")
        try FileManager.default.removeItem(at: foreign)

        let symlinkDigest = String(repeating: "a", count: 64)
        let symlinkURL = fixture.assetDirectory().appendingPathComponent(symlinkDigest + ".png")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: fixture.outsideFile)
        try await requireRejected({ _ = try await store.cleanupUnreferencedAssets(isReferenced: { _ in false },
                                                                                  minimumAge: -1) },
                                  because: "Cleanup followed an asset symlink", containing: "符号链接")
        try FileManager.default.removeItem(at: symlinkURL)
        try fixture.requireOutsideIntact()
    }

    // MARK: Atomic publication and catalog recovery

    static func verifyAtomicPublicationAndCatalogRecovery() async throws {
        let fixture = try SignatureFixture()
        let store = fixture.makeStore()
        let firstData = try transparentSignatureData()
        let first = try await store.importPNG(data: firstData, name: "第一张")
        let firstAsset = try requireAsset(first)
        let validCatalog = try Data(contentsOf: fixture.catalogURL())

        // A failing catalog write must keep the previous catalog and leave the
        // published asset as a deferred-cleanup orphan.
        let secondData = try encodePNG(simpleSignatureImage(seed: 20))
        let secondSHA = MobileSignatureImage.sha256(of: secondData)
        let failing = fixture.makeStore { point in
            if case .beforeCatalogWrite = point { throw SignatureInjectedFailure.expected }
        }
        do {
            _ = try await failing.importPNG(data: secondData, name: "不能写入")
            throw SignatureFailure(message: "Injected catalog write failure did not fire")
        } catch is SignatureInjectedFailure {}
        let afterFailure = try await failing.library()
        try require(afterFailure.count == 1 && afterFailure[0].asset?.sha256 == firstAsset.sha256,
                    "Failed catalog write changed the visible library")
        let catalogAfterFailure = try String(contentsOf: fixture.catalogURL(), encoding: .utf8)
        try require(!catalogAfterFailure.contains("不能写入"),
                    "Failed catalog write leaked a partial entry into the catalog")
        let orphanURL = fixture.assetDirectory().appendingPathComponent(secondSHA + ".png")
        try require(FileManager.default.fileExists(atPath: orphanURL.path),
                    "Published asset was missing after the catalog failed (deferred-cleanup invariant)")
        // Cleanup is a separate catalog mutation; use a healthy store for it so
        // the import fault injection stays scoped to the failed import.
        let cleaner = fixture.makeStore()
        let cleaned = try await cleaner.cleanupUnreferencedAssets(isReferenced: { _ in false },
                                                                  minimumAge: -1)
        try require(cleaned.contains(secondSHA), "Cleanup did not reclaim the failed-import orphan")
        try require(!FileManager.default.fileExists(atPath: orphanURL.path),
                    "Failed-import orphan survived cleanup")
        try require(fixture.stagingNames().isEmpty, "Cleanup did not remove abandoned staging files")
        let afterCleanup = try await failing.library()
        try require(afterCleanup.count == 1, "Orphan cleanup damaged the committed catalog")

        // A damaged primary is restored from the last good backup copy.
        try Data("not-a-signature-catalog".utf8).write(to: fixture.catalogURL())
        let recovering = fixture.makeStore()
        let recovered = try await recovering.library()
        try require(recovered.count == 1 && recovered[0].id == first.id,
                    "Corrupt index did not recover the last good catalog")
        let repaired = try Data(contentsOf: fixture.catalogURL())
        try require((try? JSONDecoder().decode(MobileSignatureCatalog.self, from: repaired)) != nil,
                    "Recovered primary catalog is not decodable")

        // With both copies damaged nothing may be overwritten or deleted.
        let corruptPrimary = Data("corrupt-primary".utf8)
        let corruptBackup = Data("corrupt-backup".utf8)
        try corruptPrimary.write(to: fixture.catalogURL())
        try corruptBackup.write(to: fixture.backupURL())
        let unrecoverable = fixture.makeStore()
        try await requireRejected({ _ = try await unrecoverable.library() },
                                  because: "Unrecoverable index was treated as an empty library",
                                  containing: "损坏")
        try require(try Data(contentsOf: fixture.catalogURL()) == corruptPrimary,
                    "Unrecoverable index was overwritten")
        try require(try Data(contentsOf: fixture.backupURL()) == corruptBackup,
                    "Unrecoverable backup index was overwritten")
        try require(fixture.assetNames().contains(firstAsset.sha256 + ".png"),
                    "Unrecoverable index damaged the signature assets")

        // A catalog with an invalid digest is rejected rather than used as a
        // path-traversal vector.
        let invalidDigest = "../" + String(repeating: "a", count: 61)
        let invalidCatalog = String(data: validCatalog, encoding: .utf8)!
            .replacingOccurrences(of: firstAsset.sha256, with: invalidDigest)
        try Data(invalidCatalog.utf8).write(to: fixture.catalogURL())
        try Data(invalidCatalog.utf8).write(to: fixture.backupURL())
        let invalid = fixture.makeStore()
        try await requireRejected({ _ = try await invalid.library() },
                                  because: "Catalog with a path-traversal digest was accepted",
                                  containing: "损坏")
        try fixture.requireOutsideIntact()
    }

    // MARK: Path traversal and symlink safety

    static func verifyPathAndSymlinkSafety() async throws {
        // Malformed digest arguments never become paths.
        let fixture = try SignatureFixture()
        let store = fixture.makeStore()
        try await requireRejected({ _ = try await store.assetURL(sha256: "../outside") },
                                  because: "Path-traversal digest was accepted", containing: "摘要")
        let bogus = MobileFrameSignatureAsset(sha256: "../outside", pixelWidth: 8, pixelHeight: 8,
                                             visibleLeft: 0, visibleTop: 0,
                                             visibleWidth: 8, visibleHeight: 8)
        try await requireRejected({ _ = try await store.decodedImage(for: bogus, maximumPixelSize: 16) },
                                  because: "Malformed asset reference was decoded", containing: "不可用")

        // A display name containing path separators stays display-only.
        let entry = try await store.importPNG(data: try transparentSignatureData(),
                                              name: "../../escape/private name")
        try require(entry.name.contains("escape"), "Library name was unexpectedly changed")
        try require(fixture.assetNames().count == 1, "Unsafe display name created extra assets")
        try fixture.requireOutsideIntact()

        // A symlinked Assets directory is refused before anything is written.
        do {
            let linked = try SignatureFixture()
            try FileManager.default.createDirectory(at: linked.root, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: linked.assetDirectory(), withDestinationURL: linked.outsideDirectory)
            let linkedStore = linked.makeStore()
            try await requireRejected({ _ = try await linkedStore.importPNG(
                data: try transparentSignatureData(), name: "符号链接") },
                because: "Symlinked Assets directory was followed", containing: "符号链接")
            try linked.requireOutsideIntact()
        }

        // A symlinked asset file is refused for decode, publication and cleanup.
        do {
            let linked = try SignatureFixture()
            let linkedStore = linked.makeStore()
            let imported = try await linkedStore.importPNG(data: try transparentSignatureData(), name: "资产")
            let asset = try requireAsset(imported)
            let url = try await linkedStore.assetURL(sha256: asset.sha256)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: linked.outsideFile)
            try await requireRejected({ _ = try await linkedStore.decodedImage(for: asset, maximumPixelSize: 16) },
                                      because: "Symlinked asset file was decoded", containing: "符号链接")
            try await requireRejected({ _ = try await linkedStore.importPNG(
                data: try transparentSignatureData(), name: "再次") },
                because: "Publication followed an asset symlink", containing: "符号链接")
            try await requireRejected({ _ = try await linkedStore.cleanupUnreferencedAssets(
                isReferenced: { _ in false }, minimumAge: -1) },
                because: "Cleanup followed an asset symlink", containing: "符号链接")
            try linked.requireOutsideIntact()
        }

        // A symlinked root is refused.
        do {
            let linked = try SignatureFixture()
            try FileManager.default.createSymbolicLink(at: linked.root,
                                                       withDestinationURL: linked.outsideDirectory)
            let linkedStore = linked.makeStore()
            try await requireRejected({ _ = try await linkedStore.importPNG(
                data: try transparentSignatureData(), name: "根目录") },
                because: "Symlinked library root was followed", containing: "符号链接")
            try linked.requireOutsideIntact()
        }

        // A symlinked catalog is refused instead of being replaced or followed.
        do {
            let linked = try SignatureFixture()
            let linkedStore = linked.makeStore()
            _ = try await linkedStore.importPNG(data: try transparentSignatureData(), name: "索引")
            try FileManager.default.removeItem(at: linked.catalogURL())
            try FileManager.default.removeItem(at: linked.backupURL())
            try FileManager.default.createSymbolicLink(at: linked.catalogURL(),
                                                       withDestinationURL: linked.outsideFile)
            let fresh = linked.makeStore()
            try await requireRejected({ _ = try await fresh.library() },
                                      because: "Symlinked catalog was followed", containing: "符号链接")
            try linked.requireOutsideIntact()
        }

        // File-picker imports are bounded and require a real PNG under a .png
        // extension; the original filename never reaches the catalog.
        do {
            let pickerFixture = try SignatureFixture()
            let pickerStore = pickerFixture.makeStore()
            let jpeg = try encodeJPEG(simpleSignatureImage(seed: 30))
            let fake = pickerFixture.base.appendingPathComponent("user-private-name.png")
            try jpeg.write(to: fake)
            try await requireRejected({ _ = try await pickerStore.importPNG(fileURL: fake, name: "文件") },
                                      because: "JPEG disguised with a png extension was accepted", containing: "PNG")
            let mislabeled = pickerFixture.base.appendingPathComponent("real-content.jpg")
            try transparentSignatureData().write(to: mislabeled)
            try await requireRejected({ _ = try await pickerStore.importPNG(fileURL: mislabeled, name: "文件") },
                                      because: "Non-png extension was accepted", containing: "PNG")
            // A real PNG under a .png extension imports successfully with a
            // generic library name, and the original filename is never stored.
            let goodFile = pickerFixture.base.appendingPathComponent("private-original-name.png")
            try transparentSignatureData().write(to: goodFile)
            let fileEntry = try await pickerStore.importPNG(fileURL: goodFile)
            try require(fileEntry.name == "PNG 签名",
                        "File import should use a generic name unless the caller names it")
            let catalogAfterImport = try String(contentsOf: pickerFixture.catalogURL(), encoding: .utf8)
            try require(!catalogAfterImport.contains("private-original-name"),
                        "Original filename leaked into the signature catalog")
            try require(!catalogAfterImport.contains("user-private-name"),
                        "Previous rejected filename leaked into the signature catalog")
            try pickerFixture.requireOutsideIntact()
        }
    }

    // MARK: - Helpers

    private static func requirePixelBytes(_ image: CGImage) throws -> [UInt8] {
        guard let bytes = pixelBytes(image) else {
            throw SignatureFailure(message: "Could not read the tinted fixture pixels")
        }
        return bytes
    }

    private static func requireAsset(_ entry: MobileSignatureLibraryEntry) throws -> MobileFrameSignatureAsset {
        guard let asset = entry.asset else {
            throw SignatureFailure(message: "PNG library entry has no asset reference")
        }
        return asset
    }
}
#endif
