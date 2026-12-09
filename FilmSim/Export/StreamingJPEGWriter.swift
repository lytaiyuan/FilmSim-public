import Foundation

/// One baseline JPEG compressor for one image. libjpeg retains only iMCU rows
/// and a fixed output buffer; it never sees a complete CGImage or pixel Data.
final class StreamingJPEGWriter {
    private let output: AtomicExportFile
    private var encoder: OpaquePointer?
    private let descriptor: ExportRasterDescriptor
    private var nextY = 0

    init(descriptor: ExportRasterDescriptor, output: AtomicExportFile, quality: Double) throws {
        self.output = output
        self.descriptor = descriptor
        guard descriptor.pixelLayout == .rgba8,
              descriptor.width <= 65500, descriptor.height <= 65500 else {
            throw NativeExportError.invalidRaster("JPEG 照片尺寸或像素格式无效。")
        }
        var message = [CChar](repeating: 0, count: 256)
        let fd = try output.borrowedDescriptor()
        let q = quality.isFinite ? min(1, max(0, quality)) : 0.92
        encoder = descriptor.iccProfile.withUnsafeBytes { bytes in
            fs_jpeg_create(fd, UInt32(descriptor.width), UInt32(descriptor.height),
                           Int32((q * 100).rounded()), bytes.bindMemory(to: UInt8.self).baseAddress,
                           bytes.count, &message, message.count)
        }
        guard encoder != nil else { throw Self.failure(message) }
    }
    deinit { if let encoder { fs_jpeg_destroy(encoder) } }

    func append(_ strip: ExportStrip) throws {
        guard let encoder, strip.y == nextY, strip.rows > 0, strip.rows <= 64,
              strip.rows <= descriptor.height-nextY else {
            throw NativeExportError.invalidRaster("JPEG 渲染条带顺序或范围无效。")
        }
        try strip.validate(y: nextY, rows: strip.rows, descriptor: descriptor)
        var message = [CChar](repeating: 0, count: 256)
        let result = strip.data.withUnsafeBytes { bytes in
            fs_jpeg_write_rgba(encoder, bytes.bindMemory(to: UInt8.self).baseAddress,
                               strip.rowBytes, UInt32(strip.rows), &message, message.count)
        }
        guard result == 0 else { throw Self.failure(message) }
        nextY += strip.rows
    }

    func finish() throws {
        guard let encoder, nextY == descriptor.height else {
            throw NativeExportError.invalidRaster("JPEG 渲染未完成。")
        }
        var message = [CChar](repeating: 0, count: 256)
        guard fs_jpeg_finish(encoder, &message, message.count) == 0 else { throw Self.failure(message) }
        fs_jpeg_destroy(encoder)
        self.encoder = nil
    }
    private static func failure(_ message: [CChar]) -> NativeExportError {
        .io("JPEG 导出失败：" + String(cString: message))
    }
}
