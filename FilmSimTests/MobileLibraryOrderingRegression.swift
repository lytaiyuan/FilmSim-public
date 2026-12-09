// Isolated production persistence and real-DNG camera-commit ordering gate.
// python3 'Tools/check-library-order.py' /path/to/fixture.dng
#if LIBRARY_ORDERING_REGRESSION
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Darwin

private struct OrderingFailure: Error { let message: String }
private enum OrderingInjectedFailure: Error { case beforeCommit, afterPublication }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw OrderingFailure(message: message) }
}
private func ids(_ photos: [MobilePhoto]) -> [UUID] { photos.map(\.id) }
private func row(_ name: String, addedAt: Date?, capturedAt: Date?) -> MobilePhoto {
    let id = UUID()
    return MobilePhoto(id: id, filename: name, relativeSource: "Originals/\(id.uuidString).jpg", width: 4, height: 3,
                       isRAW: false, capturedAt: capturedAt, addedAt: addedAt)
}
private func jpeg(_ url: URL, exifDate: String) throws {
    let bytes = Data((0..<36).map { UInt8(($0*7)%256) })
    let provider = CGDataProvider(data: bytes as CFData)!
    let image = CGImage(width: 4, height: 3, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 12,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, image, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: exifDate]] as CFDictionary)
    try require(CGImageDestinationFinalize(writer), "Could not create isolated JPEG fixture")
}
private func fileHash(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
    var digest = SHA256()
    while let block = try file.read(upToCount: 64*1024), !block.isEmpty { digest.update(data: block) }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
}

@main private enum MobileLibraryOrderingRegression {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw OrderingFailure(message: "A real DNG fixture is required") }
            try run(dng: URL(fileURLWithPath: CommandLine.arguments[1]))
            print("PASS library order: actual addedAt import/persistence, EXIF-independent display, equal/nil ties, legacy order, stable first camera commit and recovery")
        } catch {
            print("FAIL library order:", (error as? OrderingFailure)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    static func run(dng: URL) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("FilmSimLibraryOrdering-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
        let first = row("first", addedAt: early, capturedAt: Date(timeIntervalSince1970: 9_000))
        let second = row("second", addedAt: late, capturedAt: Date(timeIntervalSince1970: 1))
        let backing = [first, second]
        try require(ids(MobileLibrary.newestAddedFirst(backing)) == [second.id, first.id], "Display order follows EXIF instead of addition time")
        try require(backing == [first, second], "Display sorting mutated the backing insertion order")
        let tie1 = row("tie1", addedAt: late, capturedAt: nil)
        let tie2 = row("tie2", addedAt: late, capturedAt: nil)
        try require(ids(MobileLibrary.newestAddedFirst([tie1, tie2])) == [tie2.id, tie1.id], "Equal addition timestamps lost newest-append tie order")
        let old1 = row("old1", addedAt: nil, capturedAt: late)
        let old2 = row("old2", addedAt: nil, capturedAt: early)
        try require(ids(MobileLibrary.newestAddedFirst([old1, old2])) == [old2.id, old1.id], "Missing dates lost legacy append chronology")
        try require(ids(MobileLibrary.newestAddedFirst([old1, first, old2, second])) == [second.id, first.id, old2.id, old1.id],
                    "Dated additions did not precede legacy records with deterministic fallback")

        let legacyRoot = base.appendingPathComponent("LegacyLibrary")
        try MobileLibrary.prepare(root: legacyRoot)
        // Old JSON has no addedAt key. Neither old original creation dates,
        // restored filesystem metadata nor EXIF can reconstruct app import time.
        let oldRows = [old1, old2]
        let rawJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(oldRows)) as! [[String: Any]]
        let noAddedAt = rawJSON.map { object -> [String: Any] in var result = object; result.removeValue(forKey: "addedAt"); return result }
        try JSONSerialization.data(withJSONObject: noAddedAt).write(to: legacyRoot.appendingPathComponent("library.json"))
        for (index, photo) in oldRows.enumerated() {
            let url = legacyRoot.appendingPathComponent(photo.relativeSource)
            try Data("legacy-original-\(index)".utf8).write(to: url)
            try FileManager.default.setAttributes([.creationDate: index == 0 ? late : early,
                                                   .modificationDate: index == 0 ? late : early], ofItemAtPath: url.path)
        }
        let loaded = try MobileLibrary.load(root: legacyRoot)
        try require(loaded == oldRows && loaded.allSatisfy { $0.addedAt == nil }, "Legacy load invented addition timestamps")
        try MobileLibrary.save(loaded, root: legacyRoot)
        let reloaded = try MobileLibrary.load(root: legacyRoot)
        try require(reloaded == oldRows && ids(MobileLibrary.newestAddedFirst(reloaded)) == [old2.id, old1.id],
                    "Legacy order changed after persistence or restart")

        let source = base.appendingPathComponent("source.jpg")
        try jpeg(source, exifDate: "2040:01:02 03:04:05")
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 946_684_800),
                                               .modificationDate: Date(timeIntervalSince1970: 631_152_000)], ofItemAtPath: source.path)
        let sourceHash = try fileHash(source), importedRoot = base.appendingPathComponent("ImportedLibrary")
        let before = Date()
        var imported = try MobileLibrary.importFile(source, root: importedRoot)
        let after = Date()
        try require(imported.addedAt.map { $0 >= before && $0 <= after } == true,
                    "Successful import did not record actual app addition time")
        try require(imported.capturedAt.map { $0 > after } == true, "Fixture did not retain contradictory future EXIF")
        try require(try fileHash(source) == sourceHash && fileHash(importedRoot.appendingPathComponent(imported.relativeSource)) == sourceHash,
                    "Import timestamping modified original image bytes")
        let addedAt = imported.addedAt
        imported.edit.postExposure = 0.75; imported.isFavorite = true
        try MobileLibrary.save([imported], root: importedRoot)
        let again = try MobileLibrary.load(root: importedRoot)
        try require(again == [imported] && again[0].addedAt == addedAt, "Editing/save/restart changed the original addition date")

        let captureRoot = base.appendingPathComponent("CaptureLibrary"), captureID = UUID()
        let capturedAt = Date(timeIntervalSince1970: 100)
        let staged = try MobileCaptureStore.stage(data: Data(contentsOf: dng), id: captureID, capturedAt: capturedAt,
            metadata: .init(mode: "manual"), saveToPhotos: false, root: captureRoot)
        do {
            _ = try MobileCaptureStore.commit(staged, photos: [], root: captureRoot) { checkpoint in
                if case .beforeMetadataCommit = checkpoint { throw OrderingInjectedFailure.beforeCommit }
            }
            throw OrderingFailure(message: "Pre-commit failure injection did not fire")
        } catch OrderingInjectedFailure.beforeCommit {}
        let manifestURL = captureRoot.appendingPathComponent(".CaptureTransactions/\(captureID.uuidString)/manifest.json")
        let prepared = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as! [String: Any]
        let preparedPhoto = prepared["photo"] as! [String: Any]
        try require(preparedPhoto["addedAt"] == nil, "An unpublished capture was dated before its first library commit")
        let commitBefore = Date()
        let capture = try MobileCaptureStore.commit(staged, photos: [], root: captureRoot) { checkpoint in
            if case .metadataPublished = checkpoint { throw OrderingInjectedFailure.afterPublication }
        }
        let commitAfter = Date()
        try require(capture.addedAt.map { $0 >= commitBefore && $0 <= commitAfter } == true && capture.capturedAt == capturedAt,
                    "First committed capture did not record addition time separately from shutter time")
        let later = try MobileLibrary.importFile(source, root: captureRoot)
        var editedCapture = capture; editedCapture.edit.postExposure = -0.5
        try MobileLibrary.save([editedCapture, later], root: captureRoot)
        let recovered = try MobileCaptureStore.commit(staged, photos: try MobileLibrary.load(root: captureRoot), root: captureRoot)
        try require(recovered.addedAt == capture.addedAt && recovered.edit == editedCapture.edit,
                    "Capture retry changed original addedAt or overwrote edits")
        try MobileCaptureStore.recover(root: captureRoot)
        let captureRows = try MobileLibrary.load(root: captureRoot)
        try require(captureRows.first?.addedAt == capture.addedAt &&
                    ids(MobileLibrary.newestAddedFirst(captureRows)) == [later.id, capture.id],
                    "Recovered capture jumped above a later import after restart")
        let repeated = try MobileCaptureStore.commit(staged, photos: captureRows, root: captureRoot)
        try require(repeated.addedAt == capture.addedAt, "Repeated camera handoff retimestamped the capture")
        // An already committed pre-field capture stays unknown rather than
        // becoming newly added merely because its original is recovered.
        var legacyCapture = repeated; legacyCapture.addedAt = nil
        try MobileLibrary.save([legacyCapture, later], root: captureRoot)
        try MobileCaptureStore.recover(root: captureRoot)
        try require(try MobileLibrary.load(root: captureRoot).first?.addedAt == nil,
                    "Legacy committed capture acquired a fabricated new addition date")
    }
}
#endif
