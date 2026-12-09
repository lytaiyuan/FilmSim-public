import Foundation
import CoreImage
import Metal
import ImageIO

final class MobileImageDecoder {
    enum ExportSource { case raw, encoded }

    let context: CIContext
    let device: MTLDevice
    let linearSpace: CGColorSpace
    let workingSpace: CGColorSpace
    init(device: MTLDevice) throws {
        self.device = device
        guard let working = CGColorSpace(name: CGColorSpace.rommrgb),
              let linear = CGColorSpaceCreateExtendedLinearized(working) else { throw MobileFailure.message("无法创建 ProPhoto 工作色彩空间。") }
        workingSpace = working; linearSpace = linear
        context = CIContext(mtlDevice: device, options: [.workingColorSpace: linear,
            .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false, .highQualityDownsample: true])
    }
    func image(_ photo: MobilePhoto, edit: MobileEdit, limit: Int?, display: Bool = false) throws -> CIImage {
        var image: CIImage
        if photo.isRAW {
            guard let filter = CIRAWFilter(imageURL: photo.sourceURL) else { throw MobileFailure.message("系统暂不支持此相机的 RAW 文件。") }
            filter.isLensCorrectionEnabled = false
            filter.isDraftModeEnabled = false
            if let limit { filter.scaleFactor = min(1, Float(limit)/Float(max(filter.nativeSize.width, filter.nativeSize.height))) }
            if !display {
                filter.boostAmount = 0; filter.boostShadowAmount = 0
                filter.isGamutMappingEnabled = false; filter.localToneMapAmount = 0
                filter.extendedDynamicRangeAmount = 0
            }
            if !edit.cameraAsShot {
                filter.neutralTemperature = Float(edit.cameraTemperature); filter.neutralTint = Float(edit.cameraTint)
            }
            guard let output = filter.outputImage else { throw MobileFailure.message("无法解码 RAW 文件。") }
            image = output
        } else {
            guard let output = CIImage(contentsOf: photo.sourceURL, options: [.applyOrientationProperty: true]) else { throw MobileFailure.message("无法解码照片。") }
            image = output
            if image.colorSpace == nil,
               let source = CGImageSourceCreateWithURL(photo.sourceURL as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               (properties[kCGImagePropertyIsFloat] as? Bool ?? false) || (properties[kCGImagePropertyDepth] as? Int ?? 8) >= 16 {
                image = image.matchedToWorkingSpace(from: linearSpace) ?? image
            }
        }
        guard !image.extent.isInfinite, !image.extent.isEmpty else { throw MobileFailure.message("照片尺寸无效。") }
        var framedPortrait: Bool?
        if edit.edgeEnabled {
            let extent = image.extent
            image = image.transformed(by: .init(translationX: -extent.minX,y: -extent.minY))
            let framing = MobileGeometry.plan(width: Int(extent.width), height: Int(extent.height),
                                               edit: edit.gateFramingEdit, longEdge: nil)
            framedPortrait = framing.canvasHeight > framing.canvasWidth
            if !framing.sourceFromOutput.isIdentity {
                image = image.clampedToExtent().transformed(by: framing.sourceToOutputForCoreImage)
                    .cropped(to: CGRect(x: 0,y: 0,width: framing.width,height: framing.height))
            }
        }
        // A film gate has a physical aspect ratio. Crop the incoming scene,
        // never stretch it or force an arbitrary edge onto a different gate.
        let gateExtent = image.extent
        if let aspect = edit.orientedGateAspect(turnedPortrait: framedPortrait ?? (gateExtent.height > gateExtent.width)) {
            let extent = gateExtent
            var w = extent.width, h = extent.height
            if w/h > aspect { w = h*aspect } else { h = w/aspect }
            image = image.cropped(to: CGRect(x: extent.midX-w/2, y: extent.midY-h/2, width: w, height: h).integral)
        }
        var extent = image.extent
        image = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
        if let limit {
            let scale = min(1, CGFloat(limit)/max(extent.width, extent.height))
            if scale < 1 { image = image.transformed(by: .init(scaleX: scale, y: scale)) }
        }
        extent = image.extent
        return image.cropped(to: CGRect(x: 0, y: 0, width: floor(extent.width), height: floor(extent.height)))
    }

    func raster(_ image: CIImage, linear: Bool, token: MobileCancellation, exportSource: ExportSource? = nil,
                progress: @Sendable (_ completedRows: Int, _ totalRows: Int) -> Void = { _, _ in }) throws -> (raster: MappedRaster, width: Int, height: Int) {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        let bytesPerPixel = linear ? 16 : 8
        let rowBytes = width*bytesPerPixel
        let raster = try MappedRaster(device: device, byteCount: height*rowBytes)
        let bandRows = Self.bandRows(rowBytes: rowBytes, exportSource: exportSource)
        // Rendering bounded destinations avoids a second full float bitmap.
        // A RAW decoder may still retain a whole demosaic: admission includes it.
        for y in stride(from: 0, to: height, by: bandRows) {
            try token.check()
            let rows = min(bandRows, height-y)
            autoreleasepool {
                context.render(image, toBitmap: raster.pointer.advanced(by: y*rowBytes), rowBytes: rowBytes,
                    bounds: CGRect(x: 0, y: height-y-rows, width: width, height: rows),
                    format: linear ? .RGBAf : .RGBA16, colorSpace: linear ? linearSpace : workingSpace)
            }
            try token.check()
            progress(y+rows, height)
        }
        try raster.syncAndEvict()
        return (raster, width, height)
    }

    private static func bandRows(rowBytes: Int, exportSource: ExportSource?) -> Int {
        let previewRows = 64
        guard let exportSource else { return previewRows }
        // Fewer synchronous Core Image renders for export. Bound each band's
        // destination and leave extra headroom for RAW demosaic scratch.
        let budget: (bytes: Int, rows: Int) = switch exportSource {
        case .raw: (16*1024*1024, 128)
        case .encoded: (32*1024*1024, 256)
        }
        let fittingRows = min(budget.rows, budget.bytes/rowBytes)
        if fittingRows < previewRows { return max(1, fittingRows) }
        return fittingRows/previewRows*previewRows
    }
}
