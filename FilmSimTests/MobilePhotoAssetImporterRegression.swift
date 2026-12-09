// No Photos permission or assets are used; the real selector, file writer and
// ImageIO validator run through an injected resource client.
// xcrun swiftc -D PHOTO_ASSET_IMPORT_REGRESSION -parse-as-library \
//   -warnings-as-errors -strict-concurrency=complete \
//   -module-cache-path /tmp/filmsim-asset-import-cache \
//   'FilmSim/Storage/MobilePhotoAssetImporter.swift' \
//   'FilmSimTests/MobilePhotoAssetImporterRegression.swift' \
//   -framework Photos -o /tmp/filmsim-asset-import-check
// /tmp/filmsim-asset-import-check
// Optional real RAW bytes, streamed without demosaicing/full-file Data:
// FILMSIM_RAW_IMPORT_FIXTURE=/path/to/fixture.DNG /tmp/filmsim-asset-import-check
#if PHOTO_ASSET_IMPORT_REGRESSION
import Foundation
import UniformTypeIdentifiers
import ImageIO
import CoreGraphics
import CryptoKit

private struct AssetImportFailure: Error { let message: String }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw AssetImportFailure(message: message) }
}

private final class StubAssetResourceClient: MobilePhotoAssetResourceClient, @unchecked Sendable {
    let descriptors: [MobilePhotoAssetResourceDescriptor]
    let bytes: Data
    let file: URL?
    let failure: Error?
    let hold: Bool
    let adjusted: Bool
    private let lock = NSLock()
    private var requested: [MobilePhotoAssetResourceDescriptor] = []
    private var cancellations: [Int32] = []
    private var pendingReceive: (@Sendable (Data) -> Void)?
    private var pendingComplete: (@Sendable (Error?) -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ descriptors: [MobilePhotoAssetResourceDescriptor], bytes: Data,
         file: URL? = nil, failure: Error? = nil, hold: Bool = false, adjusted: Bool = false) {
        self.descriptors = descriptors; self.bytes = bytes; self.file = file
        self.failure = failure; self.hold = hold; self.adjusted = adjusted
    }
    func resources(for identifier: String) throws -> [MobilePhotoAssetResourceDescriptor] { descriptors }
    func hasAdjustments(for identifier: String) throws -> Bool { adjusted }
    func requestData(for identifier: String, resource: MobilePhotoAssetResourceDescriptor,
                     progress: @escaping @Sendable (Double) -> Void,
                     receive: @escaping @Sendable (Data) -> Void,
                     completion: @escaping @Sendable (Error?) -> Void) throws -> Int32 {
        lock.lock()
        requested.append(resource)
        let observers = waiters; waiters.removeAll()
        if hold { pendingReceive = receive; pendingComplete = completion }
        lock.unlock()
        observers.forEach { $0.resume() }
        progress(0.3); progress(0.1); progress(.nan)
        if hold { return 42 }
        if let file {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 64*1024), !chunk.isEmpty { receive(chunk) }
        } else {
            for start in stride(from: 0, to: bytes.count, by: 7) {
                receive(bytes.subdata(in: start..<min(bytes.count, start+7)))
            }
        }
        progress(1)
        completion(failure) // Deliberately before request ID installation.
        return 42
    }
    func cancelRequest(_ identifier: Int32) {
        lock.lock(); cancellations.append(identifier); lock.unlock()
        // A cancelled native request need not deliver completion for cleanup.
    }
    func waitUntilRequested() async {
        await withCheckedContinuation { continuation in
            lock.lock(); let ready = !requested.isEmpty
            if !ready { waiters.append(continuation) }; lock.unlock()
            if ready { continuation.resume() }
        }
    }
    func deliverLateCallbacks() {
        lock.lock(); let receive = pendingReceive; let complete = pendingComplete
        pendingReceive = nil; pendingComplete = nil; lock.unlock()
        receive?(bytes); complete?(nil)
    }
    func calls() -> ([MobilePhotoAssetResourceDescriptor], [Int32]) {
        lock.lock(); defer { lock.unlock() }; return (requested, cancellations)
    }
}

private final class ImportProgressTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func record(_ value: Double) { lock.lock(); values.append(value); lock.unlock() }
    func snapshot() -> [Double] { lock.lock(); defer { lock.unlock() }; return values }
}

@main private enum MobilePhotoAssetImporterRegression {
    static func main() async {
        do { try await run(); print("PASS original asset import: RAW policy, edited-photo rendered import, UTI/names, chunked bytes, no fallback, type validation, cancellation and cleanup") }
        catch { print("FAIL original asset import:", (error as? AssetImportFailure)?.message ?? String(describing: error)); exit(1) }
    }
    static func run() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-import-regression-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func resource(_ index: Int, _ role: MobilePhotoAssetResourceDescriptor.Role,
                      _ uti: String, _ name: String) -> MobilePhotoAssetResourceDescriptor {
            .init(index: index, role: role, uniformTypeIdentifier: uti, originalFilename: name)
        }
        let jpeg = resource(0, .photo, UTType.jpeg.identifier, "Original.JPG")
        let raw = resource(1, .alternatePhoto, "com.adobe.raw-image", "Original.DNG")
        let edited = resource(2, .fullSizePhoto, UTType.jpeg.identifier, "Edited.JPG")
        for input in [[jpeg, raw, edited], [edited, raw, jpeg], [raw, jpeg]] {
            try require(try MobilePhotoAssetResourcePolicy.selected(input) == raw, "Resource order replaced RAW with JPEG")
        }
        let rawMain = resource(0, .photo, "com.adobe.raw-image", "Original.JPG")
        let jpegAlternate = resource(1, .alternatePhoto, UTType.jpeg.identifier, "Original.HEIC")
        try require(try MobilePhotoAssetResourcePolicy.selected([jpegAlternate, rawMain]) == rawMain, "RAW in .photo role was missed")
        try require(MobilePhotoAssetResourcePolicy.isRAW(rawMain), "RAW UTI was overridden by a JPEG filename")
        try require(try MobilePhotoAssetResourcePolicy.filename(rawMain) == "Original.dng", "RAW UTI kept a false JPEG extension")
        let generic = resource(0, .photo, UTType.image.identifier, "Camera.ARW")
        try require(MobilePhotoAssetResourcePolicy.isRAW(generic), "Trusted RAW extension fallback failed")
        let deceptive = resource(0, .photo, UTType.jpeg.identifier, "ActuallyJPEG.DNG")
        try require(!MobilePhotoAssetResourcePolicy.isRAW(deceptive), "Explicit JPEG UTI was falsely marked RAW")
        try require(try MobilePhotoAssetResourcePolicy.filename(deceptive) == "ActuallyJPEG.jpeg", "JPEG bytes would acquire a DNG filename")
        try require(try MobilePhotoAssetResourcePolicy.selected([edited, jpeg]) == jpeg, "Edited fullSizePhoto replaced the original .photo")
        try require(try MobilePhotoAssetResourcePolicy.selected([edited, jpeg], preferRendered: true) == edited,
                    "An adjusted asset did not resolve to its rendered full-size resource")
        try require(try MobilePhotoAssetResourcePolicy.selected([jpeg, raw], preferRendered: true) == raw,
                    "An adjusted asset without a rendered resource lost its original policy")
        do {
            _ = try MobilePhotoAssetResourcePolicy.selected([edited, jpegAlternate])
            throw AssetImportFailure(message: "Missing original silently fell back to a rendered/alternate JPEG")
        } catch is MobilePhotoAssetImportError {}

        // Small valid encoded fixtures; production validation reads headers.
        let pixels = Data(repeating: 190, count: 13*7*4)
        let image = CGImage(width: 13, height: 7, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 13*4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: pixels as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        func encoded(_ type: UTType) throws -> Data {
            let result = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(result, type.identifier as CFString, 1, nil) else {
                throw AssetImportFailure(message: "Cannot create encoded fixture")
            }
            CGImageDestinationAddImage(writer, image, nil)
            try require(CGImageDestinationFinalize(writer), "Cannot finish encoded fixture")
            return result as Data
        }
        let jpegBytes = try encoded(.jpeg), pngBytes = try encoded(.png), tiffBytes = try encoded(.tiff)
        let valid = StubAssetResourceClient([jpeg, edited], bytes: jpegBytes)
        let progress = ImportProgressTrace()
        let url = try await MobilePhotoAssetImporter(client: valid, temporaryDirectory: base)
            .importAsset(identifier: "asset", progress: { progress.record($0) })
        try require(url.lastPathComponent == "Original.jpg" && (try Data(contentsOf: url)) == jpegBytes,
                    "Chunked original bytes/name were changed")
        let values = progress.snapshot()
        try require(values.first == 0 && values.last == 1 && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 },
                    "Network progress regressed, became nonfinite or finished early")
        MobilePhotoAssetImporter.discardTemporaryFile(url)
        try require(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path), "Caller cleanup retained its isolated folder")

        // A system-edited asset must import the rendered result the picker
        // shows, not the untouched original that would drop the edit.
        let adjusted = StubAssetResourceClient([jpeg, raw, edited], bytes: jpegBytes, adjusted: true)
        let adjustedURL = try await MobilePhotoAssetImporter(client: adjusted, temporaryDirectory: base)
            .importAsset(identifier: "edited")
        try require(adjustedURL.lastPathComponent == "Edited.jpg" && (try Data(contentsOf: adjustedURL)) == jpegBytes,
                    "An edited asset imported its original bytes instead of the rendered result")
        try require(adjusted.calls().0 == [edited], "Edited import requested a resource other than the rendered result")
        MobilePhotoAssetImporter.discardTemporaryFile(adjustedURL)
        let adjustedWithoutRender = StubAssetResourceClient([jpeg], bytes: jpegBytes, adjusted: true)
        let adjustedOriginal = try await MobilePhotoAssetImporter(client: adjustedWithoutRender, temporaryDirectory: base)
            .importAsset(identifier: "edited-original")
        try require(adjustedOriginal.lastPathComponent == "Original.jpg",
                    "An adjusted asset without a rendered resource lost its original import path")
        MobilePhotoAssetImporter.discardTemporaryFile(adjustedOriginal)

        let heifAlias = resource(0, .photo, "public.heif", "Camera.JPG")
        try require(try MobilePhotoAssetResourcePolicy.validatedFilename(heifAlias, actualTypeIdentifier: "public.heic") == "Camera.heic",
                    "HEIF/HEIC family aliases were rejected or renamed JPEG")
        let rawSubtypeAlias = resource(0, .alternatePhoto, "com.sony.arw-raw-image", "Camera.ARW")
        try require(try MobilePhotoAssetResourcePolicy.validatedFilename(rawSubtypeAlias, actualTypeIdentifier: "com.adobe.raw-image") == "Camera.dng",
                    "Compatible RAW families required subtype inheritance or retained a false ARW extension")

        let nikonRAW = resource(0, .photo, "com.nikon.raw-image", "Camera.NEF")
        for (resources, bytes, failure, expected) in [
            ([jpeg, raw], jpegBytes, NSError(domain: "CloudDownload", code: 5), "RAW 原片下载失败"),
            ([jpeg, raw], jpegBytes, nil, "不是所选 RAW"),
            ([resource(0, .photo, "com.sony.arw-raw-image", "Camera.ARW")], jpegBytes, nil, "不是所选 RAW"),
            ([resource(0, .photo, "com.sony.arw-raw-image", "Camera.ARW")], tiffBytes, nil, "不是所选 RAW"),
            ([resource(0, .photo, "com.sony.arw-raw-image", "Camera.ARW")], pngBytes, nil, "不是所选 RAW"),
            ([nikonRAW], jpegBytes, nil, "不是所选 RAW"),
            ([nikonRAW], tiffBytes, nil, "不是所选 RAW"),
            ([nikonRAW], pngBytes, nil, "不是所选 RAW"),
            ([jpeg], pngBytes, nil, "资源类型不一致"),
            ([resource(0, .photo, UTType.rawImage.identifier, "Unknown.JPG")], jpegBytes, nil, "不是所选 RAW")
        ] {
            let client = StubAssetResourceClient(resources, bytes: bytes, failure: failure)
            do {
                _ = try await MobilePhotoAssetImporter(client: client, temporaryDirectory: base).importAsset(identifier: "bad")
                throw AssetImportFailure(message: "Invalid/download-failed resource was accepted")
            } catch let error as MobilePhotoAssetImportError {
                try require(error.localizedDescription.contains(expected), "Unexpected resource failure: \(error.localizedDescription)")
            }
            try require(client.calls().0.count == 1, "A failed RAW tried another JPEG resource")
            try require(try FileManager.default.contentsOfDirectory(atPath: base.path).isEmpty, "Failed import left a partial file")
        }

        let waiting = StubAssetResourceClient([jpeg], bytes: jpegBytes, hold: true)
        let task = Task { try await MobilePhotoAssetImporter(client: waiting, temporaryDirectory: base).importAsset(identifier: "cancel") }
        await waiting.waitUntilRequested(); task.cancel()
        do { _ = try await task.value; throw AssetImportFailure(message: "Cancellation returned an image") }
        catch is CancellationError {}
        waiting.deliverLateCallbacks()
        try require(waiting.calls().1 == [42], "Native data request was not cancelled")
        try require(try FileManager.default.contentsOfDirectory(atPath: base.path).isEmpty, "Cancellation/late callbacks left a partial file")

        let early = StubAssetResourceClient([jpeg], bytes: jpegBytes, hold: true)
        let earlyTask = Task {
            try await MobilePhotoAssetImporter(client: early, temporaryDirectory: base).importAsset(identifier: "early", progress: { value in
                if value == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do { _ = try await earlyTask.value; throw AssetImportFailure(message: "Pre-request cancellation returned an image") }
        catch is CancellationError {}
        early.deliverLateCallbacks()
        try require(early.calls().1 == [42], "Cancellation before request-ID installation was lost")
        try require(try FileManager.default.contentsOfDirectory(atPath: base.path).isEmpty, "Early cancellation retained a file")

        // Stream real camera fixtures through the same temporary filename and
        // validator as PhotoKit. An extensionless ARW is detected as TIFF.
        func hash(_ file: URL) throws -> SHA256.Digest {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var value = SHA256()
            while let chunk = try handle.read(upToCount: 64*1024), !chunk.isEmpty { value.update(data: chunk) }
            return value.finalize()
        }
        let paths = CommandLine.arguments.dropFirst() + [ProcessInfo.processInfo.environment["FILMSIM_RAW_IMPORT_FIXTURE"]].compactMap { $0 }
        for path in paths {
            let rawFile = URL(fileURLWithPath: path)
            guard let source = CGImageSourceCreateWithURL(rawFile as CFURL,nil),let sourceType = CGImageSourceGetType(source) else {
                throw AssetImportFailure(message:"Cannot read real RAW fixture")
            }
            let actualType = sourceType as String
            let named = rawFile.lastPathComponent
            let genericRaw = resource(0, .alternatePhoto, UTType.rawImage.identifier, named)
            let originalSize = try rawFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let originalHash = try hash(rawFile)
            let native = resource(0, .photo, actualType, named)
            var variants = [[jpeg,genericRaw],[native,jpegAlternate]]
            if rawFile.pathExtension.lowercased() == "dng" {
                variants.append([jpeg,resource(1,.alternatePhoto,UTType.rawImage.identifier,"Unknown.JPG")])
                variants.append([jpeg,resource(1,.alternatePhoto,"com.sony.arw-raw-image","Camera.ARW")])
            }
            for metadata in variants {
                let real = StubAssetResourceClient(metadata, bytes: Data(), file: rawFile)
                let downloaded = try await MobilePhotoAssetImporter(client: real, temporaryDirectory: base).importAsset(identifier: "real-raw")
                try require(downloaded.pathExtension == rawFile.pathExtension.lowercased(), "RAW family did not retain its actual format")
                try require(try downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize == originalSize, "RAW stream lost bytes")
                try require(try hash(downloaded) == originalHash,"RAW stream changed original bytes")
                try require(real.calls().0.count == 1,"RAW import attempted another resource")
                MobilePhotoAssetImporter.discardTemporaryFile(downloaded)
            }
            print("PASS real RAW metadata validation:",named,"type",actualType,"variants",variants.count,"bytes",originalSize ?? 0,"sha256",originalHash.map { String(format:"%02x",$0) }.joined())
        }
    }
}
#endif
