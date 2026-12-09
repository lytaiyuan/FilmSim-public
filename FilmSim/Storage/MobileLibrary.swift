import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreImage

struct MobilePhoto: Identifiable, Codable, Sendable, Equatable {
    var id: UUID
    var filename: String
    var relativeSource: String
    var width: Int
    var height: Int
    var isRAW: Bool
    var isFavorite = false
    var edit = MobileEdit()
    var capturedAt: Date?
    var captureMetadata: MobileCaptureMetadata? = nil
    /// Actual successful addition to this library. Legacy rows keep nil:
    /// neither EXIF nor a copied file's birth time establishes import time.
    var addedAt: Date? = nil
    var sourceURL: URL { MobileLibrary.folder.appendingPathComponent(relativeSource) }
    var thumbnailURL: URL { MobileLibrary.folder.appendingPathComponent("Thumbnails/\(id.uuidString).jpg") }
}

/// The single index cannot be recreated silently: an unreadable or missing
/// index next to surviving originals needs an explicit rebuild decision.
enum MobileLibraryIndexError: LocalizedError {
    case missingWithOriginals(count: Int)
    var errorDescription: String? {
        switch self {
        case .missingWithOriginals(let count):
            "照片库索引缺失或损坏，但仍有 \(count) 个原片文件。请重建照片库索引以继续使用。"
        }
    }
}

enum MobileLibrary {
    static let indexName = "library.json"
    static let indexBackupName = "library.json.bak"
    static let rawExtensions: Set<String> = ["nef","arw","dng","cr2","cr3","raf","rw2","orf","pef","srw","3fr","iiq"]
    static let imageExtensions = rawExtensions.union(["tif","tiff","png","jpg","jpeg","heic","heif"])
    static var folder: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = [arguments.firstIndex(of: "--raw-matrix"), arguments.firstIndex(of: "--filmsim-raw-matrix")]
            .compactMap({ $0 }).first, flag+1 < arguments.count {
            let name = arguments[flag+1]
            guard name == "FilmSimRawMatrix" else { preconditionFailure("Invalid raw matrix experiment name") }
            return documents.appendingPathComponent(name, isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-raw-memory-experiment"), flag+1 < arguments.count {
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimRawMemoryExperiment-"), !name.contains("/"), !name.contains("..") else {
                preconditionFailure("Invalid raw memory experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-editor-experiment"), flag+1 < arguments.count {
            let name = arguments[flag+1]
            if name.hasPrefix("FilmSimExportExperiment-"), !name.contains("/"), !name.contains("..") {
                return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
            }
        }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        // Isolated picture-frame end-to-end experiment (Tools/check-frame-simulator.py).
        // The launch name is FilmSimFrameExperiment-<uuid>; Documents/<name>/Library
        // holds the imported fixture so no real library or Photos data is touched.
        if let flag = arguments.firstIndex(of: "--filmsim-frame-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Frame experiments require an isolated Simulator directory")
            }
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimFrameExperiment-"), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst("FilmSimFrameExperiment-".count))) != nil else {
                preconditionFailure("Invalid isolated frame experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-capture-review-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Capture review tests require an isolated Simulator directory")
            }
            let name = arguments[flag+1], prefix = "FilmSimCameraReviewExperiment-"
            guard name.hasPrefix(prefix), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else {
                preconditionFailure("Invalid isolated capture review experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-thumbnail-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Thumbnail tests require an isolated Simulator directory")
            }
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimThumbnailExperiment-"), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst("FilmSimThumbnailExperiment-".count))) != nil else {
                preconditionFailure("Invalid isolated thumbnail experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-library-order-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Library ordering tests require an isolated Simulator directory")
            }
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimLibraryOrderExperiment-"), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst("FilmSimLibraryOrderExperiment-".count))) != nil else {
                preconditionFailure("Invalid isolated library ordering experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-capture-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Capture tests require an isolated Simulator directory")
            }
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimCaptureExperiment-"), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst("FilmSimCaptureExperiment-".count))) != nil else {
                preconditionFailure("Invalid isolated capture experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        if let flag = arguments.firstIndex(of: "--filmsim-library-deletion-experiment") {
            guard flag+1 < arguments.count, documents.path.contains("CoreSimulator") else {
                preconditionFailure("Library deletion tests require an isolated Simulator directory")
            }
            let name = arguments[flag+1]
            guard name.hasPrefix("FilmSimLibraryDeletionExperiment-"), !name.contains("/"), !name.contains("..") else {
                preconditionFailure("Invalid isolated library deletion experiment name")
            }
            return documents.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        }
        #endif
        return documents.appendingPathComponent("FilmSim", isDirectory: true)
    }
    static var scratch: URL { FileManager.default.temporaryDirectory.appendingPathComponent("FilmSim", isDirectory: true) }
    static func prepare(root: URL = folder) throws {
        for path in [root, root.appendingPathComponent("Originals"), root.appendingPathComponent("Thumbnails"), root.appendingPathComponent("Exports"), scratch] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }
    static func load(root: URL = folder) throws -> [MobilePhoto] {
        try prepare(root: root)
        try MobileLibraryDeletion.recover(root: root)
        let url = root.appendingPathComponent(indexName)
        let backup = root.appendingPathComponent(indexBackupName)
        // Restore a missing/corrupt primary from the last good copy before camera
        // recovery, so a committed journal is not blocked by an absent index.
        if (try? decodeIndex(url)) == nil, let recovered = try? decodeIndex(backup) {
            try? writeIndex(recovered, root: root)
        }
        try MobileCaptureStore.recover(root: root)
        if let stored = try? decodeIndex(url) { return stored }
        let originals = originalFileCount(root: root)
        // A truly empty library (fresh install, all photos deleted) has no index
        // and no originals. Anything else must never be published as an empty,
        // writable snapshot.
        guard originals == 0 else { throw MobileLibraryIndexError.missingWithOriginals(count: originals) }
        return []
    }

    /// Rebuild the index from the originals directory after explicit user
    /// confirmation. Derived edits and add order are not recoverable, so the
    /// rebuilt rows keep default edits and nil addedAt (legacy ordering).
    static func rebuildIndex(root: URL = folder) throws -> [MobilePhoto] {
        try prepare(root: root)
        try MobileLibraryDeletion.recover(root: root)
        let originals = root.appendingPathComponent("Originals")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: originals.path)) ?? []
        var photos: [MobilePhoto] = []
        var seen = Set<UUID>()
        for name in names.sorted() {
            let url = originals.appendingPathComponent(name)
            guard let photo = rebuiltPhoto(name: name, url: url), seen.insert(photo.id).inserted else { continue }
            photos.append(photo)
        }
        photos.sort { lhs, rhs in
            (lhs.capturedAt ?? .distantPast) < (rhs.capturedAt ?? .distantPast)
        }
        try writeIndex(photos, root: root)
        // The rebuilt index is authoritative; a camera inbox failure must not undo
        // it. A confirmed capture retries on the next ordinary load.
        try? MobileCaptureStore.recover(root: root)
        return photos
    }

    private static func rebuiltPhoto(name: String, url: URL) -> MobilePhoto? {
        let ns = name as NSString
        let ext = ns.pathExtension.lowercased()
        guard imageExtensions.contains(ext), let id = UUID(uuidString: ns.deletingPathExtension),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        var width = 0, height = 0
        let isRAW = rawExtensions.contains(ext)
        if isRAW {
            if let size = try? rawPixelSize(url) { width = size.width; height = size.height }
        }
        if width <= 0 || height <= 0 {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let h = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  w.intValue > 0, h.intValue > 0 else { return nil }
            width = w.intValue; height = h.intValue
        }
        let created = (try? FileManager.default.attributesOfItem(atPath: url.path)[.creationDate]) as? Date
        return MobilePhoto(id: id, filename: "Recovered_\(id.uuidString.prefix(8)).\(ext)",
            relativeSource: "Originals/\(name)", width: width, height: height, isRAW: isRAW,
            edit: MobileEdit(), capturedAt: created, captureMetadata: nil, addedAt: nil)
    }

    static func save(_ photos: [MobilePhoto], root: URL = folder) throws {
        try prepare(root: root)
        try MobileLibraryDeletion.recover(root: root)
        try writeIndex(photos, root: root)
    }

    private static func writeIndex(_ photos: [MobilePhoto], root: URL) throws {
        let data = try JSONEncoder().encode(photos)
        try data.write(to: root.appendingPathComponent(indexName), options: .atomic)
        // The backup is best effort: a failed backup write must not fail a save
        // whose authoritative index already landed.
        do { try data.write(to: root.appendingPathComponent(indexBackupName), options: .atomic) }
        catch { print("FilmSim library: backup write deferred: \(error.localizedDescription)") }
    }

    private static func decodeIndex(_ url: URL) throws -> [MobilePhoto]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode([MobilePhoto].self, from: Data(contentsOf: url))
    }

    private static func originalFileCount(root: URL) -> Int {
        let originals = root.appendingPathComponent("Originals")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: originals.path) else { return 0 }
        return names.filter { name in
            let ns = name as NSString
            return imageExtensions.contains(ns.pathExtension.lowercased()) &&
                UUID(uuidString: ns.deletingPathExtension) != nil
        }.count
    }
    /// Display order only. The backing array retains append order for ordered
    /// selection/export and provides the truthful fallback for old records.
    static func newestAddedFirst(_ photos: [MobilePhoto]) -> [MobilePhoto] {
        photos.enumerated().sorted { lhs, rhs in
            let left = lhs.element.addedAt.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
            let right = rhs.element.addedAt.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
            switch (left, right) {
            case let (.some(a), .some(b)) where a != b: return a > b
            case (.some, .none): return true
            case (.none, .some): return false
            default: return lhs.offset > rhs.offset
            }
        }.map(\.element)
    }
    /// ImageIO may describe a RAW's embedded JPEG (ARW/DJI DNG in particular).
    /// Native dimensions come from the RAW decoder without demosaicing pixels.
    static func rawPixelSize(_ input: URL) throws -> (width: Int, height: Int) {
        guard let filter = CIRAWFilter(imageURL: input) else {
            throw MobileFailure.message("系统暂不支持此相机的 RAW 文件。")
        }
        let size = filter.nativeSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              size.width <= 65535, size.height <= 65535 else {
            throw MobileFailure.message("RAW 照片尺寸无效。")
        }
        let orientation = filter.orientation.rawValue
        let swap = orientation >= 5 && orientation <= 8
        return swap ? (Int(size.height), Int(size.width)) : (Int(size.width), Int(size.height))
    }
    /// Called on the render actor, one file at a time; no full-resolution Data or UIImage.
    static func importFile(_ input: URL, root: URL = folder) throws -> MobilePhoto {
        try prepare(root: root)
        let scoped = input.startAccessingSecurityScopedResource()
        defer { if scoped { input.stopAccessingSecurityScopedResource() } }
        let ext = input.pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { throw MobileFailure.message("不支持 \(ext.uppercased()) 格式。") }
        guard let source = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw MobileFailure.message("无法读取照片 \(input.lastPathComponent)。")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let isRAW = rawExtensions.contains(ext)
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let swap = orientation >= 5 && orientation <= 8
        let dimensions: (width: Int, height: Int)
        if isRAW { dimensions = try rawPixelSize(input) }
        else {
            guard let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else {
                throw MobileFailure.message("无法读取照片尺寸。")
            }
            dimensions = swap ? (h, w) : (w, h)
        }
        let id = UUID(), relative = "Originals/\(id.uuidString).\(ext)"
        let destination = root.appendingPathComponent(relative)
        try FileManager.default.copyItem(at: input, to: destination)
        do {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 480,
                kCGImageSourceShouldCacheImmediately: true]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let writer = CGImageDestinationCreateWithURL(root.appendingPathComponent("Thumbnails/\(id.uuidString).jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw MobileFailure.message("无法创建照片缩略图。")
            }
            CGImageDestinationAddImage(writer, thumb, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw MobileFailure.message("无法保存照片缩略图。") }
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let dateString = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            return MobilePhoto(id: id, filename: input.lastPathComponent, relativeSource: relative,
                               width: dimensions.width, height: dimensions.height,
                               isRAW: isRAW, capturedAt: dateString.flatMap(formatter.date(from:)), addedAt: Date())
        } catch {
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: root.appendingPathComponent("Thumbnails/\(id.uuidString).jpg"))
            throw error
        }
    }
}
