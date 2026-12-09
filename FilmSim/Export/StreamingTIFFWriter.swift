import Foundation

/// Classic, uncompressed RGB16 TIFF. Only the IFD/ICC and one caller-owned
/// strip are resident; this does not describe the upstream physical render.
enum StreamingTIFFWriter {
    static func header(descriptor: ExportRasterDescriptor, rowsPerStrip: Int) throws -> Data {
        let width = descriptor.width
        let height = descriptor.height
        let imageBytes = width * height * 6
        let stripCount = (height - 1) / rowsPerStrip + 1
        guard width <= Int(UInt32.max), height <= Int(UInt32.max),
              imageBytes <= Int(UInt32.max) else {
            throw NativeExportError.invalidRaster("TIFF 文件超过 4 GiB，请缩小导出尺寸。")
        }
        let fieldCount = 17
        var bytes = [UInt8](repeating: 0, count: 8 + 2 + fieldCount * 12 + 4)
        func put16(_ at: Int, _ value: Int) {
            bytes[at] = UInt8(truncatingIfNeeded: value)
            bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        func put32(_ at: Int, _ value: Int) {
            for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        func payload(_ data: [UInt8]) -> Int {
            while bytes.count % 4 != 0 { bytes.append(0) }
            let offset = bytes.count
            bytes.append(contentsOf: data)
            return offset
        }
        let bits = payload([16, 0, 16, 0, 16, 0])
        let samples = payload([1, 0, 1, 0, 1, 0])
        let resolution = payload([1, 0, 0, 0, 1, 0, 0, 0])
        let software = Array("FilmSim iOS\0".utf8)
        let softwareOffset = payload(software)
        let profileOffset = payload(Array(descriptor.iccProfile))
        let offsets = stripCount > 1 ? payload([UInt8](repeating: 0, count: stripCount * 4)) : 0
        let counts = stripCount > 1 ? payload([UInt8](repeating: 0, count: stripCount * 4)) : 0
        while bytes.count % 4 != 0 { bytes.append(0) }
        let pixelOffset = bytes.count
        guard pixelOffset <= Int(UInt32.max) - imageBytes else {
            throw NativeExportError.invalidRaster("TIFF 文件与色彩信息超过 4 GiB。")
        }
        if stripCount > 1 {
            for strip in 0..<stripCount {
                let y = strip * rowsPerStrip
                put32(offsets + strip * 4, pixelOffset + y * width * 6)
                put32(counts + strip * 4, min(rowsPerStrip, height - y) * width * 6)
            }
        }
        let fields: [(Int, Int, Int, Int)] = [
            (256, 4, 1, width), (257, 4, 1, height), (258, 3, 3, bits),
            (259, 3, 1, 1), (262, 3, 1, 2),
            (273, 4, stripCount, stripCount > 1 ? offsets : pixelOffset),
            (274, 3, 1, 1), (277, 3, 1, 3), (278, 4, 1, rowsPerStrip),
            (279, 4, stripCount, stripCount > 1 ? counts : imageBytes),
            (282, 5, 1, resolution), (283, 5, 1, resolution), (284, 3, 1, 1),
            (296, 3, 1, 1), (305, 2, software.count, softwareOffset),
            (339, 3, 3, samples), (34675, 7, descriptor.iccProfile.count, profileOffset)
        ]
        bytes[0] = 73; bytes[1] = 73
        put16(2, 42); put32(4, 8); put16(8, fieldCount)
        for (index, field) in fields.enumerated() {
            let at = 10 + index * 12
            put16(at, field.0); put16(at + 2, field.1)
            put32(at + 4, field.2); put32(at + 8, field.3)
        }
        return Data(bytes)
    }
}
