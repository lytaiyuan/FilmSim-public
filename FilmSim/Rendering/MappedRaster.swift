import Foundation
import Metal
import Darwin

/// File-backed, page-aligned raster. The Metal buffer borrows the mapping;
/// all submitted commands must finish before this owner is released.
final class MappedRaster {
    let url: URL
    let pointer: UnsafeMutableRawPointer
    let length: Int
    private let metalStorage: MTLBuffer?
    private let descriptor: Int32

    init(device: MTLDevice, byteCount: Int, gpuVisible: Bool = true) throws {
        guard byteCount > 0 else { throw MobileFailure.message("像素缓冲区为空。") }
        let page = Int(getpagesize())
        let rounded = byteCount.addingReportingOverflow(page-1)
        guard !rounded.overflow else { throw MobileFailure.message("照片尺寸超出范围。") }
        length = rounded.partialValue / page * page
        guard !gpuVisible || length <= device.maxBufferLength else { throw MobileFailure.message("此照片超过当前 GPU 的单缓冲区上限。请选择较小尺寸。") }
        try MobileLibrary.prepare()
        url = MobileLibrary.scratch.appendingPathComponent(UUID().uuidString + ".raster")
        descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw MobileFailure.message("无法创建磁盘像素暂存文件。") }
        // The open descriptor/mapping owns the inode. A killed export must
        // not leave a full-resolution scratch file in the app's container.
        guard Darwin.unlink(url.path) == 0 else {
            Darwin.close(descriptor); try? FileManager.default.removeItem(at: url)
            throw MobileFailure.message("无法准备照片暂存文件。")
        }
        // Reserve real disk blocks before mmap. Sparse ftruncate alone can
        // succeed and later SIGBUS when a mapped write hits a full disk.
        var allocation = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE,
                                  fst_offset: 0, fst_length: off_t(length), fst_bytesalloc: 0)
        guard fcntl(descriptor, F_PREALLOCATE, &allocation) != -1 else {
            Darwin.close(descriptor); try? FileManager.default.removeItem(at: url)
            throw MobileFailure.message("磁盘空间不足，无法预留照片暂存空间。")
        }
        guard ftruncate(descriptor, off_t(length)) == 0 else {
            Darwin.close(descriptor); try? FileManager.default.removeItem(at: url)
            throw MobileFailure.message("磁盘空间不足，无法暂存全分辨率照片。")
        }
        let mapping = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        guard mapping != MAP_FAILED, let mapping else {
            Darwin.close(descriptor); try? FileManager.default.removeItem(at: url)
            throw MobileFailure.message("无法映射磁盘像素文件。")
        }
        pointer = mapping
        if gpuVisible {
            guard let made = device.makeBuffer(bytesNoCopy: mapping, length: length, options: .storageModeShared, deallocator: nil) else {
                munmap(mapping, length); Darwin.close(descriptor); try? FileManager.default.removeItem(at: url)
                throw MobileFailure.message("GPU 无法访问磁盘像素缓冲区。")
            }
            metalStorage = made
            made.label = "FilmSim file-backed raster"
        } else {
            metalStorage = nil
        }
    }
    func gpuBuffer() throws -> MTLBuffer {
        guard let metalStorage else { throw MobileFailure.message("磁盘扫描图需要按区域上传 GPU。") }
        return metalStorage
    }
    func syncAndEvict() throws {
        guard msync(pointer, length, MS_SYNC) == 0 else { throw MobileFailure.message("照片暂存写入失败。") }
        // Advisory only. The driver and kernel decide residency; the memory
        // admission policy still budgets these pages rather than assuming zero.
        _ = madvise(pointer, length, MADV_DONTNEED)
    }
    deinit {
        munmap(pointer, length)
        Darwin.close(descriptor)
        try? FileManager.default.removeItem(at: url)
    }
}

final class MobileCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var reason: String?
    private var session: OpaquePointer?
    /// Observed, not inferred from a thrown error: a caller that catches a
    /// cancellation needs to say whether this token (rather than a newer
    /// task) was the one stopped.
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func check() throws {
        lock.lock(); let stop = cancelled; let message = reason; lock.unlock()
        if let message { throw MobileFailure.message(message) }
        if stop || Task.isCancelled { throw CancellationError() }
    }
    func attach(_ pointer: OpaquePointer?) {
        lock.lock(); session = pointer
        if cancelled, let pointer { spk_cancel(pointer, nil) }
        lock.unlock()
    }
    func cancel(reason: String? = nil) {
        lock.lock(); cancelled = true; if let reason { self.reason = reason }
        if let session { spk_cancel(session, nil) }
        lock.unlock()
    }
}
