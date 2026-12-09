// Native DNG/JPEG filesystem regression. No real Photos/library writes.
// Run Tools/check-capture-storage.py /path/to/a/real.dng from the repo root,
// or compile with CAPTURE_STORAGE_REGRESSION and pass --jpeg-only for the
// dependency-free JPEG byte/review/commit path.
#if CAPTURE_STORAGE_REGRESSION
import Foundation
import ImageIO
import CoreGraphics
import CoreImage
import CryptoKit
import Darwin
import UniformTypeIdentifiers

private struct CaptureRegressionFailure: Error { let message: String }
private enum CaptureInjectedFailure: Error, LocalizedError {
    case expected
    var errorDescription: String? { "INJECTED_CAPTURE_PUBLICATION_FAILURE" }
}
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw CaptureRegressionFailure(message: message) }
}
private func expectStoreFailure(_ operation: () throws -> Void) throws {
    do { try operation(); throw CaptureRegressionFailure(message: "Expected protected operation to fail") }
    catch is MobileCaptureStoreError {}
}
private func hashFile(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
    var hash = SHA256()
    while let block = try file.read(upToCount: 64*1024), !block.isEmpty { hash.update(data: block) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
private func sampleRGB(_ image: CGImage) throws -> [UInt8] {
    let side = 64
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    try bytes.withUnsafeMutableBytes { storage in
        guard let context = CGContext(data: storage.baseAddress, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureRegressionFailure(message: "Cannot sample capture thumbnail")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    }
    return bytes
}
private final class CaptureFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-capture-regression-\(UUID().uuidString)")
    let root: URL
    let outside: URL
    init() throws {
        root = base.appendingPathComponent("Library")
        outside = base.appendingPathComponent("outside-do-not-change.dng")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("external-file-must-survive".utf8).write(to: outside)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func records() throws -> [MobilePhoto] {
        let url = root.appendingPathComponent("library.json")
        if !FileManager.default.fileExists(atPath: url.path) { return [] }
        return try JSONDecoder().decode([MobilePhoto].self, from: Data(contentsOf: url))
    }
    func journal(_ id: UUID) -> URL { root.appendingPathComponent(".CaptureTransactions/\(id.uuidString)") }
    func original(_ id: UUID) -> URL { root.appendingPathComponent("Originals/\(id.uuidString).dng") }
    func stage(_ data: Data, save: Bool = true,
               reviewDisposition: MobileCaptureReviewDisposition = .authorized,
               format: MobileCaptureSourceFormat? = nil) throws -> MobileStagedCapture {
        try MobileCaptureStore.stage(data: data, id: UUID(), capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            metadata: .init(mode: "manual", lensID: "test-lens", lensName: "广角", requestedShutterSeconds: 1/125,
                            requestedISO: 100, whiteBalanceTemperature: 5200, whiteBalanceTint: 3,
                            actualShutterSeconds: 1/125, actualISO: 101, actualAperture: 1.8,
                            sourceFormat: format), saveToPhotos: save, sourceFormat: format,
            reviewDisposition: reviewDisposition, root: root)
    }
    func outsideIntact() throws {
        try require(try Data(contentsOf: outside) == Data("external-file-must-survive".utf8), "Capture changed an external file")
    }
    /// Unconfirmed captures that still own an original. The app has no recovery
    /// list any more, so the regression reads the durable inbox to assert what
    /// the production store kept or deleted.
    func pendingReviews() throws -> [UUID: URL] {
        let parent = root.appendingPathComponent(".CaptureTransactions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return [:] }
        var result: [UUID: URL] = [:]
        for name in names.sorted() {
            guard let id = UUID(uuidString: name) else { continue }
            let directory = parent.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["reviewDisposition"] as? String == "awaitingConfirmation" else { continue }
            for ext in ["dng", "jpg"] {
                let file = directory.appendingPathComponent("original." + ext)
                if FileManager.default.fileExists(atPath: file.path) { result[id] = file; break }
            }
        }
        return result
    }
}
private struct CaptureStubPhotos: MobilePhotoLibraryClient {
    func authorizationStatus() -> MobilePhotoLibraryAuthorization { .authorized }
    func requestAddAuthorization() async -> MobilePhotoLibraryAuthorization { .authorized }
    func addPhoto(at fileURL: URL) async throws -> String? { "capture-dng-stub-asset" }
}

@main private enum MobileCaptureStoreRegression {
    static func main() async {
        do {
            if CommandLine.arguments.last == "--jpeg-only" {
                try runJPEGStorage()
                print("PASS JPEG capture storage: real source bytes, JPEG review/confirmation/commit, non-RAW library record and thumbnail")
                return
            }
            guard (2...3).contains(CommandLine.arguments.count) else { throw CaptureRegressionFailure(message: "A real DNG fixture path is required, with an optional contrasting DNG for thumbnail pixels") }
            let fixtureURL = URL(fileURLWithPath: CommandLine.arguments[1])
            guard fixtureURL.pathExtension.lowercased() == "dng", CIRAWFilter(imageURL: fixtureURL) != nil else {
                throw CaptureRegressionFailure(message: "Fixture is not a system-decodable DNG")
            }
            let data = try Data(contentsOf: fixtureURL), hash = try hashFile(fixtureURL)
            if CommandLine.arguments.last == "--attempts-only" {
                try runAttempts(data: data, hash: hash)
                print("PASS capture attempts: fixed exposure contract, bounded nominal ISO tolerance, rejected-attempt deletion, unconfirmed-capture deletion on restart, collision/symlink/authorization safety")
                return
            }
            let framingURL = CommandLine.arguments.count == 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : fixtureURL
            guard framingURL.pathExtension.lowercased() == "dng", CIRAWFilter(imageURL: framingURL) != nil else {
                throw CaptureRegressionFailure(message: "Framing fixture is not a system-decodable DNG")
            }
            try await run(data: data, hash: hash, framingData: Data(contentsOf: framingURL), framingHash: hashFile(framingURL))
            print("PASS capture storage: real DNG bytes/native dimensions/thumbnail, durable confirmation/discard/late-callback guards, unconfirmed-capture deletion on restart, stable identity, pre/post-publication failure recovery, collision/symlink safety, Photos state/unknown retry, guarded deletion and legacy decoding")
        } catch {
            print("FAIL capture storage:", (error as? CaptureRegressionFailure)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    private static func makeJPEG(width: Int = 96, height: Int = 64, orientation: Int = 1) throws -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureRegressionFailure(message: "Cannot create a JPEG fixture context")
        }
        context.setFillColor(CGColor(red: 0.85, green: 0.25, blue: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.35, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let image = context.makeImage() else { throw CaptureRegressionFailure(message: "Cannot create a JPEG fixture image") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CaptureRegressionFailure(message: "Cannot create a JPEG destination")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyOrientation: orientation] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CaptureRegressionFailure(message: "Cannot finish the JPEG fixture") }
        return data as Data
    }

    static func runJPEGStorage() throws {
        let data = try makeJPEG()
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fixture = try CaptureFixture()

        // A JPEG cannot be relabelled as RAW in either direction.
        do {
            let mislabelled = try fixture.stage(data, format: .raw)
            _ = mislabelled
            throw CaptureRegressionFailure(message: "JPEG bytes were accepted as RAW")
        } catch is MobileCaptureStoreError {}
        let good = try fixture.stage(data, save: false, reviewDisposition: .awaitingConfirmation, format: .jpeg)
        try require(good.fileURL.pathExtension.lowercased() == "jpg", "JPEG review source kept a DNG extension")
        try require(try hashFile(good.fileURL) == hash, "JPEG staging transcoded or changed the source bytes")
        try require(good.metadata.sourceFormat == .jpeg && good.metadata.rawFormat == nil,
                    "JPEG review metadata was labelled as RAW")
        let approved = try MobileCaptureStore.confirmReview(good, root: fixture.root)
        let photo = try MobileCaptureStore.commit(approved, photos: [], root: fixture.root)
        try require(!photo.isRAW && photo.relativeSource.hasSuffix(".jpg") && photo.filename.hasSuffix(".jpg"),
                    "JPEG capture was committed as a RAW library item")
        try require(photo.captureMetadata?.sourceFormat == .jpeg && photo.captureMetadata?.rawFormat == nil,
                    "Committed JPEG lost its honest source metadata")
        try require(photo.width == 96 && photo.height == 64, "Committed JPEG dimensions are wrong")
        try require(try hashFile(fixture.root.appendingPathComponent(photo.relativeSource)) == hash,
                    "Committed JPEG was not byte-identical to the captured source")
        try require(try fixture.pendingReviews().isEmpty,
                    "Committed JPEG remained as a pending unconfirmed original")
        try require(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg").path),
                    "JPEG capture did not produce a review/gallery thumbnail")
        try require(try fixture.records() == [photo], "JPEG library index did not contain exactly the committed photo")

        // EXIF orientation is resolved into the library dimensions while the
        // JPEG bytes remain untouched.
        let rotatedData = try makeJPEG(orientation: 6)
        let rotatedStaged = try fixture.stage(rotatedData, save: false,
            reviewDisposition: .awaitingConfirmation, format: .jpeg)
        let rotatedHash = try hashFile(rotatedStaged.fileURL)
        let rotated = try MobileCaptureStore.commit(
            try MobileCaptureStore.confirmReview(rotatedStaged, root: fixture.root), photos: [photo], root: fixture.root)
        try require(rotated.width == 64 && rotated.height == 96,
                    "JPEG EXIF orientation was not reflected in the library dimensions")
        try require(!rotated.isRAW && rotated.captureMetadata?.sourceFormat == .jpeg,
                    "Oriented JPEG was relabelled as RAW")
        try require(try hashFile(fixture.root.appendingPathComponent(rotated.relativeSource)) == rotatedHash,
                    "Oriented JPEG source bytes changed during commit")

        // Retake tombstones must remove only the staged JPEG copy.
        let discarded = try fixture.stage(data, save: false, reviewDisposition: .awaitingConfirmation, format: .jpeg)
        try MobileCaptureStore.discardReview(discarded, root: fixture.root)
        try require(!FileManager.default.fileExists(atPath: discarded.fileURL.path),
                    "JPEG Retake left the staged source behind")
        try require(try hashFile(fixture.root.appendingPathComponent(photo.relativeSource)) == hash,
                    "JPEG Retake changed the committed photo")
        try MobileCaptureStore.recover(root: fixture.root)
        try require(try Set(fixture.records().map(\.id)) == Set([photo.id, rotated.id]),
                    "JPEG retake recovery resurrected or removed a photo")
    }

    static func runAttempts(data: Data, hash: String) throws {
        let fixed = MobileCaptureExposureContract(shutterSeconds: 0.125, iso: 15, aperture: 4)
        var measured = MobileCaptureMetadata(actualShutterSeconds: 0.125, actualISO: 16, actualAperture: 4)
        try require(fixed.rejectionReason(for: measured) == nil, "Known nominal ISO 15 to 16 was rejected")
        measured.actualISO = 15
        measured.actualShutterSeconds = 0.125 * pow(2, 0.079)
        try require(fixed.rejectionReason(for: measured) == nil, "In-tolerance shutter was rejected")
        measured.actualShutterSeconds = 0.125 * pow(2, 0.081)
        try require(fixed.rejectionReason(for: measured) != nil, "Wrong RAW shutter escaped the exposure contract")
        measured.actualShutterSeconds = 0.125
        measured.actualAperture = 3.624
        try require(fixed.rejectionReason(for: measured) != nil, "Wrong RAW iris escaped the aperture-area contract")
        measured.actualAperture = 4
        measured.actualISO = 20
        try require(fixed.rejectionReason(for: measured) != nil, "Material ISO error escaped nominal tolerance")
        let nominal = MobileCaptureExposureContract(iso: 55)
        try require(nominal.rejectionReason(for: .init(actualISO: 50)) == nil, "Known nominal ISO 55 to 50 was rejected")
        measured.actualISO = 15
        measured.actualShutterSeconds = 1.0 / 121
        try require(fixed.rejectionReason(for: measured) != nil, "Observed stale RAW exposure was accepted")
        try require(MobileCaptureExposureContract().rejectionReason(for: .init()) == nil,
                    "Automatic components acquired an artificial exposure contract")
        let automatic = MobileCaptureExposureContract()
        try require(automatic.rejectionReason(for: .init(parameterFrameDeltaSeconds: -0.204, rejectsPreParameterFrame: true)) != nil,
                    "Native automatic pre-parameter RAW frame escaped the contract")
        try require(automatic.rejectionReason(for: .init(parameterFrameDeltaSeconds: 0.125, rejectsPreParameterFrame: true)) == nil &&
                    automatic.rejectionReason(for: .init(parameterFrameDeltaSeconds: -0.0000005, rejectsPreParameterFrame: true)) == nil &&
                    automatic.rejectionReason(for: .init(rejectsPreParameterFrame: true)) == nil,
                    "Missing, current or clock-rounding frame time created a false rejection")
        let matchingNumeric = MobileCaptureMetadata(actualShutterSeconds: 0.125, actualISO: 16, actualAperture: 4,
            parameterFrameDeltaSeconds: -0.204, rejectsPreParameterFrame: false)
        try require(fixed.rejectionReason(for: matchingNumeric) == nil,
                    "Numeric M exposure acquired an unintended timestamp contract")
        let shutterPriority = MobileCaptureExposureContract(shutterSeconds: 0.125)
        var metered = MobileCaptureMetadata(actualShutterSeconds: 0.125, actualISO: 50, commandedISO: 800)
        try require(shutterPriority.rejectionReason(for: metered) != nil,
                    "Software-metered S ISO escaped the per-attempt contract")
        metered.commandedISO = 400; metered.actualISO = 400
        try require(shutterPriority.rejectionReason(for: metered) == nil,
                    "Replacement reused the first software ISO instead of its own command")
        let aperturePriority = MobileCaptureExposureContract(aperture: 4)
        metered = .init(actualShutterSeconds: 1.0 / 250, actualAperture: 4, commandedShutterSeconds: 1.0 / 60)
        try require(aperturePriority.rejectionReason(for: metered) != nil,
                    "Software-metered A shutter escaped the per-attempt contract")
        metered.commandedShutterSeconds = 1.0 / 30; metered.actualShutterSeconds = 1.0 / 30
        try require(aperturePriority.rejectionReason(for: metered) == nil,
                    "Replacement reused the first software shutter instead of its own command")
        metered = .init(actualShutterSeconds: 0.125, actualAperture: 1.48, commandedAperture: 3.9175)
        try require(shutterPriority.rejectionReason(for: metered) != nil,
                    "Software-metered iris escaped the per-attempt contract")
        metered.commandedAperture = 2.4; metered.actualAperture = 2.4
        try require(shutterPriority.rejectionReason(for: metered) == nil,
                    "Replacement reused the first software iris instead of its own command")
        metered = .init(actualShutterSeconds: 0.125, actualISO: 500, actualAperture: 1.48)
        try require(shutterPriority.rejectionReason(for: metered) == nil,
                    "Native automatic ISO or iris was incorrectly treated as a fixed command")
        metered = .init(actualShutterSeconds: 0.125, commandedShutterSeconds: 1.0 / 250)
        try require(shutterPriority.rejectionReason(for: metered) == nil,
                    "Backend command replaced the user's frozen fixed shutter")
        metered.actualShutterSeconds = 1.0 / 250
        try require(shutterPriority.rejectionReason(for: metered) != nil,
                    "Matching a conflicting command bypassed the user's frozen fixed shutter")
        let encoded = try JSONEncoder().encode(MobileCaptureMetadata(commandedShutterSeconds: 0.125, commandedISO: 800, commandedAperture: 2.4,
            parameterFrameDeltaSeconds: -0.204, rejectsPreParameterFrame: true))
        let decoded = try JSONDecoder().decode(MobileCaptureMetadata.self, from: encoded)
        try require(decoded.commandedShutterSeconds == 0.125 && decoded.commandedISO == 800 && decoded.commandedAperture == 2.4,
                    "Per-attempt software commands were not persisted")
        try require(decoded.parameterFrameDeltaSeconds == -0.204 && decoded.rejectsPreParameterFrame == true,
                    "Opt-in native parameter-frame contract was not persisted")
        var legacyMetadata = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        for key in ["commandedShutterSeconds", "commandedISO", "commandedAperture", "parameterFrameDeltaSeconds", "rejectsPreParameterFrame"] { legacyMetadata.removeValue(forKey: key) }
        let legacyDecoded = try JSONDecoder().decode(MobileCaptureMetadata.self, from: JSONSerialization.data(withJSONObject: legacyMetadata))
        try require(legacyDecoded.commandedShutterSeconds == nil && legacyDecoded.commandedISO == nil && legacyDecoded.commandedAperture == nil,
                    "Legacy capture metadata acquired an invented software exposure command")
        try require(legacyDecoded.parameterFrameDeltaSeconds == nil && legacyDecoded.rejectsPreParameterFrame == nil,
                    "Legacy capture metadata acquired an invented frame-time contract")
        try require(fixed.rejectionReason(for: .init()) != nil &&
                    MobileCaptureExposureContract(shutterSeconds: 0.125).rejectionReason(for: .init(actualShutterSeconds: .nan)) != nil &&
                    MobileCaptureExposureContract(iso: 15).rejectionReason(for: .init(actualISO: 0)) != nil,
                    "Missing or invalid fixed exposure metadata was accepted")
        // A continuous duration is compared to its already APEX-resolved value,
        // not a nominal 1/8-second EXIF display value.
        try require(MobileCaptureExposureContract(shutterSeconds: 0.13292489389021472)
            .rejectionReason(for: .init(actualShutterSeconds: 0.13299700063974024)) == nil,
            "APEX-resolved continuous shutter was rejected")

        // Fixed M/S sensor quantization: the acknowledged readback can sit on
        // the device's own minimum while the nominal command is shorter. The
        // detached submit-time proof is the only way that mismatch may pass.
        let minimumShutter = 14.0 / 1_000_000
        func proof(requested: Double, native: Double) -> MobileCaptureShutterReadbackEvidence {
            .init(nativeShutterSeconds: native, requestedShutterSeconds: requested,
                  minimumShutterSeconds: minimumShutter, acknowledgementHostSeconds: 1_700_000_000,
                  photoTimestampDeltaSeconds: 0.120)
        }
        func quantized(requested: Double, actual: Double, mode: String = "manual") -> MobileCaptureMetadata {
            MobileCaptureMetadata(mode: mode, requestedShutterSeconds: requested,
                requestedISO: 400, requestedAperture: 1.8, actualShutterSeconds: actual,
                actualISO: 400, actualAperture: 1.8,
                shutterReadbackEvidence: proof(requested: requested, native: actual))
        }
        let quantizedContract = MobileCaptureExposureContract(shutterSeconds: minimumShutter, iso: 400, aperture: 1.8)
        try require(quantizedContract.rejectionReason(for: quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)) == nil,
                    "Acknowledged 14 us to 18 us sensor quantization was rejected")
        for requested in [15.625e-6, 20e-6, 25e-6] {
            try require(MobileCaptureExposureContract(shutterSeconds: requested, iso: 400, aperture: 1.8)
                .rejectionReason(for: quantized(requested: requested, actual: 18.0 / 1_000_000)) == nil,
                "Nearby acknowledged 18 us sensor quantization was rejected")
        }
        try require(MobileCaptureExposureContract(shutterSeconds: 31.25e-6)
            .rejectionReason(for: quantized(requested: 31.25e-6, actual: 25.0 / 1_000_000, mode: "shutterPriority")) == nil,
            "Acknowledged fixed-S 31.25 us to 25 us sensor quantization was rejected")
        var withoutProof = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        withoutProof.shutterReadbackEvidence = nil
        try require(quantizedContract.rejectionReason(for: withoutProof) != nil,
                    "Quantized shutter passed without detached readback proof")
        var preAcknowledgement = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        var earlyProof = proof(requested: minimumShutter, native: 18.0 / 1_000_000)
        earlyProof.photoTimestampDeltaSeconds = -0.100
        preAcknowledgement.shutterReadbackEvidence = earlyProof
        try require(quantizedContract.rejectionReason(for: preAcknowledgement) != nil,
                    "Photo timestamp before the native ACK supplied quantization proof")
        var differentRequest = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        differentRequest.shutterReadbackEvidence = proof(requested: 15.625e-6, native: 18.0 / 1_000_000)
        try require(quantizedContract.rejectionReason(for: differentRequest) != nil,
                    "Different accepted shutter request supplied quantization proof")
        var nonfiniteReadback = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        var invalidProof = proof(requested: minimumShutter, native: 18.0 / 1_000_000)
        invalidProof.nativeShutterSeconds = .nan
        nonfiniteReadback.shutterReadbackEvidence = invalidProof
        try require(quantizedContract.rejectionReason(for: nonfiniteReadback) != nil,
                    "Nonfinite native shutter readback supplied quantization proof")
        var unsafeDrift = quantized(requested: minimumShutter, actual: 30.0 / 1_000_000)
        unsafeDrift.shutterReadbackEvidence = proof(requested: minimumShutter, native: 18.0 / 1_000_000)
        try require(quantizedContract.rejectionReason(for: unsafeDrift) != nil,
                    "EXIF/APEX drift away from the acknowledged readback was accepted")
        var automaticMode = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        automaticMode.mode = "auto"
        try require(quantizedContract.rejectionReason(for: automaticMode) != nil,
                    "Automatic shutter route acquired explicit fixed-shutter quantization proof")
        let staleContract = MobileCaptureExposureContract(shutterSeconds: 0.125, iso: 400, aperture: 1.8)
        let stale = quantized(requested: 0.125, actual: 1.0 / 121)
        try require(staleContract.rejectionReason(for: stale) != nil,
                    "Unrelated 1/121 stale exposure passed through quantization proof")
        var wrongISO = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        wrongISO.actualISO = 800
        try require(quantizedContract.rejectionReason(for: wrongISO) != nil,
                    "ISO mismatch escaped alongside quantization proof")
        var wrongAperture = quantized(requested: minimumShutter, actual: 18.0 / 1_000_000)
        wrongAperture.actualAperture = 2.4
        try require(quantizedContract.rejectionReason(for: wrongAperture) != nil,
                    "Aperture mismatch escaped alongside quantization proof")
        let proofEncoded = try JSONEncoder().encode(quantized(requested: minimumShutter, actual: 18.0 / 1_000_000))
        let proofDecoded = try JSONDecoder().decode(MobileCaptureMetadata.self, from: proofEncoded)
        try require(proofDecoded.shutterReadbackEvidence != nil,
                    "Detached shutter readback proof was not persisted")
        var legacyProof = try JSONSerialization.jsonObject(with: proofEncoded) as! [String: Any]
        legacyProof.removeValue(forKey: "shutterReadbackEvidence")
        let legacyProofDecoded = try JSONDecoder().decode(MobileCaptureMetadata.self,
            from: JSONSerialization.data(withJSONObject: legacyProof))
        try require(legacyProofDecoded.shutterReadbackEvidence == nil,
                    "Legacy capture metadata acquired an invented shutter readback proof")

        do {
            // A rejected first exposure is deleted, not archived: no surface in
            // the app can show it again.
            let fixture = try CaptureFixture()
            let first = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            let second = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            try require(try fixture.pendingReviews().count == 2, "Two unconfirmed attempts were not both staged")
            try MobileCaptureStore.discardReview(first, root: fixture.root)
            try require(try !FileManager.default.fileExists(atPath: first.fileURL.path) &&
                        hashFile(second.fileURL) == hash && fixture.pendingReviews()[second.id] != nil &&
                        fixture.pendingReviews()[first.id] == nil,
                        "Discarding the rejected attempt removed the wrong bytes")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.pendingReviews().isEmpty && !FileManager.default.fileExists(atPath: second.fileURL.path) &&
                        fixture.records().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "An unconfirmed replacement survived a restart, entered the library or scheduled Photos")
        }
        do {
            // Confirming one attempt leaves the other attempt's bytes untouched.
            let fixture = try CaptureFixture()
            let first = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            let second = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            let approved = try MobileCaptureStore.confirmReview(first, root: fixture.root)
            try expectStoreFailure { try MobileCaptureStore.discardReview(approved, root: fixture.root) }
            try require(try hashFile(first.fileURL) == hash && hashFile(second.fileURL) == hash &&
                        fixture.records().isEmpty && MobileCaptureStore.pendingPhotoSaves(root: fixture.root).isEmpty,
                        "Authorization changed or discarded a confirmed original")
        }
        do {
            // The removed rejected-attempt archive is retired on upgrade.
            let fixture = try CaptureFixture()
            let archive = fixture.root.appendingPathComponent("RejectedCaptureAttempts")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
            try data.write(to: archive.appendingPathComponent("\(UUID().uuidString).dng"))
            try data.write(to: archive.appendingPathComponent("\(UUID().uuidString).json"))
            try MobileCaptureStore.recover(root: fixture.root)
            try require(!FileManager.default.fileExists(atPath: archive.path),
                        "A retired rejected-attempt archive survived the upgrade")
        }
    }

    static func run(data: Data, hash: String, framingData: Data, framingHash: String) async throws {
        do {
            // The primary fixture can be Bayer even if its embedded thumbnail
            // cannot supply a distinct crop reference on this macOS decoder.
            let fixture = try CaptureFixture()
            let capture = try MobileCaptureStore.stage(data: data, id: UUID(), capturedAt: Date(),
                metadata: .init(displayZoomFactor: 2, nativeZoomFactor: 1, framingZoomFactor: 2),
                saveToPhotos: false, root: fixture.root)
            let photo = try MobileCaptureStore.commit(capture, photos: [], root: fixture.root)
            try require(try photo.edit.cropX == 0.25 && photo.edit.cropY == 0.25 &&
                        photo.edit.cropWidth == 0.5 && photo.edit.cropHeight == 0.5 &&
                        photo.captureMetadata?.nativeZoomFactor == 1 && hashFile(fixture.original(photo.id)) == hash,
                        "Cropped capture ignored initial framing")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records() == [photo] && hashFile(fixture.original(photo.id)) == hash,
                        "Primary RAW framing or complete original changed after restart")
        }
        do {
            // A Bayer zoom changes the initial view, never the sensor bytes.
            // The same selection survives an interrupted confirmed handoff.
            let data = framingData, hash = framingHash
            let fixture = try CaptureFixture(), id = UUID()
            let metadata = MobileCaptureMetadata(displayZoomFactor: 2, nativeZoomFactor: 1, framingZoomFactor: 2)
            let pending = try MobileCaptureStore.stage(data: data, id: id, capturedAt: Date(), metadata: metadata,
                saveToPhotos: false, reviewDisposition: .awaitingConfirmation, root: fixture.root)
            try require(try pending.metadata == metadata && hashFile(pending.fileURL) == hash && fixture.records().isEmpty,
                        "Framing metadata or complete RAW changed before explicit confirmation")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && fixture.pendingReviews().isEmpty &&
                        !FileManager.default.fileExists(atPath: pending.fileURL.path) &&
                        MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "An unconfirmed review survived the restart instead of being deleted")
            let restaged = try MobileCaptureStore.stage(data: data, id: UUID(), capturedAt: Date(), metadata: metadata,
                saveToPhotos: false, reviewDisposition: .awaitingConfirmation, root: fixture.root)
            let staged = try MobileCaptureStore.confirmReview(restaged, root: fixture.root)
            do {
                _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                    if case .beforeMetadataCommit = point { throw CaptureInjectedFailure.expected }
                }
                throw CaptureRegressionFailure(message: "Cropped capture did not interrupt before publication")
            } catch is CaptureInjectedFailure {}
            try MobileCaptureStore.recover(root: fixture.root)
            guard var photo = try fixture.records().first else { throw CaptureRegressionFailure(message: "Cropped capture did not recover") }
            try require(photo.edit.cropX == 0.25 && photo.edit.cropY == 0.25 &&
                        photo.edit.cropWidth == 0.5 && photo.edit.cropHeight == 0.5 && !photo.edit.edgeEnabled,
                        "Cropped capture ignored initial framing")
            try require(try photo.captureMetadata == metadata && hashFile(fixture.original(staged.id)) == hash,
                        "Cropped capture rewrote complete DNG bytes or magnification metadata")
            let output = MobileGeometry.plan(width: photo.width, height: photo.height, edit: photo.edit, longEdge: nil)
            try require(abs(output.width * 2 - photo.width) <= 1 && abs(output.height * 2 - photo.height) <= 1,
                        "Cropped capture enlarged pixels instead of selecting the central sensor area")
            let edged = MobileGeometry.enablingFilmEdge(edit: photo.edit, sourceWidth: photo.width, sourceHeight: photo.height)
            let framed = MobileGeometry.plan(width: photo.width, height: photo.height, edit: edged.gateFramingEdit, longEdge: nil)
            try require(edged.edgeEnabled && edged.cropWidth == 1 && edged.cropHeight == 1 &&
                        framed.sourceFromOutput == output.sourceFromOutput && framed.outputSize == output.outputSize,
                        "Enabling film edge lost camera framing or cropped the completed film canvas")

            let thumbnailURL = fixture.root.appendingPathComponent("Thumbnails/\(staged.id.uuidString).jpg")
            let thumbnailSource = CGImageSourceCreateWithURL(thumbnailURL as CFURL, nil)!
            let thumbnail = CGImageSourceCreateImageAtIndex(thumbnailSource, 0, nil)!
            let source = CGImageSourceCreateWithURL(fixture.original(staged.id) as CFURL, nil)!
            let full = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960, kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)!
            let expected = full.cropping(to: CGRect(x: Double(full.width) / 4, y: Double(full.height) / 4,
                width: Double(full.width) / 2, height: Double(full.height) / 2).integral)!
            let actualPixels = try sampleRGB(thumbnail), expectedPixels = try sampleRGB(expected)
            func difference(_ reference: [UInt8]) -> Double {
                zip(actualPixels, reference).enumerated().reduce(0.0) { sum, item in
                    item.offset % 4 == 3 ? sum : sum + abs(Double(item.element.0) - Double(item.element.1)) / 255
                } / Double(64 * 64 * 3)
            }
            let mae = difference(expectedPixels), unframedMAE = difference(try sampleRGB(full))
            print("Capture thumbnail pixel MAE: center=\(mae), unframed=\(unframedMAE)")
            try require(mae < 0.025 && mae + 0.001 < unframedMAE,
                        "Capture gallery placeholder shows the uncropped sensor view")

            photo.edit.cropX = 0.1; photo.edit.cropWidth = 0.7; photo.edit.postExposure = 0.8
            try MobileLibrary.save([photo], root: fixture.root)
            try require(try MobileCaptureStore.commit(staged, photos: [photo], root: fixture.root) == photo,
                        "Confirmed framing retry reset subsequent user edits")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records() == [photo] && hashFile(fixture.original(staged.id)) == hash,
                        "Restart reapplied camera default crop over user edits")
            print("PASS capture framing: 2x initial crop/thumbnail pixels/edge migration, original SHA preserved, recovery retains later edits")
        }
        for factor in [nil, 1.0, 0.0, -2.0, Double.nan, Double.infinity] as [Double?] {
            let crop = MobileCameraCaptureFraming.normalizedCrop(framingZoomFactor: factor)
            let edit = MobileCameraCaptureFraming.initialEdit(framingZoomFactor: factor)
            try require(crop == CGRect(x: 0, y: 0, width: 1, height: 1) &&
                        edit.cropX == 0 && edit.cropY == 0 && edit.cropWidth == 1 && edit.cropHeight == 1,
                        "Legacy or invalid framing cropped an existing full-sensor capture")
        }
        do {
            let legacy = try JSONDecoder().decode(MobileCaptureMetadata.self, from: JSONEncoder().encode(MobileCaptureMetadata()))
            try require(legacy.displayZoomFactor == nil && legacy.nativeZoomFactor == nil && legacy.framingZoomFactor == nil,
                        "Legacy metadata acquired synthetic zoom values")
        }
        do {
            // Persisted pending review must survive process restart without
            // being treated as an already approved capture import.
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let journal = fixture.journal(staged.id).appendingPathComponent("manifest.json")
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as! [String: Any]
            object["reviewDisposition"] = "awaitingConfirmation"
            try JSONSerialization.data(withJSONObject: object).write(to: journal)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && !FileManager.default.fileExists(atPath: staged.fileURL.path) &&
                        fixture.pendingReviews().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "An unconfirmed legacy journal survived the restart instead of being deleted")
        }
        do {
            let fixture = try CaptureFixture(), pending = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            try require(pending.reviewDisposition == .awaitingConfirmation && hashFile(pending.fileURL) == hash,
                        "Review did not retain the immutable genuine DNG")
            let journal = fixture.journal(pending.id).appendingPathComponent("manifest.json")
            let journalBeforeWrite = try Data(contentsOf: journal)
            try expectStoreFailure { _ = try MobileCaptureStore.commit(pending, photos: [], root: fixture.root) }
            try expectStoreFailure { _ = try MobileCaptureStore.beginPhotoSave(id: pending.id, root: fixture.root) }
            // A callback using a legacy/default argument is not Save approval.
            let callback = try MobileCaptureStore.stage(data: data, id: pending.id, capturedAt: pending.capturedAt,
                metadata: pending.metadata, saveToPhotos: pending.saveToPhotos, root: fixture.root)
            try require(callback.reviewDisposition == .awaitingConfirmation && Data(contentsOf: journal) == journalBeforeWrite &&
                        hashFile(pending.fileURL) == hash,
                        "A late callback authorized or rewrote an unconfirmed review")
            let approved = try MobileCaptureStore.confirmReview(pending, root: fixture.root)
            try require(try approved.reviewDisposition == .authorized && hashFile(approved.fileURL) == hash &&
                        fixture.records().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "Save authorization changed RAW bytes or committed before the library handoff")
            try require(try MobileCaptureStore.confirmReview(pending, root: fixture.root) == approved,
                        "Repeated Save authorization was not idempotent")
            try expectStoreFailure { try MobileCaptureStore.discardReview(pending, root: fixture.root) }
            let photo = try MobileCaptureStore.commit(approved, photos: [], root: fixture.root)
            try require(try MobileCaptureStore.confirmReview(pending, root: fixture.root).reviewDisposition == .authorized &&
                        MobileCaptureStore.commit(approved, photos: [photo], root: fixture.root) == photo,
                        "Retry after a completed handoff was not idempotent")
            try expectStoreFailure { try MobileCaptureStore.discardReview(pending, root: fixture.root) }
            try require(try hashFile(fixture.original(photo.id)) == hash && fixture.records() == [photo] &&
                        MobileCaptureStore.pendingPhotoSaves(root: fixture.root).count == 1,
                        "Retake after authorization/commit deleted an original or duplicated its Photos job")
        }
        do {
            let fixture = try CaptureFixture(), pending = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            let forged = MobileStagedCapture(id: pending.id, fileURL: fixture.outside, capturedAt: pending.capturedAt,
                                            metadata: pending.metadata, saveToPhotos: pending.saveToPhotos,
                                            reviewDisposition: .awaitingConfirmation)
            try expectStoreFailure { _ = try MobileCaptureStore.confirmReview(forged, root: fixture.root) }
            try expectStoreFailure { try MobileCaptureStore.discardReview(forged, root: fixture.root) }
            try require(try hashFile(pending.fileURL) == hash && fixture.pendingReviews()[pending.id] != nil,
                        "A forged review path modified the pending RAW or authorized it")
            try fixture.outsideIntact()
            try MobileCaptureStore.discardReview(pending, root: fixture.root)
            try MobileCaptureStore.discardReview(pending, root: fixture.root)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try !FileManager.default.fileExists(atPath: pending.fileURL.path) && fixture.records().isEmpty &&
                        fixture.pendingReviews().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "Retake retained a recoverable capture or scheduled Photos")
            try expectStoreFailure {
                _ = try MobileCaptureStore.stage(data: data, id: pending.id, capturedAt: pending.capturedAt,
                    metadata: pending.metadata, saveToPhotos: pending.saveToPhotos, root: fixture.root)
            }
            try expectStoreFailure { _ = try MobileCaptureStore.confirmReview(pending, root: fixture.root) }
            try require(!FileManager.default.fileExists(atPath: pending.fileURL.path), "Late RAW callback resurrected a discarded review")
        }
        do {
            // Crash after durable Retake but before unlink: restart removes the
            // residue, while the tombstone still blocks any late callback.
            let fixture = try CaptureFixture(), pending = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            do {
                try MobileCaptureStore.discardReview(pending, root: fixture.root) { point in
                    if case .reviewDiscarded = point { throw CaptureInjectedFailure.expected }
                }
                throw CaptureRegressionFailure(message: "Discard checkpoint did not interrupt cleanup")
            } catch is CaptureInjectedFailure {}
            try require((try? hashFile(pending.fileURL)) == hash, "Injected interruption did not retain pre-cleanup RAW")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && fixture.pendingReviews().isEmpty &&
                        !FileManager.default.fileExists(atPath: pending.fileURL.path),
                        "Restart imported a durably discarded original instead of cleaning it")
            try expectStoreFailure {
                _ = try MobileCaptureStore.stage(data: data, id: pending.id, capturedAt: pending.capturedAt,
                    metadata: pending.metadata, saveToPhotos: pending.saveToPhotos, reviewDisposition: .awaitingConfirmation, root: fixture.root)
            }
            try fixture.outsideIntact()
        }
        do {
            // A Save already acknowledged on disk must survive an interrupted
            // caller; restarting may now complete this explicitly approved job.
            let fixture = try CaptureFixture(), pending = try fixture.stage(data, reviewDisposition: .awaitingConfirmation)
            do {
                _ = try MobileCaptureStore.confirmReview(pending, root: fixture.root) { point in
                    if case .reviewAuthorized = point { throw CaptureInjectedFailure.expected }
                }
                throw CaptureRegressionFailure(message: "Authorization checkpoint did not interrupt return")
            } catch is CaptureInjectedFailure {}
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().first?.id == pending.id && hashFile(fixture.original(pending.id)) == hash,
                        "Interrupted explicit Save lost the authorized DNG")
            try expectStoreFailure { try MobileCaptureStore.discardReview(pending, root: fixture.root) }
        }
        do {
            let fixture = try CaptureFixture(), id = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000)
            try MobileCaptureStore.prepareIntent(id: id, capturedAt: date, metadata: .init(), saveToPhotos: false,
                                                 reviewDisposition: .awaitingConfirmation, root: fixture.root)
            let original = fixture.journal(id).appendingPathComponent("original.dng")
            try data.write(to: original)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && !FileManager.default.fileExists(atPath: original.path) &&
                        fixture.pendingReviews().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty,
                        "A crash between RAW publication and stage kept an unconfirmable intent alive")
            // The deleted original cannot be confirmed later.
            try expectStoreFailure { _ = try MobileCaptureStore.confirmReview(id: id, root: fixture.root) }
        }
        do {
            let fixture = try CaptureFixture(), id = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000)
            try MobileCaptureStore.prepareIntent(id: id, capturedAt: date, metadata: .init(), saveToPhotos: false,
                                                 reviewDisposition: .awaitingConfirmation, root: fixture.root)
            try MobileCaptureStore.discardIncompleteIntent(id: id, root: fixture.root)
            try expectStoreFailure {
                _ = try MobileCaptureStore.stage(data: data, id: id, capturedAt: date, metadata: .init(), saveToPhotos: false,
                    reviewDisposition: .awaitingConfirmation, root: fixture.root)
            }
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && fixture.pendingReviews().isEmpty,
                        "Discarded no-result review was restored by a late callback")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let journal = fixture.journal(staged.id).appendingPathComponent("manifest.json")
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as! [String: Any]
            object.removeValue(forKey: "reviewDisposition")
            try JSONSerialization.data(withJSONObject: object).write(to: journal)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().first?.id == staged.id && hashFile(fixture.original(staged.id)) == hash,
                        "Legacy capture journals lost their approved recovery semantics")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            try require(try hashFile(staged.fileURL) == hash, "Staged DNG bytes changed")
            let repeated = try MobileCaptureStore.stage(data: data, id: staged.id, capturedAt: staged.capturedAt,
                metadata: staged.metadata, saveToPhotos: true, root: fixture.root)
            try require(repeated == staged, "Capture callback retry changed stable identity")
            try expectStoreFailure {
                _ = try MobileCaptureStore.stage(data: Data("different".utf8), id: staged.id, capturedAt: staged.capturedAt,
                    metadata: staged.metadata, saveToPhotos: true, root: fixture.root)
            }
            let photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            try require(photo.id == staged.id && photo.isRAW && photo.captureMetadata == staged.metadata && photo.edit.cameraAsShot,
                        "Capture metadata/as-shot WB/identity was lost")
            try require(try hashFile(fixture.original(photo.id)) == hash, "Library original was transcoded")
            let raw = CIRAWFilter(imageURL: fixture.original(photo.id))!
            let swapped = (5...8).contains(raw.orientation.rawValue)
            try require(photo.width == Int(swapped ? raw.nativeSize.height : raw.nativeSize.width) &&
                        photo.height == Int(swapped ? raw.nativeSize.width : raw.nativeSize.height), "Embedded JPEG dimensions replaced RAW native dimensions")
            let thumbnail = fixture.root.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg")
            let source = CGImageSourceCreateWithURL(thumbnail as CFURL, nil)!
            let thumb = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            try require(max(thumb.width, thumb.height) <= 480, "Thumbnail exceeds bounded size")
            try require(!FileManager.default.fileExists(atPath: staged.fileURL.path), "Committed capture retained a second full original")
            let same = try MobileCaptureStore.commit(staged, photos: [photo], root: fixture.root)
            try require(same == photo && (try fixture.records()).count == 1, "Repeated commit duplicated the capture")
            let receipt = try await MobilePhotoLibrarySaver(client: CaptureStubPhotos()).save(fixture.original(photo.id))
            try require(receipt.assetLocalIdentifier == "capture-dng-stub-asset", "DNG failed native handoff validation")
            var edited = photo; edited.edit.postExposure = 0.75
            try JSONEncoder().encode([edited]).write(to: fixture.root.appendingPathComponent("library.json"), options: .atomic)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records() == [edited], "Recovery overwrote an existing capture edit")
            try fixture.outsideIntact()
        }
        for boundary in 0..<4 {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            do {
                _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                    switch (boundary, point) {
                    case (0, .staged), (1, .originalPublished), (2, .thumbnailPublished), (3, .beforeMetadataCommit):
                        throw CaptureInjectedFailure.expected
                    default: break
                    }
                }
                throw CaptureRegressionFailure(message: "Failure injection did not fire")
            } catch is CaptureInjectedFailure {}
            try require(try hashFile(staged.fileURL) == hash, "Pre-recovery failure lost the only durable DNG")
            try MobileCaptureStore.recover(root: fixture.root)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().count == 1 && fixture.records()[0].id == staged.id, "Crash recovery lost or duplicated capture at boundary \(boundary)")
            try require(try hashFile(fixture.original(staged.id)) == hash, "Recovered DNG differs from the camera bytes")
            try require(try MobileCaptureStore.pendingPhotoSaves(root: fixture.root).map(\.id) == [staged.id], "Recovered capture lost pending Photos request")
        }
        for boundary in 0..<4 {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            // A post-rename sync/marker failure must still return the committed
            // photo. Otherwise the caller's stale autosave can erase its entry.
            var photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                switch (boundary, point) {
                case (0, .metadataPublished), (1, .metadataCommitted), (2, .beforeCommitJournal), (3, .commitJournalPublished):
                    throw CaptureInjectedFailure.expected
                default: break
                }
            }
            try require(try fixture.records().map(\.id) == [photo.id] && hashFile(staged.fileURL) == hash,
                        "Post-publication failure lost committed metadata or its retained inbox")
            photo.edit.postExposure = 0.5
            try JSONEncoder().encode([photo]).write(to: fixture.root.appendingPathComponent("library.json"), options: .atomic)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records() == [photo] && hashFile(fixture.original(photo.id)) == hash,
                        "Post-publication recovery lost a caller-adopted photo or its edits")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("library.json"), withIntermediateDirectories: false)
            try expectStoreFailure { _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) }
            try require(try hashFile(staged.fileURL) == hash, "A real pre-publication failure discarded the original")
            try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("library.json"))
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().count == 1, "A pre-publication failure was not recoverable")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                if case .beforeCommitJournal = point { throw CaptureInjectedFailure.expected }
            }
            do {
                try MobileCaptureStore.prepareForDeletion(ids: [photo.id], photos: [photo], root: fixture.root) { point in
                    if case .commitJournalPublished = point { throw CaptureInjectedFailure.expected }
                }
                throw CaptureRegressionFailure(message: "Failed deletion marker sync did not stop the deletion gate")
            } catch is CaptureInjectedFailure {}
            try require(try fixture.records() == [photo] && hashFile(fixture.original(photo.id)) == hash && hashFile(staged.fileURL) == hash,
                        "Failed deletion preparation mutated originals or metadata")
            try MobileCaptureStore.prepareForDeletion(ids: [photo.id], photos: [photo], root: fixture.root)
            _ = try MobileLibraryDeletion.delete(photos: [photo], ids: [photo.id], root: fixture.root)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && fixture.pendingReviews().isEmpty &&
                        !FileManager.default.fileExists(atPath: fixture.original(photo.id).path),
                        "Prepared capture resurrected after a guarded user deletion")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            try expectStoreFailure { try MobileCaptureStore.discardIncompleteIntent(id: staged.id, root: fixture.root) }
            try require(try hashFile(staged.fileURL) == hash, "Discarding an incomplete intent removed a staged RAW")
            do {
                _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                    if case .beforeMetadataCommit = point { throw CaptureInjectedFailure.expected }
                }
            } catch is CaptureInjectedFailure {}
            try expectStoreFailure { try MobileCaptureStore.discardIncompleteIntent(id: staged.id, root: fixture.root) }
            let photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            try expectStoreFailure { try MobileCaptureStore.discardIncompleteIntent(id: staged.id, root: fixture.root) }
            let incompleteID = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000)
            try MobileCaptureStore.prepareIntent(id: incompleteID, capturedAt: date, metadata: .init(), saveToPhotos: false, root: fixture.root)
            let ownedPartial = fixture.journal(incompleteID).appendingPathComponent(".capture.pending-\(UUID().uuidString)")
            try Data("owned-unpublished-write".utf8).write(to: ownedPartial)
            try MobileCaptureStore.discardIncompleteIntent(id: incompleteID, root: fixture.root)
            try require(!FileManager.default.fileExists(atPath: fixture.journal(incompleteID).path) &&
                        (try fixture.records()) == [photo] && (try hashFile(fixture.original(photo.id))) == hash,
                        "Intent cleanup changed a real photo or left its empty recovery row")
            // A late callback after explicit no-result dismissal still stages
            // received bytes under the same capture UUID, without losing RAW.
            _ = try MobileCaptureStore.stage(data: data, id: incompleteID, capturedAt: date, metadata: .init(), saveToPhotos: false, root: fixture.root)
            try expectStoreFailure { try MobileCaptureStore.discardIncompleteIntent(id: incompleteID, root: fixture.root) }
            let receivedID = UUID()
            try MobileCaptureStore.prepareIntent(id: receivedID, capturedAt: date, metadata: .init(), saveToPhotos: false, root: fixture.root)
            let received = fixture.journal(receivedID).appendingPathComponent("original.dng")
            try data.write(to: received)
            try expectStoreFailure { try MobileCaptureStore.discardIncompleteIntent(id: receivedID, root: fixture.root) }
            try require(try hashFile(received) == hash, "Intent-phase original was mistaken for an empty shutter result")
        }
        do {
            // Crash after original publication but before the stage journal:
            // the earlier intent owns the bytes and supplies stable identity.
            let fixture = try CaptureFixture(), id = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000)
            try MobileCaptureStore.prepareIntent(id: id, capturedAt: date, metadata: .init(), saveToPhotos: false, root: fixture.root)
            try data.write(to: fixture.journal(id).appendingPathComponent("original.dng"), options: .atomic)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().first?.id == id && hashFile(fixture.original(id)) == hash,
                        "Complete original between intent and stage was discarded")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let collision = Data("foreign-new-original".utf8)
            try collision.write(to: fixture.original(staged.id))
            try expectStoreFailure { _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) }
            try require(try Data(contentsOf: fixture.original(staged.id)) == collision && hashFile(staged.fileURL) == hash,
                        "Collision handling overwrote one of the originals")
            try FileManager.default.removeItem(at: fixture.original(staged.id))
            try FileManager.default.createSymbolicLink(at: fixture.original(staged.id), withDestinationURL: fixture.outside)
            try expectStoreFailure { _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) }
            try fixture.outsideIntact()
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let forged = MobileStagedCapture(id: staged.id, fileURL: fixture.outside, capturedAt: staged.capturedAt,
                                             metadata: staged.metadata, saveToPhotos: true)
            try expectStoreFailure { _ = try MobileCaptureStore.commit(forged, photos: [], root: fixture.root) }
            let manifestURL = fixture.journal(staged.id).appendingPathComponent("manifest.json")
            do {
                _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root) { point in
                    if case .beforeMetadataCommit = point { throw CaptureInjectedFailure.expected }
                }
            } catch is CaptureInjectedFailure {}
            var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as! [String: Any]
            var photo = manifest["photo"] as! [String: Any]
            photo["relativeSource"] = "../outside-do-not-change.dng"; manifest["photo"] = photo
            try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && FileManager.default.fileExists(atPath: staged.fileURL.path),
                        "An unsafe journal entered the library or discarded its only original")
            try fixture.outsideIntact()
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            let photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            let invalid = try fixture.stage(Data("not-a-raw-image".utf8))
            let incompleteID = UUID()
            try MobileCaptureStore.prepareIntent(id: incompleteID, capturedAt: Date(timeIntervalSince1970: 1_700_000_001),
                                                  metadata: .init(), saveToPhotos: false, root: fixture.root)
            let before = try Data(contentsOf: fixture.root.appendingPathComponent("library.json"))
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try Data(contentsOf: fixture.root.appendingPathComponent("library.json")) == before && fixture.records() == [photo],
                        "One broken capture made ordinary existing photos unavailable or changed their metadata")
            try require(try Data(contentsOf: invalid.fileURL) == Data("not-a-raw-image".utf8),
                        "An undecodable confirmed capture lost its only original")
            try require(!FileManager.default.fileExists(atPath: fixture.journal(incompleteID).path),
                        "An empty shutter intent was left behind")
            try expectStoreFailure { _ = try MobileCaptureStore.beginPhotoSave(id: invalid.id, root: fixture.root) }
            try expectStoreFailure {
                try MobileCaptureStore.prepareIntent(id: UUID(), capturedAt: Date(), metadata: .init(), saveToPhotos: false,
                                                      estimatedBytes: Int64.max, root: fixture.root)
            }
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data)
            _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            let source = try MobileCaptureStore.beginPhotoSave(id: staged.id, root: fixture.root)
            try require(try MobileCaptureStore.allPhotoSaves(root: fixture.root).first?.status == .submitting, "Native submission was not durably marked first")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try MobileCaptureStore.allPhotoSaves(root: fixture.root).first?.status == .unknown &&
                        MobileCaptureStore.pendingPhotoSaves(root: fixture.root).isEmpty, "Interrupted Photos save became automatically retryable")
            try expectStoreFailure { _ = try MobileCaptureStore.beginPhotoSave(id: staged.id, root: fixture.root) }
            _ = try MobileCaptureStore.beginPhotoSave(id: staged.id, allowUnknownRetry: true, root: fixture.root)
            try MobileCaptureStore.finishPhotoSave(id: staged.id, receipt: .init(sourceURL: source, assetLocalIdentifier: "native-asset-id"), root: fixture.root)
            try expectStoreFailure { _ = try MobileCaptureStore.beginPhotoSave(id: staged.id, root: fixture.root) }
            try expectStoreFailure { try MobileCaptureStore.failPhotoSave(id: staged.id, message: "late failure", root: fixture.root) }
            try MobileCaptureStore.markPhotoSaveUnknown(id: staged.id, root: fixture.root)
            let saved = try MobileCaptureStore.allPhotoSaves(root: fixture.root).first
            try require(saved?.status == .saved && saved?.assetLocalIdentifier == "native-asset-id", "Late callback downgraded a successful receipt")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data, save: false)
            let photo = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            try require(try MobileCaptureStore.pendingPhotoSaves(root: fixture.root).isEmpty &&
                        MobileCaptureStore.allPhotoSaves(root: fixture.root).first?.status == .notRequested, "Automatic save off still scheduled a Photos write")
            try MobileCaptureStore.failPhotoSave(id: staged.id, message: "authorization denied", root: fixture.root)
            _ = try MobileCaptureStore.beginPhotoSave(id: staged.id, root: fixture.root)
            try MobileCaptureStore.markPhotoSaveUnknown(id: staged.id, root: fixture.root)
            try require(try MobileCaptureStore.allPhotoSaves(root: fixture.root).first?.status == .unknown, "A native success without durable receipt became retryable")
            let remaining = try MobileLibraryDeletion.delete(photos: [photo], ids: [photo.id], root: fixture.root)
            try require(remaining.isEmpty, "Captured photo could not be deleted")
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try fixture.records().isEmpty && MobileCaptureStore.allPhotoSaves(root: fixture.root).isEmpty &&
                        !FileManager.default.fileExists(atPath: fixture.original(photo.id).path), "Committed capture journal resurrected a user deletion")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data, save: false)
            _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            _ = try MobileCaptureStore.beginPhotoSave(id: staged.id, root: fixture.root)
            try require(try MobileCaptureStore.allPhotoSaves(root: fixture.root).first?.status == .submitting,
                        "Manual save of an original captured with auto-save off was refused")
        }
        do {
            let fixture = try CaptureFixture(), staged = try fixture.stage(data, save: false)
            _ = try MobileCaptureStore.commit(staged, photos: [], root: fixture.root)
            try data.write(to: staged.fileURL)
            try FileManager.default.removeItem(at: fixture.original(staged.id))
            try MobileCaptureStore.recover(root: fixture.root)
            try require(try hashFile(fixture.original(staged.id)) == hash && fixture.records().count == 1,
                        "Deferred cleanup discarded the only remaining committed original")
            try require(!FileManager.default.fileExists(atPath: staged.fileURL.path), "Recovered retained original was not cleaned after repair")
        }
        do {
            let legacy = MobilePhoto(id: UUID(), filename: "legacy.jpg", relativeSource: "Originals/legacy.jpg", width: 10, height: 10, isRAW: false)
            let bytes = try JSONEncoder().encode(legacy)
            var json = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            json.removeValue(forKey: "captureMetadata")
            let decoded = try JSONDecoder().decode(MobilePhoto.self, from: JSONSerialization.data(withJSONObject: json))
            try require(decoded.captureMetadata == nil && decoded == legacy, "Legacy photos without capture metadata no longer decode")
        }
        try runAttempts(data: data, hash: hash)
    }
}
#endif
