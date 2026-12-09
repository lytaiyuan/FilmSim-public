import Foundation
import Darwin

/// Owns only a newly created sibling. Existing destinations are never replaced.
final class AtomicExportFile {
    let temporaryURL: URL
    private let destination: URL
    private var descriptor: Int32
    private var committed = false

    init(destination: URL) throws {
        guard destination.isFileURL else {
            throw NativeExportError.io("导出位置必须是本地文件夹。")
        }
        var existing = stat()
        if destination.path.withCString({ Darwin.lstat($0, &existing) }) == 0 {
            throw NativeExportError.fileExists
        }
        self.destination = destination
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        temporaryURL = folder.appendingPathComponent(".\(destination.lastPathComponent).partial-\(UUID().uuidString)")
        descriptor = temporaryURL.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { throw NativeExportError.io("无法创建导出临时文件。") }
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
        if !committed { temporaryURL.path.withCString { _ = Darwin.unlink($0) } }
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { try write($0) }
    }

    /// Borrowed by the sequential JPEG destination. The encoder never closes
    /// this descriptor; this owner still controls sync, publication and cleanup.
    func borrowedDescriptor() throws -> Int32 {
        guard descriptor >= 0 else { throw NativeExportError.io("导出文件已关闭。") }
        return descriptor
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        guard descriptor >= 0 else { throw NativeExportError.io("导出文件已关闭。") }
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw NativeExportError.io("导出写入失败，可能没有足够的存储空间。") }
            offset += count
        }
    }

    /// ImageIO opens the URL itself. Close our initial empty descriptor first.
    func closeForEncoder() throws {
        guard descriptor >= 0 else { return }
        let old = descriptor
        descriptor = -1
        guard Darwin.close(old) == 0 else { throw NativeExportError.io("无法关闭导出临时文件。") }
    }

    func commit(checkCancellation: @Sendable () throws -> Void = {}) throws -> URL {
        try closeForEncoder()
        let syncDescriptor = temporaryURL.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC) }
        guard syncDescriptor >= 0 else { throw NativeExportError.io("导出临时文件不存在。") }
        let syncResult = Darwin.fsync(syncDescriptor)
        Darwin.close(syncDescriptor)
        guard syncResult == 0 else { throw NativeExportError.io("无法完成导出文件写入。") }
        // fsync can block while a pressure monitor cancels the job. The
        // publication decision is made after it returns, just before rename.
        try Task.checkCancellation()
        try checkCancellation()
        let result = temporaryURL.path.withCString { source in
            destination.path.withCString { target in
                Darwin.renamex_np(source, target, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            if errno == EEXIST { throw NativeExportError.fileExists }
            throw NativeExportError.io("无法保存导出文件。")
        }
        committed = true
        return destination
    }
}
