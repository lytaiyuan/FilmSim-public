import Foundation

enum ExportPixelLayout: Sendable {
    case rgba8
    case rgb16LittleEndian

    var bytesPerPixel: Int { self == .rgba8 ? 4 : 6 }
}

struct ExportRasterDescriptor: Sendable {
    let width: Int
    let height: Int
    let pixelLayout: ExportPixelLayout
    let iccProfile: Data

    func validate() throws {
        guard width > 0, height > 0,
              !width.multipliedReportingOverflow(by: pixelLayout.bytesPerPixel).overflow,
              !width.multipliedReportingOverflow(by: height).overflow,
              !width.multipliedReportingOverflow(by: height).partialValue
                .multipliedReportingOverflow(by: pixelLayout.bytesPerPixel).overflow else {
            throw NativeExportError.invalidRaster("照片尺寸超出可导出范围。")
        }
        guard iccProfile.count >= 132,
              String(data: iccProfile.subdata(in: 36..<40), encoding: .ascii) == "acsp",
              String(data: iccProfile.subdata(in: 16..<20), encoding: .ascii) == "RGB " else {
            throw NativeExportError.invalidRaster("缺少有效的 RGB 色彩描述文件。")
        }
    }
}

struct ExportStrip: Sendable {
    let y: Int
    let rows: Int
    let rowBytes: Int
    let data: Data

    func validate(y expectedY: Int, rows expectedRows: Int,
                  descriptor: ExportRasterDescriptor) throws {
        let requiredRowBytes = descriptor.width * descriptor.pixelLayout.bytesPerPixel
        let storage = rowBytes.multipliedReportingOverflow(by: rows)
        guard y == expectedY, rows == expectedRows,
              rowBytes >= requiredRowBytes, !storage.overflow,
              storage.partialValue <= data.count else {
            throw NativeExportError.invalidRaster("渲染条带的尺寸或像素数据不完整。")
        }
    }
}

enum NativeExportFormat: String, Sendable {
    case jpeg, heif, png, tiff16
}

enum NativeExportError: Error, LocalizedError {
    case invalidRaster(String)
    case unsupportedFormat
    case cannotEncode
    case fileExists
    case io(String)

    var errorDescription: String? {
        switch self {
        case .invalidRaster(let message), .io(let message): message
        case .unsupportedFormat: "当前设备不支持这种导出格式。"
        case .cannotEncode: "无法完成照片编码，请尝试 TIFF 格式。"
        case .fileExists: "目标文件已存在，请选择其他文件名。"
        }
    }
}
