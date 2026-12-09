import Foundation
import Photos
import ImageIO
import CoreImage
import UniformTypeIdentifiers

/// Separate from rendering so the session can authorize before allocating export work.
protocol MobilePhotoLibrarySaving: Sendable {
    func authorize() async throws
    func save(_ fileURL: URL) async throws -> MobilePhotoLibrarySaveReceipt
}

struct MobilePhotoLibrarySaveReceipt: Sendable, Equatable {
    let sourceURL: URL
    let assetLocalIdentifier: String?
}

enum MobilePhotoLibrarySaveError: Error, LocalizedError, Equatable {
    case accessDenied
    case accessRestricted
    case authorizationUnavailable
    case invalidFile(String)
    case unsupportedFormat(String)
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "无法保存到照片。请在系统设置中允许 FilmSim 添加照片。"
        case .accessRestricted:
            return "系统限制了照片访问，无法保存到相册。"
        case .authorizationUnavailable:
            return "尚未获准向照片图库添加照片，请稍后重试。"
        case .invalidFile(let name):
            return "无法读取导出文件 \(name)，照片未保存到相册。"
        case .unsupportedFormat(let format):
            return "无法将 \(format) 格式添加到相册，导出文件已保留。"
        case .saveFailed(let detail):
            return "相册保存失败：\(detail)。导出文件已保留。"
        }
    }
}

/// A small injectable PhotoKit boundary. `.limited` is accepted if supplied by
/// the OS, although add-only authorization normally grants `.authorized`.
enum MobilePhotoLibraryAuthorization: Sendable {
    case notDetermined, restricted, denied, authorized, limited, unavailable
}

protocol MobilePhotoLibraryClient: Sendable {
    func authorizationStatus() -> MobilePhotoLibraryAuthorization
    func requestAddAuthorization() async -> MobilePhotoLibraryAuthorization
    /// Once submitted, wait for the native transaction even if the task cancels.
    func addPhoto(at fileURL: URL) async throws -> String?
}

/// A native PhotoKit failure, kept typed so the saver can tell a transient
/// interruption from a permanent rejection before it becomes a user message.
struct MobilePhotoLibraryNativeError: Error, Equatable, Sendable {
    let domain: String
    let code: Int
    let message: String

    /// PhotoKit documents PHPhotosErrorOperationInterrupted (3301) as a
    /// transient error: the same change request succeeds on a later attempt.
    /// A network hiccup while the library commits is retried as well.
    var isTransient: Bool {
        domain == PHPhotosErrorDomain && (code == 3301 || code == 3169)
    }

    var detail: String { "\(message)（\(domain) \(code)）" }
}

struct MobilePhotoLibrarySaver: MobilePhotoLibrarySaving {
    private let client: any MobilePhotoLibraryClient
    private static let extensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "dng"]
    /// PhotoKit returns 3301 while it is busy committing another change (an
    /// iCloud sync, a camera save, or its own bookkeeping). The failure is
    /// transient — exporting again used to be the manual workaround — so the
    /// saver waits and retries the same file before surfacing an error.
    private let retryDelays: [Duration]

    init(client: any MobilePhotoLibraryClient = MobileSystemPhotoLibraryClient(),
         retryDelays: [Duration] = [.milliseconds(400), .milliseconds(1_000), .milliseconds(2_000)]) {
        self.client = client
        self.retryDelays = retryDelays
    }

    /// Whether Photos accepts this container at all. DNG/ProRAW still goes
    /// through the deeper ImageIO validation in `save`.
    static func supportsPhotoLibrary(_ fileURL: URL) -> Bool {
        extensions.contains(fileURL.pathExtension.lowercased())
    }

    func authorize() async throws {
        try Task.checkCancellation()
        var status = client.authorizationStatus()
        if case .notDetermined = status {
            status = await client.requestAddAuthorization()
        }
        try Task.checkCancellation()
        switch status {
        case .authorized, .limited: return
        case .denied: throw MobilePhotoLibrarySaveError.accessDenied
        case .restricted: throw MobilePhotoLibrarySaveError.accessRestricted
        case .notDetermined, .unavailable: throw MobilePhotoLibrarySaveError.authorizationUnavailable
        }
    }

    func save(_ fileURL: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        try await authorize()
        let name = fileURL.lastPathComponent
        guard fileURL.isFileURL,
              let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw MobilePhotoLibrarySaveError.invalidFile(name)
        }
        let ext = fileURL.pathExtension.lowercased()
        guard Self.extensions.contains(ext) else {
            throw MobilePhotoLibrarySaveError.unsupportedFormat(ext.isEmpty ? "未知" : ext.uppercased())
        }
        if ext == "dng" {
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let identifier = CGImageSourceGetType(source),
                  (identifier as String) == "com.adobe.raw-image",
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  properties[kCGImagePropertyDNGDictionary] != nil,
                  CIRAWFilter(imageURL: fileURL) != nil else {
                throw MobilePhotoLibrarySaveError.invalidFile(name)
            }
        }
        try Task.checkCancellation()
        // No cancellation check after this boundary: a committed Photos asset
        // must be reported as saved so the session can count it before stopping.
        let identifier = try await addWithTransientRetries(fileURL)
        return MobilePhotoLibrarySaveReceipt(sourceURL: fileURL, assetLocalIdentifier: identifier)
    }

    /// A failed attempt committed nothing, so waiting and submitting the same
    /// file again cannot duplicate the asset. Cancellation stops the retries;
    /// an attempt that succeeds is reported even if the task was cancelled
    /// while Photos was working.
    private func addWithTransientRetries(_ fileURL: URL) async throws -> String? {
        var retries = 0
        while true {
            do {
                return try await client.addPhoto(at: fileURL)
            } catch let native as MobilePhotoLibraryNativeError where native.isTransient
                        && retries < retryDelays.count {
                try await Task.sleep(for: retryDelays[retries])
                retries += 1
                try Task.checkCancellation()
            } catch let native as MobilePhotoLibraryNativeError {
                throw MobilePhotoLibrarySaveError.saveFailed(native.detail)
            }
        }
    }
}

struct MobileSystemPhotoLibraryClient: MobilePhotoLibraryClient {
    func authorizationStatus() -> MobilePhotoLibraryAuthorization {
        Self.authorization(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    func requestAddAuthorization() async -> MobilePhotoLibraryAuthorization {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: Self.authorization(status))
            }
        }
    }

    func addPhoto(at fileURL: URL) async throws -> String? {
        try Task.checkCancellation()
        let identifier = PhotoLibraryIdentifierBox()
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                options.originalFilename = fileURL.lastPathComponent
                // Photos validates the actual codec asynchronously. In
                // particular, TIFF acceptance depends on the system; preserve
                // any native error rather than converting or claiming success.
                request.addResource(with: .photo, fileURL: fileURL, options: options)
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            } completionHandler: { success, error in
                if success {
                    continuation.resume(returning: identifier.get())
                } else if let error {
                    // Keep the code so a transient interruption can be retried.
                    let native = error as NSError
                    continuation.resume(throwing: MobilePhotoLibraryNativeError(
                        domain: native.domain, code: native.code, message: native.localizedDescription))
                } else {
                    continuation.resume(throwing: MobilePhotoLibrarySaveError.saveFailed("系统未完成照片添加"))
                }
            }
        }
    }

    private static func authorization(_ status: PHAuthorizationStatus) -> MobilePhotoLibraryAuthorization {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .unavailable
        }
    }
}

private final class PhotoLibraryIdentifierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ identifier: String?) {
        lock.lock(); defer { lock.unlock() }
        value = identifier
    }

    func get() -> String? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}
