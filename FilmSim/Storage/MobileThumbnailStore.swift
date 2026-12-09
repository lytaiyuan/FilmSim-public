import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Darwin

enum MobileThumbnailStoreError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

/// Derived final-result JPEGs. Original thumbnails, originals and library.json
/// are never modified here. The renderer serializes publication against edits;
/// this lock additionally protects direct readers and cleanup clients.
enum MobileThumbnailStore {
    static let maximumPixelDimension = 512
    static let maximumJPEGByteCount = 4*1024*1024
    /// Bump when render maths, bundled resources/catalog, output space or JPEG
    /// generation changes without a corresponding persisted edit change.
    static let pipelineVersion = "filmsim-edited-thumbnail-v8"
    enum Checkpoint { case temporarySynced, beforePublication, published }

    private struct KeyPayload: Encodable {
        let pipelineVersion: String
        let photoID: UUID
        let relativeSource: String
        let width: Int
        let height: Int
        let isRAW: Bool
        let capturedAt: Date?
        let captureMetadata: MobileCaptureMetadata?
        let edit: MobileEdit
        let currentTimeZoneIdentifier: String?
        let currentTimeZoneOffset: Int?
    }
    private enum Kind { case missing, file, directory }
    private static let lock = NSLock()
    private static let directoryName = "EditedThumbnails"

    static func key(for photo: MobilePhoto, timeZone: TimeZone = .current) throws -> String {
        let date = photo.edit.dateUseShot ? photo.capturedAt : photo.edit.dateDate
        let payload = KeyPayload(pipelineVersion: pipelineVersion, photoID: photo.id, relativeSource: photo.relativeSource,
            width: photo.width, height: photo.height, isRAW: photo.isRAW, capturedAt: photo.capturedAt,
            captureMetadata: photo.captureMetadata, edit: photo.edit,
            currentTimeZoneIdentifier: photo.edit.dateEnabled ? timeZone.identifier : nil,
            currentTimeZoneOffset: photo.edit.dateEnabled ? timeZone.secondsFromGMT(for: date ?? Date(timeIntervalSince1970: 0)) : nil)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func url(for photo: MobilePhoto, timeZone: TimeZone = .current,
                    root: URL = MobileLibrary.folder) throws -> URL {
        guard root.isFileURL else { throw message("缩略图缓存必须位于本地图库。") }
        return root.standardizedFileURL.appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(photo.id.uuidString, isDirectory: true)
            .appendingPathComponent(try key(for: photo, timeZone: timeZone) + ".jpg")
    }

    static func existing(for photo: MobilePhoto, timeZone: TimeZone = .current,
                         root: URL = MobileLibrary.folder) throws -> URL? {
        let target = try url(for: photo, timeZone: timeZone, root: root)
        lock.lock(); defer { lock.unlock() }
        guard try prepare(root: root, id: photo.id, create: false) != nil else { return nil }
        guard let data = try readBounded(target), validJPEG(data) else { return nil }
        return target
    }

    static func publish(_ data: Data, for photo: MobilePhoto, timeZone: TimeZone = .current, root: URL = MobileLibrary.folder,
                        checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> URL {
        guard validJPEG(data) else { throw message("编辑缩略图不是完整的限定尺寸 JPEG。") }
        let target = try url(for: photo, timeZone: timeZone, root: root)
        lock.lock(); defer { lock.unlock() }
        guard let directory = try prepare(root: root, id: photo.id, create: true) else { throw message("无法创建编辑缩略图目录。") }
        let temporary = directory.appendingPathComponent(".pending-" + UUID().uuidString)
        try writeAtomically(data, to: target, temporary: temporary, checkpoint: checkpoint)
        // A complete small JPEG is now authoritative at its key. Cleanup and
        // directory-sync failures must not turn a valid cache into a failed edit.
        do {
            try syncDirectory(directory)
            try checkpoint?(.published)
            try prune(directory, keeping: target.lastPathComponent)
        } catch { print("FilmSim edited thumbnail: published; cleanup deferred: \(error.localizedDescription)") }
        return target
    }

    static func writeAtomically(_ data: Data, to target: URL, temporary: URL,
                                checkpoint: ((Checkpoint) throws -> Void)? = nil) throws {
        let targetKind = try kind(target)
        guard targetKind == .missing || targetKind == .file else { throw message("编辑缩略图目标不是普通文件。") }
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw failure("无法创建编辑缩略图临时文件") }
        defer { Darwin.close(descriptor); _ = Darwin.unlink(temporary.path) }
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, start.advanced(by: offset), bytes.count-offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw failure("编辑缩略图写入失败") }
                offset += written
            }
        }
        try sync(descriptor)
        try checkpoint?(.temporarySynced)
        try checkpoint?(.beforePublication)
        _ = try kind(target) // Refuse a replaced symlink before publication.
        guard Darwin.rename(temporary.path, target.path) == 0 else { throw failure("无法发布编辑缩略图") }
    }

    static func remove(ids: Set<UUID>, root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        var firstError: Error?
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            do {
                guard let directory = try prepare(root: root, id: id, create: false) else { continue }
                try removeCacheDirectory(directory, ownsRevision: isEditedRevision)
            } catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    private static func validJPEG(_ data: Data) -> Bool {
        decodeJPEG(data, maximumPixelDimension: maximumPixelDimension,
                   maximumJPEGByteCount: maximumJPEGByteCount) != nil
    }

    static func decodeJPEG(_ data: Data, maximumPixelDimension: Int,
                           maximumJPEGByteCount: Int) -> CGImage? {
        guard !data.isEmpty, data.count <= maximumJPEGByteCount,
              data.starts(with: [0xff, 0xd8]), data.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maximumPixelDimension, height <= maximumPixelDimension,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height else { return nil }
        return image
    }

    static func readBounded(_ url: URL, maximumJPEGByteCount: Int = Self.maximumJPEGByteCount) throws -> Data? {
        if try kind(url) == .missing { return nil }
        guard try kind(url) == .file else { throw message("编辑缩略图不是普通文件。") }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw failure("无法读取编辑缩略图") }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw message("编辑缩略图类型无效。") }
        guard info.st_size > 0, info.st_size <= maximumJPEGByteCount else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 64*1024)
        data.reserveCapacity(Int(info.st_size))
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw failure("编辑缩略图读取失败") }
            if count == 0 { break }
            guard data.count <= maximumJPEGByteCount-count else { return nil }
            buffer.withUnsafeBytes { data.append($0.bindMemory(to: UInt8.self).baseAddress!, count: count) }
        }
        return data
    }
    static func prepare(root: URL, id: UUID, directoryName: String = Self.directoryName, create: Bool) throws -> URL? {
        guard root.isFileURL else { throw message("缩略图缓存必须位于本地图库。") }
        let root = root.standardizedFileURL
        if try kind(root) == .missing {
            if !create { return nil }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        try directory(root)
        let parent = root.appendingPathComponent(directoryName, isDirectory: true)
        if try kind(parent) == .missing, !create { return nil }
        try directory(parent, create: create)
        let result = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        if try kind(result) == .missing, !create { return nil }
        try directory(result, create: create)
        return result
    }
    static func prune(_ directory: URL, keeping name: String,
                      ownsRevision: (String) -> Bool = isEditedRevision) throws {
        let names = try ownedFiles(directory, ownsRevision: ownsRevision)
        for candidate in names where candidate != name {
            guard Darwin.unlink(directory.appendingPathComponent(candidate).path) == 0 else { throw failure("无法清理旧编辑缩略图") }
        }
        try syncDirectory(directory)
    }

    static func removeCacheDirectory(_ directory: URL, ownsRevision: (String) -> Bool) throws {
        let names = try ownedFiles(directory, ownsRevision: ownsRevision)
        for name in names {
            guard Darwin.unlink(directory.appendingPathComponent(name).path) == 0 else { throw failure("无法清理编辑缩略图") }
        }
        try syncDirectory(directory)
        guard Darwin.rmdir(directory.path) == 0 else { throw failure("无法清理编辑缩略图目录") }
        try syncDirectory(directory.deletingLastPathComponent())
    }

    static func isEditedRevision(_ name: String) -> Bool {
        let key = name.dropLast(4)
        return name.hasSuffix(".jpg") && key.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func ownedFiles(_ directory: URL, ownsRevision: (String) -> Bool) throws -> [String] {
        try self.directory(directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for name in names {
            let pending = name.hasPrefix(".pending-") && UUID(uuidString: String(name.dropFirst(".pending-".count))) != nil
            guard ownsRevision(name) || pending, try kind(directory.appendingPathComponent(name)) == .file else {
                throw message("编辑缩略图目录含未知文件或符号链接，未清理。")
            }
        }
        return names
    }
    private static func directory(_ url: URL, create: Bool = false) throws {
        if try kind(url) == .missing, create {
            guard Darwin.mkdir(url.path, S_IRWXU) == 0 else { throw failure("无法创建编辑缩略图目录") }
            try syncDirectory(url.deletingLastPathComponent())
        }
        guard try kind(url) == .directory else { throw message("编辑缩略图目录无效或为符号链接。") }
    }
    private static func kind(_ url: URL) throws -> Kind {
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            if errno == ENOENT { return .missing }
            throw failure("无法检查编辑缩略图路径")
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: throw message("编辑缩略图路径含符号链接或非普通文件。")
        }
    }
    private static func sync(_ descriptor: Int32) throws {
        while Darwin.fsync(descriptor) != 0 { if errno != EINTR { throw failure("编辑缩略图同步失败") } }
    }
    static func syncDirectory(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure("无法同步编辑缩略图目录") }
        defer { Darwin.close(descriptor) }
        try sync(descriptor)
    }
    private static func message(_ text: String) -> MobileThumbnailStoreError { .message(text) }
    private static func failure(_ action: String) -> MobileThumbnailStoreError {
        let code = errno
        return message("\(action)：\(String(cString: strerror(code)))（\(code)）。")
    }
}
