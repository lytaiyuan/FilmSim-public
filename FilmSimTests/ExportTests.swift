import Foundation
import CoreGraphics
import ImageIO
import Darwin
#if !EXPORT_STANDALONE_TESTS
import XCTest
@testable import FilmSim
#endif

private enum ExportTestFailure: Error { case failed(String) }

private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw ExportTestFailure.failed(message) }
}

private enum ExternalExportStop: Error { case memoryPressure }
private final class ExternalExportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    func check() throws {
        lock.lock(); let value = stopped; lock.unlock()
        if value { throw ExternalExportStop.memoryPressure }
    }
}

private final class ExportFootprintSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var highWater: UInt64 = 0
    static func current() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
    func record() { let value = Self.current(); lock.lock(); highWater = max(highWater, value); lock.unlock() }
    var peak: UInt64 { lock.lock(); defer { lock.unlock() }; return highWater }
}

private enum ExportWriterCases {
    static func profile() throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = space.copyICCData() else {
            throw ExportTestFailure.failed("sRGB profile unavailable")
        }
        return data as Data
    }

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SpektraExportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func value(x: Int, y: Int, channel: Int) -> UInt16 {
        switch channel {
        case 0: UInt16(y * 257 + x)
        case 1: UInt16(65535 - y * 100 - x)
        default: (x + y) % 2 == 0 ? 32768 : 1000
        }
    }

    static func rgbStrip(y: Int, rows: Int) -> ExportStrip {
        let rowBytes = 3 * 6 + 8 // Deliberate GPU alignment padding.
        var data = Data(repeating: 0xAB, count: rowBytes * rows)
        for row in 0..<rows {
            for x in 0..<3 {
                for channel in 0..<3 {
                    let number = value(x: x, y: y + row, channel: channel)
                    let at = row * rowBytes + x * 6 + channel * 2
                    data[at] = UInt8(truncatingIfNeeded: number)
                    data[at + 1] = UInt8(truncatingIfNeeded: number >> 8)
                }
            }
        }
        return ExportStrip(y: y, rows: rows, rowBytes: rowBytes, data: data)
    }

    static func tiff(height: Int) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let icc = try profile()
        let descriptor = ExportRasterDescriptor(width: 3, height: height, pixelLayout: .rgb16LittleEndian, iccProfile: icc)
        let output = folder.appendingPathComponent("test.tif")
        _ = try await ExportWriter.write(descriptor: descriptor, to: output, format: .tiff16,
                                        readRows: { y, rows in rgbStrip(y: y, rows: rows) })
        let data = try Data(contentsOf: output)
        func le16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func le32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[at + $1]) << ($1 * 8) } }
        try require(data[0] == 73 && data[1] == 73 && le16(2) == 42, "Invalid TIFF header")
        let ifd = le32(4)
        var fields: [Int: (count: Int, value: Int)] = [:]
        for index in 0..<le16(ifd) {
            let at = ifd + 2 + index * 12
            fields[le16(at)] = (le32(at + 4), le32(at + 8))
        }
        let stripCount = (height - 1) / 64 + 1
        try require(fields[273]?.count == stripCount, "Incorrect TIFF strip count")
        guard let offsets = fields[273], let counts = fields[279], let profileField = fields[34675] else {
            throw ExportTestFailure.failed("Required TIFF tags missing")
        }
        try require(data.subdata(in: profileField.value..<(profileField.value + profileField.count)) == icc,
                    "ICC bytes were changed")
        for strip in 0..<stripCount {
            let at = stripCount == 1 ? offsets.value : le32(offsets.value + strip * 4)
            let count = stripCount == 1 ? counts.value : le32(counts.value + strip * 4)
            let y = strip * 64
            let rows = min(64, height - y)
            try require(count == rows * 18, "TIFF contains padding bytes")
            for row in 0..<rows {
                for x in 0..<3 {
                    for channel in 0..<3 {
                        try require(le16(at + row * 18 + x * 6 + channel * 2) == Int(value(x: x, y: y + row, channel: channel)),
                                    "TIFF pixel mismatch at strip boundary")
                    }
                }
            }
            if strip == stripCount - 1 { try require(at + count == data.count, "Unexpected TIFF payload length") }
        }
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ExportTestFailure.failed("ImageIO cannot read streamed TIFF")
        }
        try require(image.width == 3 && image.height == height && image.bitsPerComponent == 16,
                    "TIFF dimensions or depth changed")
    }

    static func codecs() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let descriptor = ExportRasterDescriptor(width: 3, height: 129, pixelLayout: .rgba8, iccProfile: try profile())
        let types = CGImageDestinationCopyTypeIdentifiers() as! [String]
        let formats: [(NativeExportFormat, String)] = [(.png, "public.png"), (.jpeg, "public.jpeg"), (.heif, "public.heic")]
        for (format, type) in formats where types.contains(type) {
            #if EXPORT_STANDALONE_TESTS
            print("Checking ImageIO \(format.rawValue)")
            #endif
            let output = folder.appendingPathComponent("test.\(format.rawValue)")
            _ = try await ExportWriter.write(descriptor: descriptor, to: output, format: format, readRows: { y, rows in
                var data = Data()
                for _ in 0..<rows {
                    data.append(contentsOf: [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255])
                }
                return ExportStrip(y: y, rows: rows, rowBytes: 12, data: data)
            })
            guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ExportTestFailure.failed("Cannot read encoded \(format)")
            }
            try require(image.width == 3 && image.height == 129, "Codec changed dimensions")
            if format == .png {
                var pixels = [UInt8](repeating: 0, count: 3 * 129 * 4)
                let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                    guard let context = CGContext(data: bytes.baseAddress, width: 3, height: 129,
                                                  bitsPerComponent: 8, bytesPerRow: 12,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                    context.draw(image, in: CGRect(x: 0, y: 0, width: 3, height: 129))
                    return true
                }
                try require(drawn, "Cannot draw PNG")
                for row in 0..<129 {
                    for x in 0..<3 {
                        for channel in 0..<3 {
                            try require(pixels[row * 12 + x * 4 + channel] == (x == channel ? 255 : 0), "PNG channel ordering changed")
                        }
                    }
                }
            }
        }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".") },
                    "Raw scratch or partial output leaked")
    }

    static func jpegScanlines() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = try profile()
        let descriptor = ExportRasterDescriptor(width: 17, height: 131, pixelLayout: .rgba8, iccProfile: profile)
        @Sendable func rows(_ y: Int, _ count: Int) -> ExportStrip {
            let stride = 17*4 + 12
            var data = Data(repeating: 0xCD, count: stride*count)
            data.withUnsafeMutableBytes { buffer in
                let pixels = buffer.bindMemory(to: UInt8.self)
                for row in 0..<count { for x in 0..<17 {
                    let at = row*stride+x*4
                    pixels[at] = UInt8(30+x*6)
                    pixels[at+1] = UInt8(30+y+row)
                    pixels[at+2] = UInt8(80+x)
                    pixels[at+3] = 255
                } }
            }
            return ExportStrip(y: y, rows: count, rowBytes: stride, data: data)
        }
        let one = folder.appendingPathComponent("one.jpg")
        let band = folder.appendingPathComponent("band.jpg")
        _ = try await ExportWriter.write(descriptor: descriptor, to: one, format: .jpeg, quality: 1, stripRows: 1,
                                         readRows: { y, count in rows(y, count) })
        _ = try await ExportWriter.write(descriptor: descriptor, to: band, format: .jpeg, quality: 1, stripRows: 64,
                                         readRows: { y, count in rows(y, count) })
        let bytes = try Data(contentsOf: band)
        try require(try Data(contentsOf: one) == bytes, "JPEG encoded bytes depend on strip boundaries")
        guard let source = CGImageSourceCreateWithURL(band as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw ExportTestFailure.failed("Cannot decode scanline JPEG")
        }
        try require(image.width == 17 && image.height == 131, "Odd JPEG dimensions or final row changed")
        try require(properties[kCGImagePropertyOrientation] as? Int == 1, "JPEG orientation was not normalized")
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        try require(tiff?[kCGImagePropertyTIFFSoftware] as? String == "FilmSim", "JPEG software metadata missing")
        // Read JPEG markers directly: the full ICC must be preserved, and a
        // baseline SOF is required (progressive can allocate image coefficients).
        var offset = 2, foundBaseline = false, foundProgressive = false
        var iccParts: [Int: Data] = [:]
        while offset+4 <= bytes.count {
            try require(bytes[offset] == 0xFF, "JPEG marker framing invalid")
            let marker = bytes[offset+1]
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(bytes[offset+2])*256+Int(bytes[offset+3])
            try require(length >= 2 && offset+2+length <= bytes.count, "JPEG marker payload truncated")
            let payload = bytes.subdata(in: offset+4..<offset+2+length)
            if marker == 0xC0 { foundBaseline = true }
            if marker == 0xC2 { foundProgressive = true }
            if marker == 0xE2, payload.count >= 14,
               payload.prefix(12) == Data("ICC_PROFILE\0".utf8) {
                iccParts[Int(payload[12])] = payload.subdata(in: 14..<payload.count)
            }
            offset += length+2
        }
        let restoredICC = iccParts.keys.sorted().reduce(into: Data()) { $0.append(iccParts[$1]!) }
        try require(restoredICC == profile, "JPEG ICC marker bytes changed")
        try require(foundBaseline && !foundProgressive, "JPEG is not single-scan baseline")
        let pixelBytes = image.bitsPerPixel/8
        guard let pixelData = image.dataProvider?.data else { throw ExportTestFailure.failed("JPEG pixels unavailable") }
        let decoded = pixelData as Data
        for y in [0, 63, 64, 127, 128, 130] { for x in [0, 8, 16] {
            let at = y*image.bytesPerRow+x*pixelBytes
            try require(abs(Int(decoded[at])-Int(30+x*6)) <= 4 &&
                        abs(Int(decoded[at+1])-Int(30+y)) <= 4 &&
                        abs(Int(decoded[at+2])-Int(80+x)) <= 4,
                        "JPEG row order, channels or boundary pixels changed")
        } }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["band.jpg","one.jpg"],
                    "JPEG staged a full raster or leaked a partial file")
    }

    static func jpegCancellationAndFailures() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let descriptor = ExportRasterDescriptor(width: 17, height: 131, pixelLayout: .rgba8, iccProfile: try profile())
        let ready = AsyncStream<Void>.makeStream()
        let task = Task {
            try await ExportWriter.write(descriptor: descriptor, to: folder.appendingPathComponent("cancel.jpg"), format: .jpeg,
                readRows: { y, rows in
                    if y >= 64 { ready.continuation.yield(()); try await Task.sleep(nanoseconds: 1_000_000_000) }
                    return ExportStrip(y: y, rows: rows, rowBytes: 68, data: Data(repeating: 200, count: rows*68))
                })
        }
        var iterator = ready.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel(); ready.continuation.finish()
        do { _ = try await task.value; throw ExportTestFailure.failed("JPEG cancellation ignored") }
        catch is CancellationError { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "Cancelled JPEG leaked a file")
        let original = Data("keep original".utf8), existing = folder.appendingPathComponent("existing.jpg")
        try original.write(to: existing)
        do {
            _ = try await ExportWriter.write(descriptor: descriptor, to: existing, format: .jpeg,
                readRows: { y, rows in ExportStrip(y: y, rows: rows, rowBytes: 68, data: Data(repeating: 0, count: 68*rows)) })
            throw ExportTestFailure.failed("JPEG overwrote existing file")
        } catch NativeExportError.fileExists { }
        try require(try Data(contentsOf: existing) == original, "Existing JPEG changed")
        do {
            _ = try await ExportWriter.write(descriptor: descriptor, to: folder.appendingPathComponent("bad.jpg"), format: .jpeg,
                readRows: { y, rows in ExportStrip(y: y, rows: rows, rowBytes: 68, data: Data([0])) })
            throw ExportTestFailure.failed("JPEG accepted incomplete strip")
        } catch NativeExportError.invalidRaster { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["existing.jpg"], "Failed JPEG leaked a file")
        // Destination errors must return through the C boundary, not abort the
        // process or longjmp through Swift. An invalidated borrowed descriptor
        // deterministically exercises the same write-error path as ENOSPC.
        var message = [CChar](repeating: 0, count: 256)
        let broken = descriptor.iccProfile.withUnsafeBytes { bytes in
            fs_jpeg_create(Int32.max, 17, 1, 92, bytes.bindMemory(to: UInt8.self).baseAddress,
                           bytes.count, &message, message.count)
        }
        guard let broken else { throw ExportTestFailure.failed("Cannot create I/O failure encoder") }
        defer { fs_jpeg_destroy(broken) }
        let data = Data(repeating: 120, count: 68)
        let wrote = data.withUnsafeBytes { bytes in
            fs_jpeg_write_rgba(broken, bytes.bindMemory(to: UInt8.self).baseAddress, 68, 1, &message, message.count)
        }
        try require(wrote == 0 && fs_jpeg_finish(broken, &message, message.count) != 0,
                    "JPEG ignored destination write failure")
    }

    static func fullSizeJPEG() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 8064, height = 6048
        let descriptor = ExportRasterDescriptor(width: width, height: height, pixelLayout: .rgba8, iccProfile: try profile())
        let baseline = ExportFootprintSamples.current(), samples = ExportFootprintSamples()
        samples.record()
        let output = folder.appendingPathComponent("full-size.jpg")
        _ = try await ExportWriter.write(descriptor: descriptor, to: output, format: .jpeg,
            readRows: { y, rows in
                // A direct JPEG stream must only have its final .partial;
                // the old whole-raster provider would create another file.
                try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1,
                            "JPEG created a whole-raster scratch file")
                var data = Data(count: width*rows*4)
                data.withUnsafeMutableBytes { raw in
                    let p = raw.bindMemory(to: UInt8.self)
                    for row in 0..<rows { for x in 0..<width {
                        let at = (row*width+x)*4, yy = y+row
                        p[at] = UInt8((x+yy)&255)
                        p[at+1] = UInt8((x/11+yy/7)&255)
                        p[at+2] = UInt8((x/29+yy/13)&255)
                        p[at+3] = 255
                    } }
                }
                samples.record()
                return ExportStrip(y: y, rows: rows, rowBytes: width*4, data: data)
            }, progress: { _ in samples.record() })
        guard let source = CGImageSourceCreateWithURL(output as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw ExportTestFailure.failed("Cannot read full-size JPEG metadata")
        }
        try require(props[kCGImagePropertyPixelWidth] as? Int == width && props[kCGImagePropertyPixelHeight] as? Int == height,
                    "Full-size JPEG changed resolution")
        let delta = samples.peak > baseline ? samples.peak-baseline : 0
        print("JPEG 8064x6048 sampled phys_footprint: baseline \(baseline/1_048_576) MiB, peak \(samples.peak/1_048_576) MiB, delta \(delta/1_048_576) MiB")
        try require(baseline > 0 && delta < 64*1_048_576,
                    "JPEG encoding allocated a full-frame-sized working set")
    }

    static func rejectsOverwriteAndBadStrip() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let descriptor = ExportRasterDescriptor(width: 3, height: 129, pixelLayout: .rgb16LittleEndian, iccProfile: try profile())
        let existing = folder.appendingPathComponent("original.tif")
        let original = Data("original photo bytes".utf8)
        try original.write(to: existing)
        do {
            _ = try await ExportWriter.write(descriptor: descriptor, to: existing, format: .tiff16,
                                             readRows: { y, rows in rgbStrip(y: y, rows: rows) })
            throw ExportTestFailure.failed("Existing file overwritten")
        } catch NativeExportError.fileExists { }
        try require(try Data(contentsOf: existing) == original, "Source bytes changed")
        do {
            _ = try await ExportWriter.write(descriptor: descriptor, to: folder.appendingPathComponent("bad.tif"), format: .tiff16,
                                             readRows: { y, rows in ExportStrip(y: y, rows: rows, rowBytes: 18, data: Data([0])) })
            throw ExportTestFailure.failed("Incomplete strip accepted")
        } catch NativeExportError.invalidRaster { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["original.tif"], "Failed export leaked files")
    }

    static func cancellation() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let descriptor = ExportRasterDescriptor(width: 3, height: 129, pixelLayout: .rgb16LittleEndian, iccProfile: try profile())
        let ready = AsyncStream<Void>.makeStream()
        let task = Task {
            try await ExportWriter.write(descriptor: descriptor, to: folder.appendingPathComponent("cancelled.tif"), format: .tiff16,
                                         readRows: { y, rows in
                if y >= 64 {
                    ready.continuation.yield(())
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                return rgbStrip(y: y, rows: rows)
            })
        }
        var iterator = ready.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        ready.continuation.finish()
        do {
            _ = try await task.value
            throw ExportTestFailure.failed("Cancelled export succeeded")
        } catch is CancellationError { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "Cancelled export leaked files")
    }

    static func externalCancellationBeforePublish() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A pressure token is independent of the Swift task's cancellation.
        // Stop immediately after the final strip's progress callback, leaving
        // no subsequent readRows invocation to discover the stop for us.
        for format in [NativeExportFormat.jpeg, .tiff16, .png] {
            let token = ExternalExportCancellation()
            let descriptor = ExportRasterDescriptor(width: 3, height: 129,
                pixelLayout: format == .tiff16 ? .rgb16LittleEndian : .rgba8, iccProfile: try profile())
            let output = folder.appendingPathComponent("pressure.\(format.rawValue)")
            do {
                _ = try await ExportWriter.write(descriptor: descriptor, to: output, format: format,
                    checkCancellation: { try token.check() },
                    readRows: { y, rows in
                        format == .tiff16 ? rgbStrip(y: y, rows: rows) :
                        ExportStrip(y: y, rows: rows, rowBytes: 12, data: Data(repeating: 200, count: rows*12))
                    }, progress: { value in
                        if value >= (format == .png ? 0.85 : 1) { token.cancel() }
                    })
                throw ExportTestFailure.failed("External pressure stop published \(format.rawValue)")
            } catch ExternalExportStop.memoryPressure { }
            try require(!Task.isCancelled, "External stop incorrectly depended on Task.cancel")
            try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty,
                        "External stop left a target or partial file")
        }

        // A stop can also arrive while jpeg.finish() flushes its final bytes.
        // Observe the real EOI bytes to stop at the pre-publication checkpoint,
        // without relying on a private count of cancellation-hook calls.
        let token = ExternalExportCancellation()
        let descriptor = ExportRasterDescriptor(width: 3, height: 1, pixelLayout: .rgba8, iccProfile: try profile())
        do {
            _ = try await ExportWriter.write(descriptor: descriptor, to: folder.appendingPathComponent("finished.jpg"), format: .jpeg,
                checkCancellation: {
                    for path in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        let file = try FileHandle(forReadingFrom: path)
                        defer { try? file.close() }
                        let size = try file.seekToEnd()
                        if size >= 2 {
                            try file.seek(toOffset: size-2)
                            if try file.read(upToCount: 2) == Data([0xff, 0xd9]) { token.cancel() }
                        }
                    }
                    try token.check()
                }, readRows: { y, rows in
                    ExportStrip(y: y, rows: rows, rowBytes: 12, data: Data(repeating: 200, count: rows*12))
                })
            throw ExportTestFailure.failed("External stop after JPEG finish published target")
        } catch ExternalExportStop.memoryPressure { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty,
                    "Pre-publication pressure stop leaked a target or partial")

        // AtomicExportFile must consult the token again after its potentially
        // blocking fsync, even if its caller checked before entering commit.
        func stopAfterSync() throws {
            let output = try AtomicExportFile(destination: folder.appendingPathComponent("after-sync.jpg"))
            try output.write(Data("complete encoded file".utf8))
            _ = try output.commit(checkCancellation: {
                do {
                    _ = try output.borrowedDescriptor()
                    throw ExportTestFailure.failed("Publication hook ran before encoder descriptor closed")
                } catch NativeExportError.io { }
                throw ExternalExportStop.memoryPressure
            })
        }
        do { try stopAfterSync(); throw ExportTestFailure.failed("Post-fsync stop published target") }
        catch ExternalExportStop.memoryPressure { }
        try require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty,
                    "Post-fsync pressure stop leaked a target or partial")
    }
}

#if EXPORT_STANDALONE_TESTS
@main
private enum ExportStandaloneTests {
    static func main() async throws {
        setbuf(stdout, nil)
        try await ExportWriterCases.tiff(height: 129)
        try await ExportWriterCases.tiff(height: 1)
        try await ExportWriterCases.codecs()
        try await ExportWriterCases.jpegScanlines()
        try await ExportWriterCases.jpegCancellationAndFailures()
        if ProcessInfo.processInfo.environment["FILMSIM_LARGE_JPEG_TEST"] == "1" { try await ExportWriterCases.fullSizeJPEG() }
        try await ExportWriterCases.rejectsOverwriteAndBadStrip()
        try await ExportWriterCases.cancellation()
        try await ExportWriterCases.externalCancellationBeforePublish()
        print("Export tests passed: TIFF16, scanline JPEG/ICC/metadata/row invariance, PNG/HEIF, no-overwrite, invalid strips, task/external cancellation")
    }
}
#else
final class ExportTests: XCTestCase {
    func testRGB16MultiStripTIFF() async throws { try await ExportWriterCases.tiff(height: 129) }
    func testRGB16SingleStripTIFF() async throws { try await ExportWriterCases.tiff(height: 1) }
    func testImageIOCodecs() async throws { try await ExportWriterCases.codecs() }
    func testJPEGScanlinesAndMetadata() async throws { try await ExportWriterCases.jpegScanlines() }
    func testJPEGCancellationAndFailures() async throws { try await ExportWriterCases.jpegCancellationAndFailures() }
    func testRejectsOverwriteAndBadStrip() async throws { try await ExportWriterCases.rejectsOverwriteAndBadStrip() }
    func testCancellationCleansTemporaryFiles() async throws { try await ExportWriterCases.cancellation() }
    func testExternalCancellationBeforePublication() async throws { try await ExportWriterCases.externalCancellationBeforePublish() }
}
#endif
