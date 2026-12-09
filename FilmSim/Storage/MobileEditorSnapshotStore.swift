import Foundation
import CoreGraphics

/// Bounded editor previews. The developed picture follows the gallery edit key.
/// The comparison picture is tied to the stored original and has its own version.
enum MobileEditorSnapshotStore {
    enum Kind: CaseIterable {
        case edited, frameBase, original

        var directoryName: String {
            switch self {
            case .edited: "EditorSnapshots"
            case .frameBase: "FrameBaseSnapshots"
            case .original: "OriginalSnapshots"
            }
        }

        private static let originalFilename = "source-v1.jpg"

        func filename(for photo: MobilePhoto, timeZone: TimeZone) throws -> String {
            switch self {
            case .edited:
                return try MobileThumbnailStore.key(for: photo, timeZone: timeZone) + ".jpg"
            case .frameBase:
                // The developed photo identity excludes the mount: a frame
                // change must not invalidate the base this cache exists for.
                var copy = photo
                copy.edit.pictureFrame = nil
                return try MobileThumbnailStore.key(for: copy, timeZone: timeZone) + ".jpg"
            case .original:
                return Self.originalFilename
            }
        }

        func ownsRevision(_ name: String) -> Bool {
            switch self {
            case .edited, .frameBase: return MobileThumbnailStore.isEditedRevision(name)
            case .original: return name == Self.originalFilename
            }
        }
    }

    static let maximumPixelDimension = 1536
    static let maximumJPEGByteCount = 8*1024*1024
    private static let lock = NSLock()

    static func url(for photo: MobilePhoto, kind: Kind = .edited, timeZone: TimeZone = .current,
                    root: URL = MobileLibrary.folder) throws -> URL {
        guard root.isFileURL else { throw failure("预览快照缓存必须位于本地图库。") }
        return root.standardizedFileURL
            .appendingPathComponent(kind.directoryName, isDirectory: true)
            .appendingPathComponent(photo.id.uuidString, isDirectory: true)
            .appendingPathComponent(try kind.filename(for: photo, timeZone: timeZone))
    }

    static func existing(for photo: MobilePhoto, kind: Kind = .edited, timeZone: TimeZone = .current,
                         root: URL = MobileLibrary.folder) throws -> URL? {
        let target = try url(for: photo, kind: kind, timeZone: timeZone, root: root)
        lock.lock(); defer { lock.unlock() }
        guard try MobileThumbnailStore.prepare(root: root, id: photo.id, directoryName: kind.directoryName, create: false) != nil,
              try image(at: target) != nil else { return nil }
        return target
    }

    static func image(for photo: MobilePhoto, kind: Kind = .edited, timeZone: TimeZone = .current,
                      root: URL = MobileLibrary.folder) -> CGImage? {
        guard let target = try? url(for: photo, kind: kind, timeZone: timeZone, root: root) else { return nil }
        guard let data = try? readSnapshot(at: target, for: photo, kind: kind, root: root) else { return nil }
        return decodeJPEG(data)
    }

    private static func readSnapshot(at target: URL, for photo: MobilePhoto, kind: Kind, root: URL) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard try MobileThumbnailStore.prepare(root: root, id: photo.id, directoryName: kind.directoryName, create: false) != nil else { return nil }
        return try MobileThumbnailStore.readBounded(target, maximumJPEGByteCount: maximumJPEGByteCount)
    }

    @discardableResult
    static func publish(_ data: Data, for photo: MobilePhoto, kind: Kind = .edited, timeZone: TimeZone = .current,
                        root: URL = MobileLibrary.folder) throws -> URL {
        guard decodeJPEG(data) != nil else { throw failure("预览快照不是完整的限定 JPEG。") }
        let target = try url(for: photo, kind: kind, timeZone: timeZone, root: root)
        lock.lock(); defer { lock.unlock() }
        guard let directory = try MobileThumbnailStore.prepare(root: root, id: photo.id, directoryName: kind.directoryName, create: true) else {
            throw failure("无法创建预览快照目录。")
        }
        if kind == .original, try image(at: target) != nil { return target }
        let temporary = directory.appendingPathComponent(".pending-" + UUID().uuidString)
        try MobileThumbnailStore.writeAtomically(data, to: target, temporary: temporary)
        do {
            try MobileThumbnailStore.syncDirectory(directory)
            try MobileThumbnailStore.prune(directory, keeping: target.lastPathComponent, ownsRevision: kind.ownsRevision)
        } catch {
            print("FilmSim editor snapshot: published; cleanup deferred: \(error.localizedDescription)")
        }
        return target
    }

    static func remove(ids: Set<UUID>, root: URL = MobileLibrary.folder) {
        lock.lock(); defer { lock.unlock() }
        for kind in Kind.allCases {
            for id in ids {
                do {
                    guard let directory = try MobileThumbnailStore.prepare(root: root, id: id, directoryName: kind.directoryName, create: false) else { continue }
                    try MobileThumbnailStore.removeCacheDirectory(directory, ownsRevision: kind.ownsRevision)
                } catch {
                    print("FilmSim editor snapshot: cleanup deferred: \(error.localizedDescription)")
                }
            }
        }
    }

    private static func image(at target: URL) throws -> CGImage? {
        guard let data = try MobileThumbnailStore.readBounded(target, maximumJPEGByteCount: maximumJPEGByteCount) else { return nil }
        return decodeJPEG(data)
    }

    private static func decodeJPEG(_ data: Data) -> CGImage? {
        MobileThumbnailStore.decodeJPEG(data, maximumPixelDimension: maximumPixelDimension,
                                        maximumJPEGByteCount: maximumJPEGByteCount)
    }

    private static func failure(_ text: String) -> MobileFailure { .message(text) }
}
