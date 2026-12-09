import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ExportWriter {
    typealias ReadRows = @Sendable (_ y: Int, _ rows: Int) async throws -> ExportStrip
    enum Stage: Sendable, Equatable { case preparingPixels, encoding, finalizing, committing }
    struct Update: Sendable {
        let stage: Stage
        let completedRows: Int?
        let totalRows: Int?
        init(_ stage: Stage, completedRows: Int? = nil, totalRows: Int? = nil) {
            self.stage = stage; self.completedRows = completedRows; self.totalRows = totalRows
        }
    }

    /// Prepare at most one band ahead while the encoder consumes the current
    /// band. The TIFF path streams through the file;
    /// JPEG is scanline-encoded; HEIF/PNG stage RGBA8 on disk then enter ImageIO.
    /// The caller must admit encoder/render memory and serialize frames.
    /// checkCancellation also observes external pressure tokens, independently
    /// of Swift Task cancellation, through finalization and before publication.
    static func write(descriptor: ExportRasterDescriptor, to destination: URL,
                      format: NativeExportFormat, quality: Double = 0.92,
                      stripRows: Int = 64,
                      checkCancellation: @Sendable () throws -> Void = {}, readRows: @escaping ReadRows,
                      status: @Sendable (Update) -> Void = { _ in },
                      progress: @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try descriptor.validate()
        guard (format == .tiff16 && descriptor.pixelLayout == .rgb16LittleEndian) ||
              (format != .tiff16 && descriptor.pixelLayout == .rgba8) else {
            throw NativeExportError.invalidRaster("导出格式与渲染像素类型不一致。")
        }
        try Task.checkCancellation()
        try checkCancellation()
        let rowsPerStrip = min(max(stripRows, 1), 64)
        let output = try AtomicExportFile(destination: destination)
        let packedRowBytes = descriptor.width * descriptor.pixelLayout.bytesPerPixel
        status(.init(format == .heif || format == .png ? .preparingPixels : .encoding,
                     completedRows: 0, totalRows: descriptor.height))
        if format == .tiff16 {
            try output.write(StreamingTIFFWriter.header(descriptor: descriptor, rowsPerStrip: rowsPerStrip))
            try await streamRows(descriptor, rowsPerStrip: rowsPerStrip, checkCancellation: checkCancellation, readRows: readRows) { strip in
                try withPackedRows(strip, rowBytes: packedRowBytes) { try output.write($0) }
                status(.init(.encoding, completedRows: strip.y+strip.rows, totalRows: descriptor.height))
                progress(Double(strip.y+strip.rows)/Double(descriptor.height))
            }
        } else if format == .jpeg {
            let jpeg = try StreamingJPEGWriter(descriptor: descriptor, output: output, quality: quality)
            try await streamRows(descriptor, rowsPerStrip: rowsPerStrip, checkCancellation: checkCancellation, readRows: readRows) { strip in
                try jpeg.append(strip)
                status(.init(.encoding, completedRows: strip.y+strip.rows, totalRows: descriptor.height))
                progress(Double(strip.y+strip.rows)/Double(descriptor.height))
            }
            try Task.checkCancellation()
            try checkCancellation()
            status(.init(.finalizing))
            try checkCancellation()
            try jpeg.finish()
        } else {
            let type = typeIdentifier(for: format)
            guard (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(type) == true else {
                throw NativeExportError.unsupportedFormat
            }
            let raster = try RawRasterFile(folder: destination.deletingLastPathComponent())
            try await streamRows(descriptor, rowsPerStrip: rowsPerStrip, checkCancellation: checkCancellation, readRows: readRows) { strip in
                try withPackedRows(strip, rowBytes: packedRowBytes) { try raster.append($0) }
                status(.init(.preparingPixels, completedRows: strip.y+strip.rows, totalRows: descriptor.height))
                progress(0.85*Double(strip.y+strip.rows)/Double(descriptor.height))
            }
            try Task.checkCancellation()
            try checkCancellation()
            status(.init(.finalizing))
            try checkCancellation()
            try output.closeForEncoder()
            try encode(raster: raster, descriptor: descriptor, output: output.temporaryURL,
                       type: type, quality: quality)
            // ImageIO exposes no per-row cancellation during AddImage/Finalize.
            // Cancellation discards the complete temporary file after it returns.
            try Task.checkCancellation()
            try checkCancellation()
        }
        try Task.checkCancellation()
        try checkCancellation()
        status(.init(.committing))
        let saved = try output.commit(checkCancellation: checkCancellation)
        progress(1)
        return saved
    }

    private static func streamRows(_ descriptor: ExportRasterDescriptor, rowsPerStrip: Int,
                                   checkCancellation: @Sendable () throws -> Void, readRows: @escaping ReadRows,
                                   consume: (ExportStrip) throws -> Void) async throws {
        try await withThrowingTaskGroup(of: ExportStrip.self) { pending in
            func enqueue(_ y: Int) {
                let count = min(rowsPerStrip, descriptor.height-y)
                pending.addTask {
                    try Task.checkCancellation()
                    return try await readRows(y, count)
                }
            }
            try Task.checkCancellation()
            try checkCancellation()
            enqueue(0)
            for y in stride(from: 0, to: descriptor.height, by: rowsPerStrip) {
                let rows = min(rowsPerStrip, descriptor.height-y)
                guard let strip = try await pending.next() else {
                    throw NativeExportError.invalidRaster("照片输出条带不完整。")
                }
                try Task.checkCancellation()
                try checkCancellation()
                try strip.validate(y: y, rows: rows, descriptor: descriptor)
                if y+rows < descriptor.height { enqueue(y+rows) }
                try consume(strip)
            }
        }
    }

    private static func withPackedRows(_ strip: ExportStrip, rowBytes: Int,
                                       body: (UnsafeRawBufferPointer) throws -> Void) rethrows {
        try strip.data.withUnsafeBytes { bytes in
            if strip.rowBytes == rowBytes {
                try body(UnsafeRawBufferPointer(rebasing: bytes[0..<(rowBytes * strip.rows)]))
            } else {
                for row in 0..<strip.rows {
                    let offset = row * strip.rowBytes
                    try body(UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + rowBytes)]))
                }
            }
        }
    }

    private static func typeIdentifier(for format: NativeExportFormat) -> String {
        switch format {
        case .jpeg: UTType.jpeg.identifier
        case .heif: UTType.heic.identifier
        case .png: UTType.png.identifier
        case .tiff16: UTType.tiff.identifier
        }
    }

    private static func encode(raster: RawRasterFile, descriptor: ExportRasterDescriptor,
                               output: URL, type: String, quality: Double) throws {
        guard let colorSpace = CGColorSpace(iccData: descriptor.iccProfile as CFData),
              let image = CGImage(width: descriptor.width, height: descriptor.height,
                                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: descriptor.width * 4,
                                  space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
                                    .union(.byteOrder32Big),
                                  provider: try raster.makeProvider(), decode: nil,
                                  shouldInterpolate: false, intent: .relativeColorimetric),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, type as CFString, 1, nil) else {
            throw NativeExportError.cannotEncode
        }
        let clampedQuality = quality.isFinite ? min(max(quality, 0), 1) : 0.92
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyPixelWidth: descriptor.width,
            kCGImagePropertyPixelHeight: descriptor.height
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw NativeExportError.cannotEncode }
    }
}
