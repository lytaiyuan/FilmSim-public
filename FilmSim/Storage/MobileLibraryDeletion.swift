import Foundation
import CryptoKit
import Darwin

enum MobileLibraryDeletionError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let value): return value } }
}

/// App-copy deletion only. Call on the same serial owner as library saves,
/// after cancelling pending save snapshots; recover before loading metadata.
enum MobileLibraryDeletion {
    enum Checkpoint { case prepared, staged(Int), beforeMetadataCommit, committed }
    private static let lock = NSLock()
    private static let transactionDirectory = ".DeletionTransactions"
    private static let manifestName = "manifest.json"

    static func delete(photos: [MobilePhoto], ids: Set<UUID>, root: URL = MobileLibrary.folder,
                       checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> [MobilePhoto] {
        lock.lock(); defer { lock.unlock() }
        let root = try checkedRoot(root, missingAllowed: false)
        try recoverUnlocked(root: root)
        let selected = photos.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return photos }
        let removedIDs = Set(selected.map(\.id))
        let remaining = photos.filter { !removedIDs.contains($0.id) }
        let metadata = root.appendingPathComponent("library.json")
        let before = try metadataBytes(metadata)
        let after = try JSONEncoder().encode(remaining)
        var entries: [Entry] = []
        var planned = Set<String>()
        for photo in selected {
            guard photo.relativeSource.hasPrefix("Originals/") else {
                throw MobileLibraryDeletionError.message("原片副本路径超出 App 图库，未删除文件。")
            }
            try validate(relative: photo.relativeSource, id: photo.id)
            for relative in [photo.relativeSource, "Thumbnails/\(photo.id.uuidString).jpg"] where planned.insert(relative).inserted {
                try validateFile(root.appendingPathComponent(relative), parent: root.appendingPathComponent(relative).deletingLastPathComponent())
                entries.append(Entry(id: photo.id, relative: relative, stagedName: UUID().uuidString + ".payload"))
            }
        }
        let parent = root.appendingPathComponent(transactionDirectory, isDirectory: true)
        try directory(parent, create: true)
        let identifier = UUID()
        let transaction = parent.appendingPathComponent(identifier.uuidString, isDirectory: true)
        guard Darwin.mkdir(transaction.path, S_IRWXU) == 0 else { throw failure("无法创建删除事务") }
        let manifest = Manifest(version: 1, identifier: identifier, removedIDs: Array(removedIDs),
            beforeMetadata: before, beforeDigest: before.map(digest), afterDigest: digest(after), entries: entries)
        var committed = false
        do {
            try atomicWrite(JSONEncoder().encode(manifest), to: transaction.appendingPathComponent(manifestName))
            try syncDirectory(transaction); try syncDirectory(parent); try syncDirectory(root)
            try checkpoint?(.prepared)
            var moved = 0
            for entry in entries {
                let source = root.appendingPathComponent(entry.relative)
                try validateFile(source, parent: source.deletingLastPathComponent())
                if try kind(source) == .missing { continue } // A ghost record is removable.
                try move(source, to: transaction.appendingPathComponent(entry.stagedName))
                moved += 1; try checkpoint?(.staged(moved))
            }
            for name in ["Originals", "Thumbnails"] {
                let url = root.appendingPathComponent(name)
                if try kind(url) != .missing { try syncDirectory(url) }
            }
            try syncDirectory(transaction)
            try checkpoint?(.beforeMetadataCommit)
            _ = try checkedRoot(root, missingAllowed: false)
            _ = try metadataBytes(metadata) // Recheck a replaced metadata symlink.
            // The only commit point: the old JSON remains intact until rename.
            try atomicWrite(after, to: metadata, temporaryDirectory: transaction)
            committed = true
            removeEditedThumbnails(ids: removedIDs, root: root)
            try syncDirectory(root)
            try checkpoint?(.committed)
            try cleanup(transaction: transaction, manifest: manifest)
            return remaining
        } catch {
            if committed {
                // UI must adopt remaining even when physical cleanup is deferred.
                // The journal decides cleanup vs restoration at the next load.
                print("FilmSim library deletion: committed; cleanup deferred: \(error.localizedDescription)")
                return remaining
            }
            do {
                try rollback(root: root, transaction: transaction, manifest: manifest)
                try cleanup(transaction: transaction, manifest: manifest)
            } catch let recoveryError {
                throw MobileLibraryDeletionError.message("删除未完成，原片副本已保留在恢复事务中。请重试或重新打开 App：\(recoveryError.localizedDescription)")
            }
            throw error
        }
    }

    static func recover(root: URL = MobileLibrary.folder) throws {
        lock.lock(); defer { lock.unlock() }
        let root = try checkedRoot(root, missingAllowed: true)
        if try kind(root) == .missing { return }
        try recoverUnlocked(root: root)
    }

    private struct Entry: Codable {
        let id: UUID
        let relative: String
        let stagedName: String
    }
    private struct Manifest: Codable {
        let version: Int
        let identifier: UUID
        let removedIDs: [UUID]
        let beforeMetadata: Data?
        let beforeDigest: String?
        let afterDigest: String
        let entries: [Entry]
    }
    private enum Kind { case missing, file, directory }

    private static func recoverUnlocked(root: URL) throws {
        let parent = root.appendingPathComponent(transactionDirectory, isDirectory: true)
        if try kind(parent) == .missing { return }
        try directory(parent)
        let transactions = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for transaction in transactions {
            guard let identifier = UUID(uuidString: transaction.lastPathComponent) else {
                throw MobileLibraryDeletionError.message("删除恢复目录含未知文件，已停止操作。")
            }
            try directory(transaction)
            let manifestURL = transaction.appendingPathComponent(manifestName)
            if try kind(manifestURL) == .missing {
                // A crash before journal publication or after final cleanup.
                let names = try FileManager.default.contentsOfDirectory(atPath: transaction.path)
                for name in names {
                    guard isPendingName(name) else { throw MobileLibraryDeletionError.message("删除恢复日志缺失，文件已保留。") }
                    try unlinkFile(transaction.appendingPathComponent(name))
                }
                try removeEmptyDirectory(transaction); try syncDirectory(parent)
                continue
            }
            guard try kind(manifestURL) == .file else { throw MobileLibraryDeletionError.message("删除恢复日志不是普通文件。") }
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            try validate(manifest: manifest, identifier: identifier)
            let current = try metadataBytes(root.appendingPathComponent("library.json"))
            let isCommitted: Bool
            if current.map(digest) == manifest.afterDigest { isCommitted = true }
            else if current.map(digest) == manifest.beforeDigest { isCommitted = false }
            else if let current {
                let records = try JSONDecoder().decode([MobilePhoto].self, from: current)
                let present = Set(records.map(\.id)).intersection(manifest.removedIDs)
                if present.isEmpty { isCommitted = true }
                else if present == Set(manifest.removedIDs) { isCommitted = false }
                else { throw MobileLibraryDeletionError.message("删除恢复记录与图库不一致，原片副本已保留。") }
            } else { isCommitted = false }
            if !isCommitted {
                // If metadata itself vanished, the journal carries its exact
                // prior bytes. Never overwrite a newer valid library snapshot.
                if current == nil, let previous = manifest.beforeMetadata {
                    try atomicWrite(previous, to: root.appendingPathComponent("library.json"), temporaryDirectory: transaction)
                    try syncDirectory(root)
                }
                try rollback(root: root, transaction: transaction, manifest: manifest)
            }
            if isCommitted {
                removeEditedThumbnails(ids: Set(manifest.removedIDs), root: root)
                do { try cleanup(transaction: transaction, manifest: manifest) }
                catch { print("FilmSim library deletion recovery: committed cleanup deferred: \(error.localizedDescription)") }
            } else { try cleanup(transaction: transaction, manifest: manifest) }
        }
    }

    private static func removeEditedThumbnails(ids: Set<UUID>, root: URL) {
        MobileEditorSnapshotStore.remove(ids: ids, root: root)
        do { try MobileThumbnailStore.remove(ids: ids, root: root) }
        catch { print("FilmSim library deletion: derived thumbnail cleanup deferred: \(error.localizedDescription)") }
    }

    private static func validate(manifest: Manifest, identifier: UUID) throws {
        guard manifest.version == 1, manifest.identifier == identifier,
              !manifest.removedIDs.isEmpty, Set(manifest.removedIDs).count == manifest.removedIDs.count,
              manifest.beforeMetadata.map(digest) == manifest.beforeDigest,
              manifest.afterDigest.count == 64 else { throw MobileLibraryDeletionError.message("删除恢复日志无效，文件已保留。") }
        var sourceNames = Set<String>(), stagedNames = Set<String>()
        for entry in manifest.entries {
            guard manifest.removedIDs.contains(entry.id), sourceNames.insert(entry.relative).inserted,
                  stagedNames.insert(entry.stagedName).inserted, entry.stagedName.hasSuffix(".payload"),
                  UUID(uuidString: String(entry.stagedName.dropLast(".payload".count))) != nil else {
                throw MobileLibraryDeletionError.message("删除恢复路径无效，文件已保留。")
            }
            try validate(relative: entry.relative, id: entry.id)
        }
    }

    private static func validate(relative: String, id: UUID) throws {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw MobileLibraryDeletionError.message("原片副本路径超出 App 图库，未删除文件。") }
        let file = String(parts[1]) as NSString
        let ext = file.pathExtension.lowercased()
        guard UUID(uuidString: file.deletingPathExtension) == id,
              (parts[0] == "Originals" && MobileLibrary.imageExtensions.contains(ext)) ||
              (parts[0] == "Thumbnails" && String(parts[1]) == id.uuidString + ".jpg") else {
            throw MobileLibraryDeletionError.message("照片文件与图库标识不一致，未删除文件。")
        }
    }

    private static func rollback(root: URL, transaction: URL, manifest: Manifest) throws {
        try directory(transaction)
        for entry in manifest.entries.reversed() {
            let staged = transaction.appendingPathComponent(entry.stagedName)
            if try kind(staged) == .missing { continue }
            guard try kind(staged) == .file else { throw MobileLibraryDeletionError.message("恢复副本不是普通文件。") }
            let original = root.appendingPathComponent(entry.relative)
            try directory(original.deletingLastPathComponent(), create: true)
            try validateFile(original, parent: original.deletingLastPathComponent())
            guard try kind(original) == .missing else { throw MobileLibraryDeletionError.message("恢复位置已有文件，未覆盖原片。") }
            try move(staged, to: original)
        }
        for name in ["Originals", "Thumbnails"] {
            let url = root.appendingPathComponent(name)
            if try kind(url) != .missing { try syncDirectory(url) }
        }
        try syncDirectory(transaction)
    }

    private static func cleanup(transaction: URL, manifest: Manifest) throws {
        try directory(transaction)
        let allowed = Set(manifest.entries.map(\.stagedName)).union([manifestName])
        let names = try FileManager.default.contentsOfDirectory(atPath: transaction.path)
        guard names.allSatisfy({ allowed.contains($0) || isPendingName($0) }) else {
            throw MobileLibraryDeletionError.message("删除事务含未知文件，已保留等待恢复。")
        }
        // Check everything before unlinking anything; never recurse into an
        // unexpected directory or follow a symlink in a recovery folder.
        for name in names { guard try kind(transaction.appendingPathComponent(name)) == .file else { throw MobileLibraryDeletionError.message("删除事务文件类型异常。") } }
        for name in names where name != manifestName { try unlinkFile(transaction.appendingPathComponent(name)) }
        try syncDirectory(transaction)
        if try kind(transaction.appendingPathComponent(manifestName)) != .missing {
            try unlinkFile(transaction.appendingPathComponent(manifestName))
        }
        try syncDirectory(transaction)
        try removeEmptyDirectory(transaction)
        try syncDirectory(transaction.deletingLastPathComponent())
    }

    private static func checkedRoot(_ value: URL, missingAllowed: Bool) throws -> URL {
        guard value.isFileURL else { throw MobileLibraryDeletionError.message("图库必须位于 App 本地文件夹。") }
        let root = value.standardizedFileURL
        let type = try kind(root)
        guard type == .directory || (missingAllowed && type == .missing) else { throw MobileLibraryDeletionError.message("图库文件夹无效。") }
        return root
    }
    private static func validateFile(_ url: URL, parent: URL) throws {
        let parentKind = try kind(parent)
        guard parentKind == .directory || parentKind == .missing else { throw MobileLibraryDeletionError.message("照片副本目录无效。") }
        let type = try kind(url)
        guard type == .file || type == .missing else { throw MobileLibraryDeletionError.message("照片副本不是普通文件，未删除。") }
    }
    private static func directory(_ url: URL, create: Bool = false) throws {
        if try kind(url) == .missing, create {
            guard Darwin.mkdir(url.path, S_IRWXU) == 0 else { throw failure("无法创建图库恢复目录") }
        }
        guard try kind(url) == .directory else { throw MobileLibraryDeletionError.message("图库目录无效或为符号链接。") }
    }
    private static func kind(_ url: URL) throws -> Kind {
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            if errno == ENOENT { return .missing }
            throw failure("无法检查图库文件")
        }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFREG { return .file }
        if mode == S_IFDIR { return .directory }
        throw MobileLibraryDeletionError.message("图库路径含符号链接或非普通文件，未删除。")
    }
    private static func metadataBytes(_ url: URL) throws -> Data? {
        let type = try kind(url)
        if type == .missing { return nil }
        guard type == .file else { throw MobileLibraryDeletionError.message("图库记录不是普通文件。") }
        return try Data(contentsOf: url)
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func move(_ from: URL, to: URL) throws {
        guard from.path.withCString({ source in to.path.withCString { Darwin.renamex_np(source, $0, UInt32(RENAME_EXCL)) } }) == 0 else {
            throw failure("无法移动照片副本")
        }
    }
    private static func atomicWrite(_ data: Data, to destination: URL, temporaryDirectory: URL? = nil) throws {
        let temporary = (temporaryDirectory ?? destination.deletingLastPathComponent()).appendingPathComponent(".metadata.pending-" + UUID().uuidString)
        var descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw failure("无法创建图库记录临时文件") }
        defer { if descriptor >= 0 { Darwin.close(descriptor) }; _ = Darwin.unlink(temporary.path) }
        try data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: done), bytes.count-done)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw failure("图库记录写入失败") }
                done += count
            }
        }
        while Darwin.fsync(descriptor) != 0 { if errno != EINTR { throw failure("图库记录同步失败") } }
        let old = descriptor; descriptor = -1
        guard Darwin.close(old) == 0 else { throw failure("无法完成图库记录") }
        guard Darwin.rename(temporary.path, destination.path) == 0 else { throw failure("无法提交图库记录") }
    }
    private static func syncDirectory(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard descriptor >= 0 else { throw failure("无法打开图库事务目录") }
        defer { Darwin.close(descriptor) }
        while Darwin.fsync(descriptor) != 0 { if errno != EINTR { throw failure("图库事务目录同步失败") } }
    }
    private static func unlinkFile(_ url: URL) throws {
        guard try kind(url) == .file else { throw MobileLibraryDeletionError.message("删除事务文件类型异常。") }
        guard Darwin.unlink(url.path) == 0 else { throw failure("无法清理照片副本") }
    }
    private static func removeEmptyDirectory(_ url: URL) throws {
        guard Darwin.rmdir(url.path) == 0 else { throw failure("无法清理图库事务目录") }
    }
    private static func isPendingName(_ value: String) -> Bool {
        let prefix = ".metadata.pending-"
        return value.hasPrefix(prefix) && UUID(uuidString: String(value.dropFirst(prefix.count))) != nil
    }
    private static func failure(_ action: String) -> MobileLibraryDeletionError {
        let code = errno
        return .message("\(action)：\(String(cString: strerror(code)))（\(code)）。")
    }
}
