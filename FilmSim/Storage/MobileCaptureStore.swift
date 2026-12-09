import Foundation
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import CryptoKit
import Darwin

/// Detached proof, frozen at the exact native fixed-shutter submit, that the
/// acknowledged sensor readback was its own quantized shutter rather than a
/// stale or arbitrary exposure. Optional so legacy capture metadata decodes.
struct MobileCaptureShutterReadbackEvidence: Codable, Sendable, Equatable {
    var nativeShutterSeconds: Double
    var requestedShutterSeconds: Double
    var minimumShutterSeconds: Double
    var acknowledgementHostSeconds: Double
    var photoTimestampDeltaSeconds: Double?

    func verifies(nominalRequestedSeconds: Double, actualShutterSeconds: Double?,
                  mode: String, metadataRequestedShutterSeconds: Double?) -> Bool {
        guard mode == "manual" || mode == "shutterPriority",
              nominalRequestedSeconds.isFinite, nominalRequestedSeconds > 0,
              requestedShutterSeconds.isFinite, requestedShutterSeconds > 0,
              nativeShutterSeconds.isFinite, nativeShutterSeconds > 0,
              minimumShutterSeconds.isFinite, minimumShutterSeconds > 0,
              acknowledgementHostSeconds.isFinite, acknowledgementHostSeconds > 0,
              let actualShutterSeconds, actualShutterSeconds.isFinite, actualShutterSeconds > 0,
              let photoTimestampDeltaSeconds, photoTimestampDeltaSeconds.isFinite,
              photoTimestampDeltaSeconds >= -0.000_001,
              let metadataRequestedShutterSeconds,
              abs(metadataRequestedShutterSeconds - nominalRequestedSeconds) <= 1e-9,
              abs(requestedShutterSeconds - nominalRequestedSeconds) <= 1e-9,
              abs(nativeShutterSeconds - requestedShutterSeconds) <= minimumShutterSeconds + 1e-12
        else { return false }
        // The nominal request must actually be outside the strict band, and the
        // photo's resolved EXIF/APEX must agree with the acknowledged readback.
        return abs(log2(actualShutterSeconds / nominalRequestedSeconds)) > 0.08 + 1e-9 &&
            abs(log2(actualShutterSeconds / nativeShutterSeconds)) <= 0.08 + 1e-9
    }
}

/// Shooting intent and measured result are recorded separately from film edits.
struct MobileCaptureMetadata: Codable, Sendable, Equatable {
    var mode: String
    var lensID: String
    var lensName: String
    var requestedShutterSeconds: Double?
    var requestedISO: Float?
    var requestedAperture: Float?
    var whiteBalanceTemperature: Float?
    var whiteBalanceTint: Float?
    var flashMode: String
    var actualShutterSeconds: Double?
    var actualISO: Float?
    var actualAperture: Float?
    var actualWhiteBalanceTemperature: Float?
    var actualWhiteBalanceTint: Float?
    var actualWhiteBalanceRedGain: Float?
    var actualWhiteBalanceGreenGain: Float?
    var actualWhiteBalanceBlueGain: Float?
    var flashFired: Bool?
    var pixelWidth: Int?
    var pixelHeight: Int?
    /// Requested capture route/ceiling stay separate from resolved RAW pixels.
    /// Legacy Bayer captures have nil values and continue to decode unchanged.
    var rawFormat: String?
    /// Legacy captures have nil and are DNG. New JPEG captures record their
    /// real container so review and commit never assume RAW.
    var sourceFormat: MobileCaptureSourceFormat?
    var requestedPixelWidth: Int?
    var requestedPixelHeight: Int?
    /// UI-relative magnification, physical-device zoom, and additional
    /// non-destructive framing are independent. Missing legacy fields mean 1×.
    var displayZoomFactor: Double?
    var nativeZoomFactor: Double?
    var framingZoomFactor: Double?
    /// Numeric values frozen by software metering for this individual native
    /// shutter submission. Native automatic components deliberately stay nil.
    var commandedShutterSeconds: Double?
    var commandedISO: Float?
    var commandedAperture: Float?
    /// A native-automatic/manual-WB capture may have no fixed exposure tuple.
    /// The backend opts those routes into a valid parameter-clock comparison.
    var parameterFrameDeltaSeconds: Double?
    var rejectsPreParameterFrame: Bool?
    /// Fixed M/S shutter readback proof captured at native submit. Legacy
    /// captures and every automatic exposure decode this as nil.
    var shutterReadbackEvidence: MobileCaptureShutterReadbackEvidence?

    init(mode: String = "auto", lensID: String = "", lensName: String = "", requestedShutterSeconds: Double? = nil,
         requestedISO: Float? = nil, requestedAperture: Float? = nil, whiteBalanceTemperature: Float? = nil,
         whiteBalanceTint: Float? = nil, flashMode: String = "off", actualShutterSeconds: Double? = nil,
         actualISO: Float? = nil, actualAperture: Float? = nil, flashFired: Bool? = nil,
         pixelWidth: Int? = nil, pixelHeight: Int? = nil,
         actualWhiteBalanceTemperature: Float? = nil, actualWhiteBalanceTint: Float? = nil,
         actualWhiteBalanceRedGain: Float? = nil, actualWhiteBalanceGreenGain: Float? = nil,
         actualWhiteBalanceBlueGain: Float? = nil, rawFormat: String? = nil,
         sourceFormat: MobileCaptureSourceFormat? = nil,
         requestedPixelWidth: Int? = nil, requestedPixelHeight: Int? = nil,
         displayZoomFactor: Double? = nil, nativeZoomFactor: Double? = nil,
         framingZoomFactor: Double? = nil, commandedShutterSeconds: Double? = nil,
         commandedISO: Float? = nil, commandedAperture: Float? = nil,
         parameterFrameDeltaSeconds: Double? = nil, rejectsPreParameterFrame: Bool? = nil,
         shutterReadbackEvidence: MobileCaptureShutterReadbackEvidence? = nil) {
        self.mode = mode; self.lensID = lensID; self.lensName = lensName
        self.requestedShutterSeconds = requestedShutterSeconds; self.requestedISO = requestedISO
        self.requestedAperture = requestedAperture; self.whiteBalanceTemperature = whiteBalanceTemperature
        self.whiteBalanceTint = whiteBalanceTint; self.flashMode = flashMode
        self.actualShutterSeconds = actualShutterSeconds; self.actualISO = actualISO
        self.actualAperture = actualAperture; self.flashFired = flashFired
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.actualWhiteBalanceTemperature = actualWhiteBalanceTemperature
        self.actualWhiteBalanceTint = actualWhiteBalanceTint
        self.actualWhiteBalanceRedGain = actualWhiteBalanceRedGain
        self.actualWhiteBalanceGreenGain = actualWhiteBalanceGreenGain
        self.actualWhiteBalanceBlueGain = actualWhiteBalanceBlueGain
        self.rawFormat = rawFormat
        self.sourceFormat = sourceFormat
        self.requestedPixelWidth = requestedPixelWidth; self.requestedPixelHeight = requestedPixelHeight
        self.displayZoomFactor = displayZoomFactor; self.nativeZoomFactor = nativeZoomFactor
        self.framingZoomFactor = framingZoomFactor
        self.commandedShutterSeconds = commandedShutterSeconds
        self.commandedISO = commandedISO; self.commandedAperture = commandedAperture
        self.parameterFrameDeltaSeconds = parameterFrameDeltaSeconds
        self.rejectsPreParameterFrame = rejectsPreParameterFrame
        self.shutterReadbackEvidence = shutterReadbackEvidence
    }
}

enum MobileCaptureReviewDisposition: String, Codable, Sendable {
    case awaitingConfirmation, authorized, discarded
}

struct MobileStagedCapture: Sendable, Equatable {
    let id: UUID
    let fileURL: URL
    let capturedAt: Date
    let metadata: MobileCaptureMetadata
    let saveToPhotos: Bool
    let reviewDisposition: MobileCaptureReviewDisposition

    init(id: UUID, fileURL: URL, capturedAt: Date, metadata: MobileCaptureMetadata,
         saveToPhotos: Bool, reviewDisposition: MobileCaptureReviewDisposition = .authorized) {
        self.id = id; self.fileURL = fileURL; self.capturedAt = capturedAt
        self.metadata = metadata; self.saveToPhotos = saveToPhotos
        self.reviewDisposition = reviewDisposition
    }
}

/// Only explicitly fixed exposure components form a capture contract. The RAW
/// decoder's measured duration is already resolved from APEX when available;
/// neither validation nor retry rewrites the DNG's exposure or nominal ISO.
struct MobileCaptureExposureContract: Sendable {
    var shutterSeconds: Double? = nil
    var iso: Float? = nil
    var aperture: Float? = nil

    func rejectionReason(for metadata: MobileCaptureMetadata) -> String? {
        var failures: [String] = []
        if metadata.rejectsPreParameterFrame == true, let delta = metadata.parameterFrameDeltaSeconds,
           delta.isFinite, delta < -0.000001 {
            failures.append(String(format: "原片早于本次参数帧 %.6f 秒", -delta))
        }
        func check(_ name: String, requested: Double?, actual: Double?, multiplier: Double, tolerance: Double,
                   allowance: (() -> Bool)? = nil) {
            guard let requested else { return }
            guard requested.isFinite, requested > 0, let actual, actual.isFinite, actual > 0 else {
                failures.append("\(name)缺少有效原片读数")
                return
            }
            let difference = abs(multiplier * log2(actual / requested))
            if difference > tolerance + 1e-9, allowance?() != true {
                failures.append(String(format: "%@请求 %.7g，原片 %.7g（差 %.3f EV）", name, requested, actual, difference))
            }
        }
        // Each attempt supplies its own software-metered numeric target. Keep
        // user-fixed values authoritative and never reuse the first attempt's
        // automatic values when checking a replacement shot.
        let requestedShutter = shutterSeconds ?? metadata.commandedShutterSeconds
        check("快门", requested: requestedShutter,
              actual: metadata.actualShutterSeconds, multiplier: 1, tolerance: 0.08) {
            guard let fixedRequest = shutterSeconds,
                  let evidence = metadata.shutterReadbackEvidence else { return false }
            return evidence.verifies(nominalRequestedSeconds: fixedRequest,
                actualShutterSeconds: metadata.actualShutterSeconds, mode: metadata.mode,
                metadataRequestedShutterSeconds: metadata.requestedShutterSeconds)
        }
        // DNG's nominal sensitivity steps may report 55 as 50 or 15 as 16.
        // A full stop (or other materially wrong sensitivity) still fails.
        check("ISO", requested: (iso ?? metadata.commandedISO).map(Double.init),
              actual: metadata.actualISO.map(Double.init), multiplier: 1, tolerance: 1.0 / 6)
        check("光圈", requested: (aperture ?? metadata.commandedAperture).map(Double.init),
              actual: metadata.actualAperture.map(Double.init), multiplier: 2, tolerance: 0.15)
        return failures.isEmpty ? nil : failures.joined(separator: "；")
    }
}

enum MobileCapturePhotoSaveStatus: String, Codable, Sendable {
    case notRequested, pending, submitting, saved, failed, unknown
}

struct MobileCapturePhotoSave: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    var status: MobileCapturePhotoSaveStatus
    var message: String?
    var assetLocalIdentifier: String?
    let filename: String
    let sourceURL: URL
}

enum MobileCaptureStoreError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

/// Durable camera capture inbox. Camera callbacks may stage off the main thread;
/// library commit and Photos leases belong to the renderer's serial owner. The
/// lock additionally protects staging against library startup.
///
/// There is no shooting-recovery surface. An unconfirmed original belongs to
/// the review screen that took it: closing the camera, or the process ending,
/// deletes it. Only a capture the user explicitly confirmed may outlive that
/// screen, and then only to finish the save they asked for.
enum MobileCaptureStore {
    enum Checkpoint {
        case staged, originalPublished, thumbnailPublished, beforeMetadataCommit
        case metadataPublished, metadataCommitted, beforeCommitJournal, commitJournalPublished
        case reviewAuthorized, reviewDiscarded
    }
    private enum Phase: String, Codable { case intent, staged, prepared, committed }
    private struct Manifest: Codable {
        var version = 1
        let id: UUID
        let capturedAt: Date
        var metadata: MobileCaptureMetadata
        let saveToPhotos: Bool
        // Missing in v1 journals predating review: treat them as approved so a
        // confirmed capture still completes on the next launch. New camera
        // intents always set this.
        var reviewDisposition: MobileCaptureReviewDisposition? = nil
        /// Legacy journals have nil and contain original.dng.
        var sourceFormat: MobileCaptureSourceFormat? = nil
        var phase: Phase
        var originalDigest: String?
        var photo: MobilePhoto?
        var photoSaveStatus: MobileCapturePhotoSaveStatus
        var photoSaveMessage: String?
        var assetLocalIdentifier: String?
        var effectiveReviewDisposition: MobileCaptureReviewDisposition { reviewDisposition ?? .authorized }
        var effectiveSourceFormat: MobileCaptureSourceFormat { sourceFormat ?? metadata.sourceFormat ?? .raw }
    }
    private enum Kind { case missing, file, directory }
    private static let lock = NSLock()
    private static let parentName = ".CaptureTransactions"
    private static let manifestName = "manifest.json"

    private static func inferredSourceFormat(_ data: Data) -> MobileCaptureSourceFormat? {
        guard data.count >= 3 else { return nil }
        return data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
            && data[data.startIndex + 2] == 0xFF ? .jpeg : .raw
    }

    private static func originalName(for manifest: Manifest) -> String {
        "original." + manifest.effectiveSourceFormat.fileExtension
    }

    private static func originalURL(_ transaction: URL, manifest: Manifest) -> URL {
        transaction.appendingPathComponent(originalName(for: manifest))
    }

    static func prepareIntent(id: UUID, capturedAt: Date, metadata: MobileCaptureMetadata,
                              saveToPhotos: Bool, estimatedBytes: Int64 = 0,
                              sourceFormat: MobileCaptureSourceFormat? = nil,
                              reviewDisposition: MobileCaptureReviewDisposition = .authorized,
                              root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        if estimatedBytes > 0 { try checkDisk(root: root, byteCount: estimatedBytes) }
        let transaction = try transaction(id, root: root, create: true)
        if try kind(transaction.appendingPathComponent(manifestName)) != .missing {
            let existing = try readManifest(transaction, id: id)
            let requestedFormat = sourceFormat ?? metadata.sourceFormat ?? .raw
            guard existing.capturedAt == capturedAt, existing.saveToPhotos == saveToPhotos,
                  existing.effectiveSourceFormat == requestedFormat else {
                throw message("拍摄标识已被另一张照片使用，原片已保留。")
            }
            guard existing.effectiveReviewDisposition != .discarded else { throw message("这张拍摄原片已被重拍丢弃，不能重新保存。") }
            return
        }
        guard reviewDisposition != .discarded else { throw message("不能创建已丢弃的拍摄请求。") }
        let manifest = Manifest(id: id, capturedAt: capturedAt, metadata: metadata, saveToPhotos: saveToPhotos,
                                reviewDisposition: reviewDisposition,
                                sourceFormat: sourceFormat ?? metadata.sourceFormat ?? .raw,
                                phase: .intent, photoSaveStatus: saveToPhotos ? .pending : .notRequested)
        try writeManifest(manifest, transaction: transaction)
    }

    /// The original is fsynced before publication. If later processing fails,
    /// it remains in this inbox until a successful local-library commit.
    static func stage(data: Data, id: UUID, capturedAt: Date, metadata: MobileCaptureMetadata,
                      saveToPhotos: Bool, sourceFormat: MobileCaptureSourceFormat? = nil,
                      reviewDisposition: MobileCaptureReviewDisposition = .authorized,
                      root: URL = MobileLibrary.folder) throws -> MobileStagedCapture {
        guard !data.isEmpty else { throw message("相机未返回完整原片，请重新拍摄。") }
        let requestedFormat = sourceFormat ?? metadata.sourceFormat ?? inferredSourceFormat(data) ?? .raw
        let looksJPEG = data.count >= 3 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
            && data[data.startIndex + 2] == 0xFF
        if requestedFormat == .raw, looksJPEG {
            throw message("收到的是 JPEG 原片，不能按 RAW DNG 保存。")
        }
        if requestedFormat == .jpeg, !looksJPEG {
            throw message("收到并非 JPEG 的原片，未按 JPEG 保存。")
        }
        var effectiveMetadata = metadata
        // RAW legacy metadata keeps a nil source format; a JPEG source is
        // always explicitly recorded so no later stage can mistake it for DNG.
        if requestedFormat == .jpeg {
            effectiveMetadata.sourceFormat = .jpeg
            effectiveMetadata.rawFormat = nil
        }
        try prepareIntent(id: id, capturedAt: capturedAt, metadata: effectiveMetadata, saveToPhotos: saveToPhotos,
                          sourceFormat: requestedFormat, reviewDisposition: reviewDisposition, root: root)
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root, create: true)
        // An explicitly discarded no-result intent can race a late complete
        // camera callback between prepareIntent and this lock. Recreate its
        // journal before publishing any received original bytes.
        if try kind(transaction.appendingPathComponent(manifestName)) == .missing {
            try writeManifest(Manifest(id: id, capturedAt: capturedAt, metadata: effectiveMetadata, saveToPhotos: saveToPhotos,
                                       reviewDisposition: reviewDisposition, sourceFormat: requestedFormat,
                                       phase: .intent, photoSaveStatus: saveToPhotos ? .pending : .notRequested), transaction: transaction)
        }
        var manifest = try readManifest(transaction, id: id)
        guard manifest.effectiveReviewDisposition != .discarded else { throw message("这张拍摄原片已被重拍丢弃，未恢复迟到的相机结果。") }
        let original = originalURL(transaction, manifest: manifest)
        let hash = digest(data)
        if manifest.phase == .prepared || manifest.phase == .committed {
            guard manifest.originalDigest == hash else { throw message("同一拍摄标识收到不同的原片，未覆盖文件。") }
            return staged(manifest, transaction: transaction)
        }
        if try kind(original) == .missing {
            try checkDisk(root: root, byteCount: Int64(data.count))
            try atomicWrite(data, to: original, replace: false)
        } else {
            guard try fileDigest(original) == hash else { throw message("拍摄原片位置已有不同原片，未覆盖文件。") }
            if manifest.phase == .staged, manifest.originalDigest == hash {
                return staged(manifest, transaction: transaction)
            }
        }
        manifest.metadata = effectiveMetadata; manifest.originalDigest = hash; manifest.phase = .staged
        try writeManifest(manifest, transaction: transaction)
        return staged(manifest, transaction: transaction)
    }

    /// This durable authorization is the Save action's only transition. It
    /// does not publish a library item or submit anything to PhotoKit.
    static func confirmReview(_ value: MobileStagedCapture, root: URL = MobileLibrary.folder,
                              checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> MobileStagedCapture {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root), transaction = try transaction(value.id, root: root)
        var manifest = try matchingManifest(value, transaction: transaction)
        return try confirmReviewUnlocked(&manifest, transaction: transaction, checkpoint: checkpoint)
    }

    static func confirmReview(id: UUID, root: URL = MobileLibrary.folder,
                              checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> MobileStagedCapture {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root), transaction = try transaction(id, root: root)
        var manifest = try readManifest(transaction, id: id)
        return try confirmReviewUnlocked(&manifest, transaction: transaction, checkpoint: checkpoint)
    }

    /// Persist a tombstone before removing the owned original. Late camera
    /// callbacks and process restart must never resurrect a Retake result.
    static func discardReview(_ value: MobileStagedCapture, root: URL = MobileLibrary.folder,
                              checkpoint: ((Checkpoint) throws -> Void)? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root), transaction = try transaction(value.id, root: root)
        var manifest = try matchingManifest(value, transaction: transaction)
        try discardReviewUnlocked(&manifest, transaction: transaction, checkpoint: checkpoint)
    }

    static func commit(_ value: MobileStagedCapture, photos: [MobilePhoto], root: URL = MobileLibrary.folder,
                       checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> MobilePhoto {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(value.id, root: root)
        var manifest = try readManifest(transaction, id: value.id)
        let expected = originalURL(transaction, manifest: manifest).standardizedFileURL
        guard value.fileURL.standardizedFileURL == expected else { throw message("拍摄原片路径与拍摄标识不一致。") }
        guard manifest.capturedAt == value.capturedAt, manifest.saveToPhotos == value.saveToPhotos else {
            throw message("拍摄记录与原片不一致。")
        }
        return try commitUnlocked(&manifest, transaction: transaction, root: root, photos: photos, checkpoint: checkpoint)
    }

    /// Run once while opening the library, before publishing any autosave
    /// snapshot.
    ///
    /// An unconfirmed capture is deleted rather than offered for later review.
    /// It belongs to the review screen that produced it, and that screen cannot
    /// outlive the process: closing the camera or the app is an explicit
    /// discard. A capture the user confirmed is still completed here, because
    /// that save was approved; a committed capture is never re-added after a
    /// user deletion.
    static func recover(root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        guard try kind(root) != .missing else { return }
        let root = try prepareRoot(root)
        cleanStrayPendingFiles(root: root)
        retireRejectedArchive(root: root)
        for transaction in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(parentName), includingPropertiesForKeys: nil) {
            do {
                let id = try transactionID(transaction)
                try directory(transaction)
                let manifestURL = transaction.appendingPathComponent(manifestName)
                if try kind(manifestURL) == .missing {
                    // Only atomic-write leftovers can precede the intent journal.
                    try cleanPendingFiles(transaction)
                    if try FileManager.default.contentsOfDirectory(atPath: transaction.path).isEmpty {
                        guard Darwin.rmdir(transaction.path) == 0 else { throw failure("无法清理空拍摄记录") }
                        try syncDirectory(transaction.deletingLastPathComponent())
                        continue
                    }
                    throw message("拍摄记录日志缺失，原片已保留，未修改图库。")
                }
                var manifest = try readManifest(transaction, id: id)
                if manifest.effectiveReviewDisposition == .discarded {
                    // A prior rename may have succeeded before directory sync
                    // failed. Reassert the marker durably before any unlink.
                    try writeManifest(manifest, transaction: transaction)
                    try cleanCommittedPayload(transaction, manifest: manifest)
                    continue
                }
                if manifest.effectiveReviewDisposition == .awaitingConfirmation {
                    // No shooting recovery: an original the user never confirmed
                    // does not survive the screen that took it. The durable
                    // tombstone still blocks a late camera callback for this ID.
                    try discardReviewUnlocked(&manifest, transaction: transaction, checkpoint: nil)
                    print("FilmSim capture: discarded unconfirmed original \(id.uuidString)")
                    continue
                }
                if manifest.photoSaveStatus == .submitting {
                    manifest.photoSaveStatus = .unknown
                    manifest.photoSaveMessage = "上次保存被中断，系统相册结果未知。请先检查相册，再决定是否重新保存。"
                    try writeManifest(manifest, transaction: transaction)
                }
                if manifest.phase == .committed {
                    try recoverCommitted(&manifest, transaction: transaction, root: root)
                    continue
                }
                let original = originalURL(transaction, manifest: manifest)
                if try kind(original) == .missing {
                    // A shutter that produced no result leaves nothing to save.
                    // Remove the empty intent instead of keeping a journal that
                    // no surface can ever show.
                    if manifest.phase == .intent, manifest.photo == nil {
                        try discardIncompleteIntentUnlocked(transaction)
                    }
                    continue
                }
                if manifest.originalDigest == nil { manifest.originalDigest = try fileDigest(original) }
                _ = try commitUnlocked(&manifest, transaction: transaction, root: root,
                                       photos: readPhotos(root), checkpoint: nil)
            } catch {
                // A broken camera result must not make ordinary photos unloadable
                // or let an empty in-memory snapshot overwrite their metadata.
                print("FilmSim capture: original retained: \(error.localizedDescription)")
            }
        }
    }

    /// Explicit acknowledgement of a shutter attempt that never published an
    /// original. Never removes a photo, staged source or a recoverable commit.
    static func discardIncompleteIntent(id: UUID, root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root)
        let manifest = try readManifest(transaction, id: id)
        guard manifest.phase == .intent, manifest.photo == nil, manifest.originalDigest == nil,
              try kind(originalURL(transaction, manifest: manifest)) == .missing else {
            throw message("这条拍摄记录已有原片或入库结果，不能按未完成拍摄清理。")
        }
        if manifest.effectiveReviewDisposition == .awaitingConfirmation {
            var discarded = manifest
            try discardReviewUnlocked(&discarded, transaction: transaction, checkpoint: nil)
            return
        }
        try discardIncompleteIntentUnlocked(transaction)
    }

    /// Remove an intent that owns no original. readManifest has already
    /// rejected foreign names, directories and symlinks, so only our
    /// atomic-write leftovers and this journal are removed.
    private static func discardIncompleteIntentUnlocked(_ transaction: URL) throws {
        try cleanPendingFiles(transaction)
        let journal = transaction.appendingPathComponent(manifestName)
        guard try kind(journal) == .file, Darwin.unlink(journal.path) == 0 else { throw failure("无法清理未完成的拍摄记录") }
        try syncDirectory(transaction)
        guard Darwin.rmdir(transaction.path) == 0 else { throw failure("无法清理空拍摄目录") }
        try syncDirectory(transaction.deletingLastPathComponent())
    }

    /// Finalize a journal whose photo already reached library.json but whose
    /// committed marker did not (post-publication sync failure). Idempotent and
    /// safe to call after every successful capture commit.
    static func reconcileCommitted(root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        guard try kind(root) != .missing else { return }
        let root = try prepareRoot(root)
        guard try kind(root.appendingPathComponent("library.json")) == .file else { return }
        guard let photos = try? readPhotos(root) else { return }
        let ids = Set(photos.map(\.id))
        guard let entries = try? transactions(root: root) else { return }
        for transaction in entries {
            guard let id = try? transactionID(transaction),
                  var manifest = try? readManifest(transaction, id: id),
                  manifest.phase == .prepared, manifest.photo != nil, ids.contains(id) else { continue }
            manifest.phase = .committed
            do {
                try writeManifest(manifest, transaction: transaction)
                try cleanCommittedPayload(transaction, manifest: manifest)
            } catch {
                print("FilmSim capture reconcile: \(error.localizedDescription)")
            }
        }
    }

    /// A returned photo may still have a prepared recovery journal after a
    /// post-publication sync failure. Finalize that marker durably *before*
    /// deletion, so recovery cannot mistake the intentional deletion for an
    /// interrupted import. Call after awaiting all original-file read leases.
    static func prepareForDeletion(ids: Set<UUID>, photos: [MobilePhoto], root: URL = MobileLibrary.folder,
                                   checkpoint: ((Checkpoint) throws -> Void)? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        for photo in photos where ids.contains(photo.id) {
            let transaction = root.appendingPathComponent(parentName).appendingPathComponent(photo.id.uuidString)
            if try kind(transaction) == .missing { continue } // Imported, not captured in FilmSim.
            try directory(transaction)
            var manifest = try readManifest(transaction, id: photo.id)
            guard let captured = manifest.photo else { throw message("拍摄原片尚未完成入库，未开始删除。") }
            let format = manifest.effectiveSourceFormat
            try validatePhoto(captured, id: photo.id, format: format)
            try validatePhoto(photo, id: photo.id, format: format)
            guard captured.relativeSource == photo.relativeSource else { throw message("拍摄标识不一致，未开始删除。") }
            manifest.phase = .committed
            try checkpoint?(.beforeCommitJournal)
            try writeManifest(manifest, transaction: transaction, afterPublication: { try checkpoint?(.commitJournalPublished) })
        }
    }

    static func allPhotoSaves(root: URL = MobileLibrary.folder) throws -> [MobileCapturePhotoSave] {
        lock.lock(); defer { lock.unlock() }
        guard try kind(root) != .missing else { return [] }
        let root = try prepareRoot(root)
        let photos = try readPhotos(root)
        let ids = Set(photos.map(\.id))
        return try transactions(root: root).compactMap { directory in
            guard try kind(directory.appendingPathComponent(manifestName)) != .missing else { return nil }
            guard let manifest = try? readManifest(directory, id: transactionID(directory)) else { return nil }
            guard manifest.effectiveReviewDisposition == .authorized,
                  manifest.phase == .committed, ids.contains(manifest.id), let photo = manifest.photo else { return nil }
            guard try kind(root.appendingPathComponent(photo.relativeSource)) == .file else { return nil }
            return MobileCapturePhotoSave(id: manifest.id, status: manifest.photoSaveStatus,
                message: manifest.photoSaveMessage, assetLocalIdentifier: manifest.assetLocalIdentifier,
                filename: photo.filename, sourceURL: root.appendingPathComponent(photo.relativeSource))
        }
    }

    static func pendingPhotoSaves(root: URL = MobileLibrary.folder) throws -> [MobileCapturePhotoSave] {
        try allPhotoSaves(root: root).filter { $0.status == .pending }
    }

    /// Persist ambiguity *before* submission. A crash in the native transaction
    /// cannot be distinguished from a completed save using add-only access.
    static func beginPhotoSave(id: UUID, allowUnknownRetry: Bool = false,
                               root: URL = MobileLibrary.folder) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root)
        var manifest = try readManifest(transaction, id: id)
        guard manifest.effectiveReviewDisposition == .authorized, manifest.phase == .committed, let photo = manifest.photo,
              try readPhotos(root).contains(where: { $0.id == id && $0.relativeSource == photo.relativeSource }) else {
            throw message("拍摄原片尚未入库或已经删除，无法保存到系统相册。")
        }
        guard manifest.photoSaveStatus == .notRequested || manifest.photoSaveStatus == .pending || manifest.photoSaveStatus == .failed ||
                (manifest.photoSaveStatus == .unknown && allowUnknownRetry) else {
            throw message(manifest.photoSaveStatus == .unknown ? "上次相册保存结果未知，请检查相册后明确选择重试。" : "这张原片已经保存或正在保存，未重复添加。")
        }
        let source = root.appendingPathComponent(photo.relativeSource)
        guard try kind(source) == .file, try fileDigest(source) == manifest.originalDigest else {
            throw message("拍摄原片缺失或内容已改变，未提交到系统相册。")
        }
        manifest.photoSaveStatus = .submitting; manifest.photoSaveMessage = nil
        try writeManifest(manifest, transaction: transaction)
        return source
    }

    static func finishPhotoSave(id: UUID, receipt: MobilePhotoLibrarySaveReceipt,
                                root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root)
        var manifest = try readManifest(transaction, id: id)
        guard manifest.phase == .committed, let photo = manifest.photo,
              receipt.sourceURL.standardizedFileURL == root.appendingPathComponent(photo.relativeSource).standardizedFileURL,
              manifest.photoSaveStatus == .submitting || manifest.photoSaveStatus == .saved else {
            throw message("相册保存回执与拍摄原片不一致。")
        }
        if manifest.photoSaveStatus == .saved { return }
        manifest.photoSaveStatus = .saved; manifest.assetLocalIdentifier = receipt.assetLocalIdentifier
        manifest.photoSaveMessage = nil
        try writeManifest(manifest, transaction: transaction)
    }

    static func failPhotoSave(id: UUID, message detail: String, root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root)
        var manifest = try readManifest(transaction, id: id)
        guard manifest.photoSaveStatus == .notRequested || manifest.photoSaveStatus == .pending || manifest.photoSaveStatus == .submitting || manifest.photoSaveStatus == .failed else {
            throw message("相册保存状态已经变化，未覆盖已完成的回执。")
        }
        manifest.photoSaveStatus = .failed; manifest.photoSaveMessage = detail
        try writeManifest(manifest, transaction: transaction)
    }

    static func markPhotoSaveUnknown(id: UUID, root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try prepareRoot(root)
        let transaction = try transaction(id, root: root)
        var manifest = try readManifest(transaction, id: id)
        // A successful, durably recorded receipt must never become retryable.
        if manifest.photoSaveStatus == .saved { return }
        guard manifest.phase == .committed, manifest.photoSaveStatus == .submitting || manifest.photoSaveStatus == .unknown else {
            throw message("这张原片没有未确认的相册保存。")
        }
        manifest.photoSaveStatus = .unknown
        manifest.photoSaveMessage = "相册保存结果无法确认。请先检查系统相册，再决定是否重新保存。"
        try writeManifest(manifest, transaction: transaction)
    }

    private static func matchingManifest(_ value: MobileStagedCapture, transaction: URL) throws -> Manifest {
        let manifest = try readManifest(transaction, id: value.id)
        let expected = originalURL(transaction, manifest: manifest).standardizedFileURL
        guard value.fileURL.standardizedFileURL == expected else { throw message("拍摄原片路径与拍摄标识不一致。") }
        guard manifest.capturedAt == value.capturedAt, manifest.saveToPhotos == value.saveToPhotos else {
            throw message("拍摄记录与原片不一致。")
        }
        return manifest
    }

    private static func confirmReviewUnlocked(_ manifest: inout Manifest, transaction: URL,
                                              checkpoint: ((Checkpoint) throws -> Void)?) throws -> MobileStagedCapture {
        guard manifest.effectiveReviewDisposition != .discarded else { throw message("这张原片已被丢弃，无法保存。") }
        // A retry after the library handoff may find its inbox already cleaned.
        if manifest.phase == .committed { return staged(manifest, transaction: transaction) }
        let original = originalURL(transaction, manifest: manifest)
        guard try kind(original) == .file else { throw message("尚未收到完整原片，无法确认保存。") }
        let hash = try fileDigest(original)
        guard manifest.originalDigest == nil || manifest.originalDigest == hash else { throw message("待确认原片校验失败，文件已保留。") }
        if manifest.effectiveReviewDisposition == .authorized {
            try writeManifest(manifest, transaction: transaction)
            return staged(manifest, transaction: transaction)
        }
        guard manifest.phase == .intent || manifest.phase == .staged, manifest.photo == nil else {
            throw message("这张原片已开始入库，无法更改确认状态。")
        }
        manifest.originalDigest = hash
        manifest.phase = .staged
        manifest.reviewDisposition = .authorized
        try writeManifest(manifest, transaction: transaction)
        try checkpoint?(.reviewAuthorized)
        return staged(manifest, transaction: transaction)
    }

    private static func discardReviewUnlocked(_ manifest: inout Manifest, transaction: URL,
                                              checkpoint: ((Checkpoint) throws -> Void)?) throws {
        guard manifest.effectiveReviewDisposition != .authorized,
              manifest.phase == .intent || manifest.phase == .staged, manifest.photo == nil else {
            throw message("这张原片已经确认保存，不能通过重拍丢弃；请在图库管理已保存照片。")
        }
        if manifest.effectiveReviewDisposition != .discarded {
            manifest.reviewDisposition = .discarded
            manifest.photoSaveStatus = .notRequested
            manifest.photoSaveMessage = nil
        }
        // Also sync an existing tombstone: a prior call may have failed after
        // publishing its rename but before syncing the directory.
        try writeManifest(manifest, transaction: transaction)
        try checkpoint?(.reviewDiscarded)
        try cleanCommittedPayload(transaction, manifest: manifest)
    }

    private static func commitUnlocked(_ manifest: inout Manifest, transaction: URL, root: URL,
                                       photos: [MobilePhoto], checkpoint: ((Checkpoint) throws -> Void)?) throws -> MobilePhoto {
        guard manifest.effectiveReviewDisposition == .authorized else { throw message("请先确认保存这张原片，未修改图库或系统相册。") }
        let id = manifest.id, source = originalURL(transaction, manifest: manifest)
        if manifest.phase == .committed {
            guard let existing = photos.first(where: { $0.id == id }) else {
                throw message("这张拍摄原片已从 FilmSim 删除，未重复恢复。")
            }
            try validatePhoto(existing, id: id, format: manifest.effectiveSourceFormat)
            return existing
        }
        guard try kind(source) == .file, let hash = manifest.originalDigest, try fileDigest(source) == hash else {
            throw message("拍摄原片尚未完整保存或校验失败，已保留恢复记录。")
        }
        try checkpoint?(.staged)
        if manifest.photo == nil {
            let format = manifest.effectiveSourceFormat
            let dimensions: (width: Int, height: Int)
            switch format {
            case .raw:
                guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let identifier = CGImageSourceGetType(imageSource),
                      (identifier as String) == "com.adobe.raw-image",
                      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                      properties[kCGImagePropertyDNGDictionary] != nil,
                      let raw = CIRAWFilter(imageURL: source) else {
                    throw message("系统无法读取拍摄的 DNG 原片，文件已保留等待恢复。")
                }
                let size = raw.nativeSize
                guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
                      size.width <= 65535, size.height <= 65535 else { throw message("拍摄原片尺寸无效，文件已保留。") }
                let swap = raw.orientation.rawValue >= 5 && raw.orientation.rawValue <= 8
                dimensions = swap ? (Int(size.height), Int(size.width)) : (Int(size.width), Int(size.height))
            case .jpeg:
                guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let identifier = CGImageSourceGetType(imageSource),
                      identifier as String == "public.jpeg" || (UTType(identifier as String)?.conforms(to: .jpeg) ?? false),
                      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                      width.intValue > 0, height.intValue > 0 else {
                    throw message("系统无法读取拍摄的 JPEG 原片，文件已保留等待恢复。")
                }
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let swap = orientation >= 5 && orientation <= 8
                dimensions = swap ? (height.intValue, width.intValue) : (width.intValue, height.intValue)
            }
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let stem = "FilmSim_\(formatter.string(from: manifest.capturedAt))_\(id.uuidString.prefix(8))"
            manifest.photo = MobilePhoto(id: id, filename: "\(stem).\(format.fileExtension)",
                relativeSource: "Originals/\(id.uuidString).\(format.fileExtension)",
                width: dimensions.width, height: dimensions.height, isRAW: format.isRAW,
                edit: MobileCameraCaptureFraming.initialEdit(framingZoomFactor: manifest.metadata.framingZoomFactor),
                capturedAt: manifest.capturedAt,
                captureMetadata: manifest.metadata)
        }
        guard let photo = manifest.photo else { throw message("拍摄入库记录无效。") }
        try validatePhoto(photo, id: id, format: manifest.effectiveSourceFormat)
        manifest.phase = .prepared
        try writeManifest(manifest, transaction: transaction)
        let destination = root.appendingPathComponent(photo.relativeSource)
        if try kind(destination) == .missing {
            // The camera preflight covered the inbox copy; the published copy is a
            // second full-size write and needs its own headroom.
            let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
            let copyBytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            if copyBytes > 0 { try checkDisk(root: root, byteCount: copyBytes) }
            try copyOriginal(source, to: destination)
        }
        guard try fileDigest(destination) == hash else { throw message("入库位置存在不同原片，未覆盖文件。") }
        try checkpoint?(.originalPublished)
        let thumbnail = root.appendingPathComponent("Thumbnails/\(id.uuidString).jpg")
        do {
            if try kind(thumbnail) == .missing {
                try atomicWrite(makeThumbnail(source, framingZoomFactor: manifest.metadata.framingZoomFactor),
                                to: thumbnail, replace: false)
            }
            guard let thumbnailSource = CGImageSourceCreateWithURL(thumbnail as CFURL, nil),
                  CGImageSourceCreateImageAtIndex(thumbnailSource, 0, nil) != nil else {
                throw message("拍摄缩略图无效，原片已保留。")
            }
        } catch {
            // A derived 480 px cache must never block the durable library commit.
            // The grid falls back to the edited-thumbnail renderer, which decodes
            // and caches its own derivative on the first visible request.
            print("FilmSim capture: thumbnail deferred: \(error.localizedDescription)")
            print("FilmSim capture: thumbnail deferred, the gallery regenerates it: \(error.localizedDescription)")
        }
        try checkpoint?(.thumbnailPublished)
        // Prevent a stale owner snapshot from erasing an unrelated import or
        // resurrecting a deletion when the capture is retried.
        let stored = try readPhotos(root)
        guard Set(stored.map(\.id)).subtracting([id]) == Set(photos.map(\.id)).subtracting([id]) else {
            throw message("图库在拍摄保存期间发生变化，请重新打开 App 恢复原片。")
        }
        try checkpoint?(.beforeMetadataCommit)
        var result = photos
        let committedPhoto: MobilePhoto
        if let existing = photos.first(where: { $0.id == id }) ?? stored.first(where: { $0.id == id }) {
            try validatePhoto(existing, id: id, format: manifest.effectiveSourceFormat)
            // A recovered/returned record is already added. Preserve its date
            // (including legacy nil) and all current edits on every retry.
            committedPhoto = existing
        } else {
            var newlyAdded = photo
            newlyAdded.addedAt = Date()
            committedPhoto = newlyAdded
        }
        if let index = result.firstIndex(where: { $0.id == id }) { result[index] = committedPhoto }
        else { result.append(committedPhoto) }
        let intendedMetadata = try JSONEncoder().encode(result)
        let metadataURL = root.appendingPathComponent("library.json")
        do {
            try atomicWrite(intendedMetadata, to: metadataURL, afterPublication: { try checkpoint?(.metadataPublished) })
        } catch {
            // rename may have succeeded before directory fsync failed. Once the
            // exact intended snapshot is visible it is authoritative to the
            // caller; returning failure would let an old autosave erase it.
            // Keep the already-durable prepared journal and inbox until recovery.
            guard (try? kind(metadataURL)) == .file,
                  (try? Data(contentsOf: metadataURL)) == intendedMetadata else { throw error }
            print("FilmSim capture: metadata published; directory sync deferred: \(error.localizedDescription)")
            return committedPhoto
        }
        do {
            try checkpoint?(.metadataCommitted)
            manifest.photo = committedPhoto
            manifest.phase = .committed
            try checkpoint?(.beforeCommitJournal)
            try writeManifest(manifest, transaction: transaction, afterPublication: { try checkpoint?(.commitJournalPublished) })
        } catch {
            // The photo is already committed. A failed marker write/sync is a
            // recoverable bookkeeping failure, not a reason to reject the
            // camera handoff. In particular, do not clean its retained inbox.
            print("FilmSim capture: metadata committed; journal sync deferred: \(error.localizedDescription)")
            return committedPhoto
        }
        // The journal remains as a small save receipt, never a second original.
        try? cleanCommittedPayload(transaction, manifest: manifest)
        return committedPhoto
    }

    private static func staged(_ manifest: Manifest, transaction: URL) -> MobileStagedCapture {
        MobileStagedCapture(id: manifest.id, fileURL: originalURL(transaction, manifest: manifest),
                            capturedAt: manifest.capturedAt, metadata: manifest.metadata, saveToPhotos: manifest.saveToPhotos,
                            reviewDisposition: manifest.effectiveReviewDisposition)
    }
    private static func recoverCommitted(_ manifest: inout Manifest, transaction: URL, root: URL) throws {
        let inbox = originalURL(transaction, manifest: manifest)
        if try kind(inbox) == .file {
            // A committed journal normally retains only a duplicate of the
            // published original. When the whole index is missing, absence is not
            // evidence of an intentional deletion: keep the verified inbox copy
            // for the index-rebuild path instead of unlinking the last copy.
            guard try kind(root.appendingPathComponent("library.json")) == .file else {
                throw message("图库索引缺失，已保留拍摄原片等待恢复。")
            }
            if let photo = try readPhotos(root).first(where: { $0.id == manifest.id }) {
                try validatePhoto(photo, id: manifest.id, format: manifest.effectiveSourceFormat)
                let destination = root.appendingPathComponent(photo.relativeSource)
                guard try fileDigest(inbox) == manifest.originalDigest else { throw message("恢复原片校验失败，文件已保留。") }
                if try kind(destination) == .missing { try copyOriginal(inbox, to: destination) }
                guard try fileDigest(destination) == manifest.originalDigest else {
                    throw message("已入库原片与恢复副本不一致，两份文件均已保留。")
                }
            }
        }
        // Existing metadata with a missing original consumed the verified retained
        // copy above; no metadata with an intact index means an intentional
        // committed deletion, so the duplicate inbox copy is retired.
        try cleanCommittedPayload(transaction, manifest: manifest)
    }
    private static func validatePhoto(_ photo: MobilePhoto, id: UUID,
                                      format: MobileCaptureSourceFormat = .raw) throws {
        guard photo.id == id,
              photo.relativeSource == "Originals/\(id.uuidString).\(format.fileExtension)",
              photo.isRAW == format.isRAW,
              photo.width > 0, photo.height > 0 else {
            throw message("拍摄路径与照片标识不一致，未修改图库。")
        }
    }
    private static func readPhotos(_ root: URL) throws -> [MobilePhoto] {
        let url = root.appendingPathComponent("library.json")
        if try kind(url) == .missing { return [] }
        guard try kind(url) == .file else { throw message("图库记录不是普通文件。") }
        let result = try JSONDecoder().decode([MobilePhoto].self, from: Data(contentsOf: url))
        guard Set(result.map(\.id)).count == result.count else { throw message("图库含重复照片标识。") }
        return result
    }
    private static func prepareRoot(_ value: URL) throws -> URL {
        guard value.isFileURL else { throw message("拍摄必须保存到 App 本地图库。") }
        let root = value.standardizedFileURL
        if try kind(root) == .missing { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        try directory(root)
        for name in ["Originals", "Thumbnails", parentName] { try directory(root.appendingPathComponent(name), create: true) }
        return root
    }
    private static func transaction(_ id: UUID, root: URL, create: Bool = false) throws -> URL {
        let result = root.appendingPathComponent(parentName).appendingPathComponent(id.uuidString)
        try directory(result, create: create)
        return result
    }
    private static func transactions(root: URL) throws -> [URL] {
        let parent = root.appendingPathComponent(parentName)
        try directory(parent)
        let values = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for value in values { _ = try transactionID(value); try directory(value) }
        return values
    }
    private static func transactionID(_ url: URL) throws -> UUID {
        guard let id = UUID(uuidString: url.lastPathComponent), url.lastPathComponent == id.uuidString else {
            throw message("拍摄记录目录含未知文件，已保留等待处理。")
        }
        return id
    }
    private static func readManifest(_ transaction: URL, id: UUID) throws -> Manifest {
        try directory(transaction)
        let url = transaction.appendingPathComponent(manifestName)
        guard try kind(url) == .file else { throw message("拍摄记录日志缺失或不是普通文件。") }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        guard manifest.version == 1, manifest.id == id,
              manifest.capturedAt.timeIntervalSinceReferenceDate.isFinite,
              manifest.originalDigest == nil || manifest.originalDigest?.count == 64 else {
            throw message("拍摄记录日志无效，原片已保留。")
        }
        if let photo = manifest.photo { try validatePhoto(photo, id: id, format: manifest.effectiveSourceFormat) }
        if manifest.effectiveReviewDisposition != .authorized {
            guard manifest.phase == .intent || manifest.phase == .staged, manifest.photo == nil else {
                throw message("待确认拍摄记录包含不一致的入库状态，原片已保留。")
            }
        }
        let expectedOriginal = originalName(for: manifest)
        for name in try FileManager.default.contentsOfDirectory(atPath: transaction.path) {
            guard [manifestName, expectedOriginal].contains(name) || isPending(name) else {
                throw message("拍摄记录含未知文件，原片已保留。")
            }
            guard try kind(transaction.appendingPathComponent(name)) == .file else { throw message("拍摄文件类型异常。") }
        }
        return manifest
    }
    private static func writeManifest(_ manifest: Manifest, transaction: URL, afterPublication: (() throws -> Void)? = nil) throws {
        try atomicWrite(JSONEncoder().encode(manifest), to: transaction.appendingPathComponent(manifestName), afterPublication: afterPublication)
    }
    private static func makeThumbnail(_ source: URL, framingZoomFactor: Double?) throws -> Data {
        let factor = MobileCameraCaptureFraming.zoomFactor(framingZoomFactor)
        let maxPixelSize = Int(min(1920, 480 * factor))
        guard var image = captureThumbnail(source, maxPixelSize: maxPixelSize) else {
            throw message("无法生成拍摄缩略图，原片已保留。")
        }
        if factor > 1 {
            let selection = MobileCameraCaptureFraming.normalizedCrop(framingZoomFactor: factor)
            let pixels = CGRect(x: selection.minX * Double(image.width), y: selection.minY * Double(image.height),
                width: selection.width * Double(image.width), height: selection.height * Double(image.height)).integral
            guard let framed = image.cropping(to: pixels) else { throw message("无法生成取景缩略图，完整原片已保留。") }
            image = framed
        }
        if max(image.width, image.height) > 480 {
            let scale = 480 / Double(max(image.width, image.height))
            let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw message("无法缩放拍摄缩略图。") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { throw message("无法完成拍摄缩略图缩放。") }
            image = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw message("无法创建拍摄缩略图。")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82,
            kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw message("无法完成拍摄缩略图。") }
        return data as Data
    }
    /// Prefer ImageIO's embedded preview, bounded by `maxPixelSize`. Only when
    /// that is unavailable, decode through CIRAWFilter with a scale factor so the
    /// fallback stays limited instead of materialising a full-resolution RAW.
    private static func captureThumbnail(_ url: URL, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true]
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        let size = filter.nativeSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maxPixelSize) / max(size.width, size.height))
        filter.scaleFactor = Float(scale)
        guard let output = filter.outputImage else { return nil }
        return thumbnailContext.createCGImage(output, from: output.extent.integral)
    }

    private static let thumbnailContext = CIContext(options: [.cacheIntermediates: false])

    private static func copyOriginal(_ source: URL, to destination: URL) throws {
        guard try kind(source) == .file, try kind(destination) == .missing else { throw message("原片路径异常，未覆盖文件。") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".capture.pending-\(UUID().uuidString)")
        let input = Darwin.open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard input >= 0 else { throw failure("无法读取拍摄原片") }
        defer { Darwin.close(input) }
        let output = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard output >= 0 else { throw failure("无法创建拍摄原片副本") }
        defer { Darwin.close(output); _ = Darwin.unlink(temporary.path) }
        var buffer = [UInt8](repeating: 0, count: 64*1024)
        while true {
            let count = Darwin.read(input, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw failure("无法复制拍摄原片") }
            if count == 0 { break }
            try buffer.withUnsafeBytes { try writeAll(output, bytes: $0.baseAddress!, count: count) }
        }
        try sync(output)
        guard temporary.path.withCString({ from in destination.path.withCString { Darwin.renamex_np(from, $0, UInt32(RENAME_EXCL)) } }) == 0 else {
            throw failure("无法发布拍摄原片副本")
        }
        try syncDirectory(destination.deletingLastPathComponent())
    }
    private static func atomicWrite(_ data: Data, to destination: URL, replace: Bool = true,
                                    afterPublication: (() throws -> Void)? = nil) throws {
        try directory(destination.deletingLastPathComponent())
        let type = try kind(destination)
        guard type == .missing || (replace && type == .file) else { throw message("拍摄写入目标异常，未覆盖文件。") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".capture.pending-\(UUID().uuidString)")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw failure("无法创建拍摄临时文件") }
        defer { Darwin.close(descriptor); _ = Darwin.unlink(temporary.path) }
        try data.withUnsafeBytes { if let pointer = $0.baseAddress { try writeAll(descriptor, bytes: pointer, count: $0.count) } }
        try sync(descriptor)
        _ = try kind(destination) // Reject a replaced symlink before publication.
        let result = replace ? Darwin.rename(temporary.path, destination.path) :
            temporary.path.withCString { from in destination.path.withCString { Darwin.renamex_np(from, $0, UInt32(RENAME_EXCL)) } }
        guard result == 0 else { throw failure("无法提交拍摄文件") }
        try afterPublication?()
        try syncDirectory(destination.deletingLastPathComponent())
    }
    private static func writeAll(_ descriptor: Int32, bytes: UnsafeRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let value = Darwin.write(descriptor, bytes.advanced(by: offset), count-offset)
            if value < 0, errno == EINTR { continue }
            guard value > 0 else { throw failure("拍摄文件写入失败") }
            offset += value
        }
    }
    private static func fileDigest(_ url: URL) throws -> String {
        guard try kind(url) == .file else { throw message("拍摄原片不是普通文件。") }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure("无法校验拍摄原片") }
        defer { Darwin.close(descriptor) }
        var hasher = SHA256(), buffer = [UInt8](repeating: 0, count: 64*1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw failure("拍摄原片校验失败") }
            if count == 0 { break }
            hasher.update(data: buffer.withUnsafeBytes { Data($0.prefix(count)) })
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func directory(_ url: URL, create: Bool = false) throws {
        if try kind(url) == .missing, create {
            guard Darwin.mkdir(url.path, S_IRWXU) == 0 else { throw failure("无法创建拍摄目录") }
            try syncDirectory(url.deletingLastPathComponent())
        }
        guard try kind(url) == .directory else { throw message("拍摄目录无效或为符号链接。") }
    }
    private static func kind(_ url: URL) throws -> Kind {
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            if errno == ENOENT { return .missing }
            throw failure("无法检查拍摄文件")
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: throw message("拍摄路径含符号链接或非普通文件，已停止操作。")
        }
    }
    private static func sync(_ descriptor: Int32) throws {
        while Darwin.fsync(descriptor) != 0 { if errno != EINTR { throw failure("拍摄文件同步失败") } }
    }
    private static func syncDirectory(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure("无法同步拍摄目录") }
        defer { Darwin.close(descriptor) }
        try sync(descriptor)
    }
    /// Atomic-write leftovers created outside a transaction (originals, capture
    /// thumbnails) survive a crash and are never referenced.
    /// Recovery removes them before they accumulate into a disk-full camera.
    private static func cleanStrayPendingFiles(root: URL) {
        for name in ["Originals", "Thumbnails"] {
            let directory = root.appendingPathComponent(name)
            guard (try? kind(directory)) == .directory,
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { continue }
            var removed = false
            for entry in entries where isPending(entry) {
                let url = directory.appendingPathComponent(entry)
                guard (try? kind(url)) == .file, Darwin.unlink(url.path) == 0 else { continue }
                removed = true
            }
            if removed { try? syncDirectory(directory) }
        }
    }

    /// The rejected-attempt archive was only ever readable in the removed
    /// shooting-recovery sheet, so an upgraded install retires it. A failure
    /// must never stop the library from opening; whatever remains is retried on
    /// the next launch.
    private static func retireRejectedArchive(root: URL) {
        let archive = root.appendingPathComponent("RejectedCaptureAttempts")
        guard (try? kind(archive)) == .directory,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: archive.path) else { return }
        var removedAll = true
        for entry in entries {
            let url = archive.appendingPathComponent(entry)
            guard (try? kind(url)) == .file, Darwin.unlink(url.path) == 0 else { removedAll = false; continue }
        }
        guard removedAll, entries.isEmpty || (try? syncDirectory(archive)) != nil else {
            print("FilmSim capture: retired rejected archive kept for a later cleanup")
            return
        }
        guard Darwin.rmdir(archive.path) == 0 else {
            print("FilmSim capture: retired rejected archive directory kept for a later cleanup")
            return
        }
        try? syncDirectory(root)
    }

    private static func cleanPendingFiles(_ transaction: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: transaction.path) where isPending(name) {
            let url = transaction.appendingPathComponent(name)
            guard try kind(url) == .file, Darwin.unlink(url.path) == 0 else { throw failure("无法清理拍摄临时文件") }
        }
        try syncDirectory(transaction)
    }
    private static func cleanCommittedPayload(_ transaction: URL, manifest: Manifest) throws {
        let original = originalURL(transaction, manifest: manifest)
        if try kind(original) != .missing {
            guard try kind(original) == .file, Darwin.unlink(original.path) == 0 else { throw failure("无法清理已入库拍摄原片副本") }
        }
        try cleanPendingFiles(transaction)
    }
    private static func isPending(_ name: String) -> Bool {
        let prefix = ".capture.pending-"
        return name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }
    private static func checkDisk(root: URL, byteCount: Int64) throws {
        guard byteCount >= 0, byteCount <= (Int64.max - 16*1024*1024)/2 else { throw message("拍摄空间预算无效。") }
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: root.path)
        // Some macOS hosts return 0 for this optional volume capability even
        // while filesystem free space is positive. Fall back to the actual
        // filesystem count; a full filesystem still reports 0 and is refused.
        let important = values?.volumeAvailableCapacityForImportantUsage
        let capacity = important.flatMap { $0 > 0 ? $0 : nil } ?? (attributes[.systemFreeSize] as? NSNumber)?.int64Value
        if let free = capacity, free < byteCount*2 + 16*1024*1024 {
            throw message("可用空间不足，无法安全保存原片，请释放空间后重试。")
        }
    }
    private static func message(_ text: String) -> MobileCaptureStoreError { .message(text) }
    private static func failure(_ action: String) -> MobileCaptureStoreError {
        let code = errno
        return message("\(action)：\(String(cString: strerror(code)))（\(code)）。")
    }
}
