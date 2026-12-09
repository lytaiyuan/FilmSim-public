import Foundation
import Photos
import UniformTypeIdentifiers
import ImageIO
import Darwin

enum MobilePhotoAssetImportError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let value): return value } }
}

/// Values only: picker indexing and import selection use the same policy.
struct MobilePhotoAssetResourceDescriptor: Sendable, Equatable {
    enum Role: String, Sendable { case photo, alternatePhoto, fullSizePhoto, other }
    let index: Int
    let role: Role
    let uniformTypeIdentifier: String
    let originalFilename: String
}

enum MobilePhotoAssetResourcePolicy {
    static let rawExtensions: Set<String> = ["nef", "arw", "dng", "cr2", "cr3", "raf", "rw2", "orf", "pef", "srw", "3fr", "iiq"]
    private static let imageExtensions = rawExtensions.union(["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"])
    // ImageIO's registered RAW codecs are an additional authoritative type
    // source when a standalone host lacks LaunchServices UTI parent metadata.
    private static let imageIORawTypes: Set<String> = Set((CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        .filter { $0.hasSuffix("raw-image") })

    private static func isRawType(_ identifier: String) -> Bool {
        if identifier == UTType.rawImage.identifier || identifier == "com.adobe.raw-image" { return true }
        if imageIORawTypes.contains(identifier) { return true }
        guard let type = UTType(identifier) else { return false }
        return type.conforms(to: .rawImage) || type.preferredFilenameExtension.map { rawExtensions.contains($0.lowercased()) } == true
    }

    private static func encodedFamily(_ identifier: String) -> String? {
        switch identifier {
        case "public.jpeg": return "jpeg"
        case "public.png": return "png"
        case "public.heic", "public.heif": return "heif"
        case "public.tiff": return "tiff"
        default: break
        }
        guard let type = UTType(identifier) else { return nil }
        if type.conforms(to: .jpeg) { return "jpeg" }
        if type.conforms(to: .png) { return "png" }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return "heif" }
        if type.conforms(to: .tiff) { return "tiff" }
        switch type.preferredFilenameExtension?.lowercased() {
        case "jpg", "jpeg": return "jpeg"
        case "png": return "png"
        case "heic", "heif": return "heif"
        case "tif", "tiff": return "tiff"
        default: return nil
        }
    }

    static func isRAW(_ resource: MobilePhotoAssetResourceDescriptor) -> Bool {
        if isRawType(resource.uniformTypeIdentifier) { return true }
        // An explicit encoded-image type wins over a misleading .DNG name.
        // TIFF alone is ambiguous: DNG may be described by its TIFF container.
        if let family = encodedFamily(resource.uniformTypeIdentifier), family != "tiff" { return false }
        return rawExtensions.contains((resource.originalFilename as NSString).pathExtension.lowercased())
    }

    /// A photo edited in the system library — including Apple Intelligence
    /// clean-up — keeps its original resource untouched and stores the result
    /// only as a rendered full-size resource. Importing the original would drop
    /// the person's edit, so an adjusted asset resolves to that rendered
    /// resource instead; unedited assets keep the RAW/original policy.
    static func selected(_ resources: [MobilePhotoAssetResourceDescriptor],
                         preferRendered: Bool = false) throws -> MobilePhotoAssetResourceDescriptor {
        if preferRendered, let rendered = resources.first(where: { $0.role == .fullSizePhoto }) {
            return rendered
        }
        let originals = resources.filter { $0.role == .photo || $0.role == .alternatePhoto }
        // RAW may occupy either role in a RAW+JPEG pair. Array order is not
        // meaningful, and fullSizePhoto can be the user's edited JPEG.
        let raw = originals.filter(isRAW).sorted { left, right in
            if left.role != right.role { return left.role == .photo }
            if left.originalFilename != right.originalFilename { return left.originalFilename < right.originalFilename }
            return left.index < right.index
        }
        if let resource = raw.first { return resource }
        if let resource = originals.first(where: { $0.role == .photo }) { return resource }
        throw MobilePhotoAssetImportError.message("此照片没有可读取的原始照片资源。")
    }

    static func filename(_ resource: MobilePhotoAssetResourceDescriptor, actualTypeIdentifier: String? = nil) throws -> String {
        let raw = actualTypeIdentifier.map(isRawType) ?? isRAW(resource)
        let identifier = actualTypeIdentifier ?? resource.uniformTypeIdentifier
        let type = UTType(identifier)
        let namedExtension = (resource.originalFilename as NSString).pathExtension.lowercased()
        let typedExtension = identifier == "com.adobe.raw-image" ? "dng" : type?.preferredFilenameExtension?.lowercased()
        let ext: String
        if let typedExtension, imageExtensions.contains(typedExtension),
           raw == rawExtensions.contains(typedExtension) {
            // Keep .jpg/.jpeg or .tif/.tiff spelling when it describes the same
            // type; a RAW UTI with a .JPG name instead uses its real extension.
            let equivalentSpelling = namedExtension == typedExtension ||
                (Set(["jpg", "jpeg"]).contains(namedExtension) && Set(["jpg", "jpeg"]).contains(typedExtension)) ||
                (Set(["tif", "tiff"]).contains(namedExtension) && Set(["tif", "tiff"]).contains(typedExtension)) ||
                (Set(["heic", "heif"]).contains(namedExtension) && Set(["heic", "heif"]).contains(typedExtension))
            let namedType = UTType(filenameExtension: namedExtension)
            let sameType = namedType.map { named in type.map { named.identifier == $0.identifier || named.conforms(to: $0) || $0.conforms(to: named) } ?? false } ?? false
            if imageExtensions.contains(namedExtension), raw == rawExtensions.contains(namedExtension),
               equivalentSpelling || sameType { ext = namedExtension }
            else { ext = typedExtension }
        } else if imageExtensions.contains(namedExtension), raw == rawExtensions.contains(namedExtension) {
            ext = namedExtension
        } else {
            throw MobilePhotoAssetImportError.message("无法确定原始照片的真实文件格式。")
        }
        let component = (resource.originalFilename as NSString).lastPathComponent
        var stem = (component as NSString).deletingPathExtension
            .filter { !$0.isNewline && $0 != "\0" && $0 != "/" }
            .trimmingCharacters(in: .whitespaces)
        if stem.isEmpty || stem == "." || stem == ".." { stem = "Photo" }
        return stem + "." + ext
    }

    /// Validate unhinted bytes first. Only an ambiguous TIFF container gets a
    /// second inspection with the resource's allowlisted candidate extension.
    /// The caller owns this isolated download directory and cleans it on error.
    static func validateDownload(_ file: URL, resource: MobilePhotoAssetResourceDescriptor) throws -> (url: URL, filename: String) {
        func inspect(_ url: URL) throws -> (identifier: String, imageCount: Int) {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let identifier = CGImageSourceGetType(image) else {
                throw MobilePhotoAssetImportError.message("下载的原始照片无法读取，未导入照片。")
            }
            return (identifier as String, CGImageSourceGetCount(image))
        }
        var inspected = file
        var result = try inspect(inspected)
        if isRAW(resource), !isRawType(result.identifier), encodedFamily(result.identifier) == "tiff",
           let candidate = try? filename(resource),
           rawExtensions.contains((candidate as NSString).pathExtension.lowercased()) {
            // Nikon NEF can appear as TIFF with zero images until ImageIO
            // sees its RAW extension. Validate the image count after retrying.
            inspected = file.appendingPathExtension((candidate as NSString).pathExtension)
            try FileManager.default.moveItem(at: file, to: inspected)
            result = try inspect(inspected)
        }
        guard result.imageCount > 0 else {
            throw MobilePhotoAssetImportError.message("下载的原始照片无法读取，未导入照片。")
        }
        return (inspected, try validatedFilename(resource, actualTypeIdentifier: result.identifier))
    }

    /// ImageIO supplies this identifier after reading the completed file. The
    /// pure family rule is also independently testable without a Photos asset.
    static func validatedFilename(_ resource: MobilePhotoAssetResourceDescriptor, actualTypeIdentifier actualIdentifier: String) throws -> String {
        let actualRaw = isRawType(actualIdentifier)
        guard actualRaw || encodedFamily(actualIdentifier) != nil else {
            throw MobilePhotoAssetImportError.message("系统无法导入此原始照片格式。")
        }
        let raw = isRAW(resource)
        guard raw == actualRaw else {
            throw MobilePhotoAssetImportError.message(raw
                ? "相册返回的文件不是所选 RAW 原片，未改用 JPEG。"
                : "相册返回的文件格式与原始资源不一致，未导入照片。")
        }
        // PhotoKit and ImageIO may name different RAW subtypes (ProRAW uses a
        // DNG container), or HEIF/HEIC aliases. Compare proven image families,
        // not a requirement that those subtype names inherit from one another.
        if !raw, let declared = encodedFamily(resource.uniformTypeIdentifier),
           declared != encodedFamily(actualIdentifier) {
            throw MobilePhotoAssetImportError.message("相册返回的文件格式与原始资源类型不一致，未导入照片。")
        }
        return try filename(resource, actualTypeIdentifier: actualIdentifier)
    }
}

protocol MobilePhotoAssetResourceClient: Sendable {
    func resources(for identifier: String) throws -> [MobilePhotoAssetResourceDescriptor]
    /// Whether the system library holds adjustments (edits) for this asset.
    /// Stubs that never model edits answer false, which keeps the original
    /// resource policy.
    func hasAdjustments(for identifier: String) throws -> Bool
    func requestData(for identifier: String, resource: MobilePhotoAssetResourceDescriptor,
                     progress: @escaping @Sendable (Double) -> Void,
                     receive: @escaping @Sendable (Data) -> Void,
                     completion: @escaping @Sendable (Error?) -> Void) throws -> Int32
    func cancelRequest(_ identifier: Int32)
}

extension MobilePhotoAssetResourceClient {
    func hasAdjustments(for identifier: String) throws -> Bool { false }
}

struct MobilePhotoAssetImporter: Sendable {
    private let client: any MobilePhotoAssetResourceClient
    private let temporaryDirectory: URL
    private static let directoryPrefix = "filmsim-photo-asset-"

    init(client: any MobilePhotoAssetResourceClient = MobileSystemPhotoAssetResourceClient(),
         temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.client = client; self.temporaryDirectory = temporaryDirectory
    }

    func importAsset(identifier: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation()
        let resources = try client.resources(for: identifier)
        let resource = try MobilePhotoAssetResourcePolicy.selected(
            resources, preferRendered: client.hasAdjustments(for: identifier))
        try Task.checkCancellation()
        let transfer = try MobilePhotoAssetTransfer(resource: resource, client: client,
            directory: temporaryDirectory.appendingPathComponent(Self.directoryPrefix + UUID().uuidString), progress: progress)
        let url = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard transfer.start(continuation) else { return }
                do {
                    let request = try client.requestData(for: identifier, resource: resource,
                        progress: { transfer.updateProgress($0) }, receive: { transfer.receive($0) },
                        completion: { transfer.complete($0) })
                    transfer.installRequest(request)
                } catch { transfer.complete(error) }
            }
        } onCancel: { transfer.cancel() }
        do { try Task.checkCancellation(); return url }
        catch { Self.discardTemporaryFile(url); throw error }
    }

    static func pickerMetadata(_ asset: PHAsset) -> (filename: String?, isRAW: Bool) {
        let resources = MobileSystemPhotoAssetResourceClient.descriptors(PHAssetResource.assetResources(for: asset))
        let originalRAW = resources.contains {
            ($0.role == .photo || $0.role == .alternatePhoto) && MobilePhotoAssetResourcePolicy.isRAW($0)
        }
        var preferRendered = false
        if #available(iOS 15.0, macOS 12.0, tvOS 15.0, *) { preferRendered = asset.hasAdjustments }
        guard let selected = try? MobilePhotoAssetResourcePolicy.selected(resources, preferRendered: preferRendered) else {
            return (nil, originalRAW)
        }
        // The badge and the RAW filter must describe what import would bring:
        // an edited photo imports its rendered result, not a RAW original.
        return ((try? MobilePhotoAssetResourcePolicy.filename(selected)) ?? selected.originalFilename,
                MobilePhotoAssetResourcePolicy.isRAW(selected))
    }
    static func containsRAW(_ asset: PHAsset) -> Bool { pickerMetadata(asset).isRAW }
    static func preferredOriginalFilename(_ asset: PHAsset) -> String? { pickerMetadata(asset).filename }

    static func discardTemporaryFile(_ file: URL) {
        guard file.isFileURL else { return }
        let directory = file.deletingLastPathComponent().standardizedFileURL
        let name = directory.lastPathComponent
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let parent = directory.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard name.hasPrefix(directoryPrefix),
              UUID(uuidString: String(name.dropFirst(directoryPrefix.count))) != nil,
              parent == temporary || parent.hasPrefix(temporary + "/") else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

struct MobileSystemPhotoAssetResourceClient: MobilePhotoAssetResourceClient {
    func resources(for identifier: String) throws -> [MobilePhotoAssetResourceDescriptor] {
        Self.descriptors(try originalResources(identifier))
    }
    func requestData(for identifier: String, resource: MobilePhotoAssetResourceDescriptor,
                     progress: @escaping @Sendable (Double) -> Void,
                     receive: @escaping @Sendable (Data) -> Void,
                     completion: @escaping @Sendable (Error?) -> Void) throws -> Int32 {
        let values = try originalResources(identifier)
        let descriptors = Self.descriptors(values)
        let matched = descriptors.first { $0 == resource } ?? descriptors.first {
            $0.role == resource.role && $0.originalFilename == resource.originalFilename &&
            $0.uniformTypeIdentifier == resource.uniformTypeIdentifier
        }
        guard let matched else { throw MobilePhotoAssetImportError.message("照片原始资源已变化，请重新选择。") }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = progress
        return PHAssetResourceManager.default().requestData(for: values[matched.index], options: options,
            dataReceivedHandler: receive, completionHandler: completion)
    }
    func cancelRequest(_ identifier: Int32) { PHAssetResourceManager.default().cancelDataRequest(identifier) }

    func hasAdjustments(for identifier: String) throws -> Bool {
        let asset = try asset(identifier)
        if #available(iOS 15.0, macOS 12.0, tvOS 15.0, *) { return asset.hasAdjustments }
        return false
    }

    private func asset(_ identifier: String) throws -> PHAsset {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: break
        case .denied: throw MobilePhotoAssetImportError.message("无法读取照片。请在系统设置中允许 FilmSim 访问所选照片。")
        case .restricted: throw MobilePhotoAssetImportError.message("系统限制了照片访问，无法导入原片。")
        default: throw MobilePhotoAssetImportError.message("请先允许 FilmSim 读取所选照片。")
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            throw MobilePhotoAssetImportError.message("无法读取此照片，可能已删除或不在允许访问的照片中。")
        }
        return asset
    }

    private func originalResources(_ identifier: String) throws -> [PHAssetResource] {
        PHAssetResource.assetResources(for: try asset(identifier))
    }

    static func descriptors(_ values: [PHAssetResource]) -> [MobilePhotoAssetResourceDescriptor] {
        values.enumerated().map { index, value in
            let role: MobilePhotoAssetResourceDescriptor.Role
            switch value.type {
            case .photo: role = .photo
            case .alternatePhoto: role = .alternatePhoto
            case .fullSizePhoto: role = .fullSizePhoto
            default: role = .other
            }
            let filename: String
            if #available(iOS 27, macOS 27, tvOS 27, *) { filename = value.filename ?? "Photo" }
            else { filename = value.originalFilename }
            let type: String
            if #available(iOS 26, macOS 26, tvOS 26, *) { type = value.contentType.identifier }
            else { type = value.uniformTypeIdentifier }
            return .init(index: index, role: role, uniformTypeIdentifier: type, originalFilename: filename)
        }
    }
}

/// PhotoKit owns each Data chunk only during its callback. Write it before
/// returning; no queue or growing Data array holds downloaded pixel data.
private final class MobilePhotoAssetTransfer: @unchecked Sendable {
    private let lock = NSLock()
    private let progressLock = NSRecursiveLock()
    private let resource: MobilePhotoAssetResourceDescriptor
    private let client: any MobilePhotoAssetResourceClient
    private let directory: URL
    private let partial: URL
    private let progress: @Sendable (Double) -> Void
    private var descriptor: Int32
    private var request: Int32?
    private var continuation: CheckedContinuation<URL, Error>?
    private var terminal: Result<URL, Error>?
    private var firstWriteError: Error?
    private var bytesWritten: UInt64 = 0
    private var lastProgress = 0.0
    private var deliveredProgress = 0.0
    private var shouldCancelRequest = false

    init(resource: MobilePhotoAssetResourceDescriptor, client: any MobilePhotoAssetResourceClient,
         directory: URL, progress: @escaping @Sendable (Double) -> Void) throws {
        self.resource = resource; self.client = client; self.directory = directory
        self.progress = progress; partial = directory.appendingPathComponent("download.partial")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        descriptor = Darwin.open(partial.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            try? FileManager.default.removeItem(at: directory)
            throw MobilePhotoAssetImportError.message("无法创建原片暂存文件：\(String(cString: strerror(errno)))。")
        }
    }
    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    func start(_ continuation: CheckedContinuation<URL, Error>) -> Bool {
        lock.lock()
        if let terminal { lock.unlock(); continuation.resume(with: terminal); return false }
        self.continuation = continuation
        lock.unlock()
        reportProgress(0)
        return true
    }
    func installRequest(_ value: Int32) {
        lock.lock(); request = value; let cancel = shouldCancelRequest; lock.unlock()
        if cancel { client.cancelRequest(value) }
    }
    func updateProgress(_ value: Double) {
        guard value.isFinite else { return }
        lock.lock()
        guard terminal == nil else { lock.unlock(); return }
        let next = min(0.99, max(lastProgress, max(0, value)))
        let changed = next != lastProgress; lastProgress = next
        lock.unlock()
        if changed { reportProgress(next) }
    }
    func receive(_ data: Data) {
        lock.lock()
        guard terminal == nil, firstWriteError == nil else { lock.unlock(); return }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(descriptor, base.advanced(by: done), bytes.count-done)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    firstWriteError = MobilePhotoAssetImportError.message("原片写入失败：\(String(cString: strerror(count == 0 ? EIO : errno)))。")
                    break
                }
                done += count; bytesWritten += UInt64(count)
            }
        }
        let failure = firstWriteError
        lock.unlock()
        if let failure { complete(failure); cancelNativeRequest() }
    }
    func cancel() { complete(CancellationError()); cancelNativeRequest() }
    private func cancelNativeRequest() {
        lock.lock(); shouldCancelRequest = true; let value = request; lock.unlock()
        if let value { client.cancelRequest(value) }
    }
    func complete(_ error: Error?) {
        lock.lock()
        guard terminal == nil else { lock.unlock(); return }
        let result: Result<URL, Error>
        do {
            if let error = firstWriteError ?? error {
                if error is CancellationError || error is MobilePhotoAssetImportError { throw error }
                throw MobilePhotoAssetImportError.message(MobilePhotoAssetResourcePolicy.isRAW(resource)
                    ? "RAW 原片下载失败：\(error.localizedDescription)。未改用 JPEG。"
                    : "原始照片下载失败：\(error.localizedDescription)。")
            }
            guard bytesWritten > 0 else { throw MobilePhotoAssetImportError.message("相册返回了空的原始照片文件。") }
            while fsync(descriptor) != 0 {
                if errno == EINTR { continue }
                throw MobilePhotoAssetImportError.message("原片暂存写入失败：\(String(cString: strerror(errno)))。")
            }
            let closeResult = Darwin.close(descriptor); descriptor = -1
            guard closeResult == 0 else { throw MobilePhotoAssetImportError.message("无法完成原片暂存文件。") }
            let validated = try MobilePhotoAssetResourcePolicy.validateDownload(partial, resource: resource)
            let destination = directory.appendingPathComponent(validated.filename)
            try FileManager.default.moveItem(at: validated.url, to: destination)
            result = .success(destination)
        } catch {
            if descriptor >= 0 { Darwin.close(descriptor); descriptor = -1 }
            try? FileManager.default.removeItem(at: directory)
            result = .failure(error)
        }
        terminal = result
        let callback = continuation; continuation = nil
        lock.unlock()
        if case .success = result { reportProgress(1, completed: true) }
        callback?.resume(with: result)
    }
    private func reportProgress(_ value: Double, completed: Bool = false) {
        // Progress and data completion may use distinct PhotoKit queues.
        // Serialize only scalar notification delivery, never pixel chunks.
        progressLock.lock(); defer { progressLock.unlock() }
        lock.lock()
        let active = terminal == nil || completed
        guard active, value >= deliveredProgress else { lock.unlock(); return }
        deliveredProgress = value
        lock.unlock()
        // A client can cancel synchronously from this callback. Recursive
        // delivery locking permits that while the file-state lock stays free.
        progress(value)
    }
}
