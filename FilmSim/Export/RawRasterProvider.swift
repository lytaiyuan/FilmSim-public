import Foundation
import CoreGraphics
import Darwin

/// Disk-backed staging for codecs whose public API accepts a complete CGImage.
/// The provider reads requested ranges with pread; it owns no full image Data.
/// ImageIO may still allocate its own whole-image encoder workspace.
final class RawRasterFile {
    private let url: URL
    private let descriptor: Int32
    private(set) var count = 0

    init(folder: URL) throws {
        url = folder.appendingPathComponent(".spektra-raster-\(UUID().uuidString).raw")
        descriptor = url.path.withCString {
            Darwin.open($0, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { throw NativeExportError.io("无法创建照片编码缓存。") }
    }

    deinit {
        Darwin.close(descriptor)
        url.path.withCString { _ = Darwin.unlink($0) }
    }

    func append(_ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let written = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw NativeExportError.io("照片编码缓存写入失败，请检查存储空间。") }
            offset += written
        }
        count += bytes.count
    }

    private func read(into buffer: UnsafeMutableRawPointer, position: off_t, length: Int) -> Int {
        guard position >= 0, position <= off_t(count), length >= 0 else { return 0 }
        let requested = min(length, count - Int(position))
        var offset = 0
        while offset < requested {
            let read = Darwin.pread(descriptor, buffer.advanced(by: offset), requested - offset, position + off_t(offset))
            if read < 0 && errno == EINTR { continue }
            guard read > 0 else { return offset }
            offset += read
        }
        return offset
    }

    func makeProvider() throws -> CGDataProvider {
        let owner = Unmanaged.passRetained(self).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0,
            getBytePointer: nil,
            releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info else { return 0 }
                return Unmanaged<RawRasterFile>.fromOpaque(info).takeUnretainedValue()
                    .read(into: buffer, position: position, length: count)
            },
            releaseInfo: { info in
                if let info { Unmanaged<RawRasterFile>.fromOpaque(info).release() }
            })
        guard let provider = CGDataProvider(directInfo: owner, size: off_t(count), callbacks: &callbacks) else {
            Unmanaged<RawRasterFile>.fromOpaque(owner).release()
            throw NativeExportError.cannotEncode
        }
        return provider
    }
}
