import Foundation
import Metal

/// Serial GPU post-processing. Its only resident output is the current band;
/// the input full-frame buffer is supplied/owned by the runtime's disk plane.
final class MobilePostProcessor {
    static let maximumInputWindowBytes = 16*1024*1024
    private(set) var lastWindowMaximumInputBytes = 0
    private(set) var lastWindowTileCount = 0
    private let device: MTLDevice
    private let engine: OpaquePointer
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    /// Foreground admission, installed by the renderer that owns this
    /// processor. Nil in a headless regression, where nothing changes scene.
    var submissionGate: MobileGPUSubmissionGate?
    private var transforms: [String: MobileColourTransform] = [:]
    private var cachedCurves: ToneCurves?
    private var curves: MTLBuffer?
    private var output: MTLBuffer?
    private var windowInput: MTLBuffer?
    private let lock = NSLock()

    init(device: MTLDevice, engine: OpaquePointer, library: MTLLibrary? = nil) throws {
        self.device = device
        self.engine = engine
        guard let queue = device.makeCommandQueue(),
              let library = library ?? device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "mobileOutput") else {
            throw MobileFailure.message("无法载入 Metal 照片后处理程序。")
        }
        self.queue = queue
        pipeline = try device.makeComputePipelineState(function: function)
    }

    func dimensions(width: Int, height: Int, edit: MobileEdit, longEdge: Int?) -> (width: Int, height: Int) {
        let geometry = MobileGeometry.plan(width: width, height: height, edit: edit, longEdge: longEdge)
        return (geometry.width, geometry.height)
    }

    func releaseExportWindow() { windowInput = nil }

    func render(source: MTLBuffer, width: Int, height: Int, rowStridePixels: Int,
                edit: MobileEdit, colorSpace: MobileColorSpace, format: MobileExportFormat,
                y: Int, rows: Int, longEdge: Int?, sourceRegion: CGRect? = nil,
                x: Int = 0, columns: Int? = nil) throws -> ExportStrip {
        lock.lock()
        defer { lock.unlock() }
        let inputW = sourceRegion.map { Int($0.width) } ?? width
        let inputH = sourceRegion.map { Int($0.height) } ?? height
        guard width > 0, height > 0, inputW > 0, inputH > 0, rowStridePixels >= inputW,
              rowStridePixels <= Int.max / 8 / inputH,
              source.length >= rowStridePixels * inputH * 8 else {
            throw MobileFailure.message("照片后处理输入像素不完整。")
        }
        let g = MobileGeometry.plan(width: width, height: height, edit: edit, longEdge: longEdge)
        let tileWidth = columns ?? g.width
        guard y >= 0, rows > 0, rows <= 64, y < g.height, rows <= g.height - y,
              x >= 0, tileWidth > 0, x < g.width, tileWidth <= g.width-x else {
            throw MobileFailure.message("照片后处理条带范围无效。")
        }
        let transform: MobileColourTransform
        if let hit = transforms[colorSpace.rawValue] { transform = hit }
        else {
            transform = try MobileColourTransform(device: device, engine: engine, target: colorSpace)
            transforms[colorSpace.rawValue] = transform
        }
        if cachedCurves != edit.curves || curves == nil {
            var table: [Float] = []
            table.reserveCapacity(4096)
            for channel in CurveChannel.allCases {
                for index in 0..<1024 { table.append(Float(edit.curves.sample(channel, at: Double(index) / 1023))) }
            }
            guard let buffer = device.makeBuffer(bytes: table, length: table.count * MemoryLayout<Float>.size,
                                                  options: .storageModeShared) else {
                throw MobileFailure.message("无法分配曲线查找表。")
            }
            curves = buffer
            cachedCurves = edit.curves
        }
        let outputRowBytes = tileWidth * (format == .tiff ? 6 : 4)
        let byteCount = outputRowBytes * rows
        if output == nil || output!.length < byteCount {
            output = device.makeBuffer(length: byteCount, options: .storageModeShared)
            output?.label = "Mobile output band"
        }
        guard let output, let curves, let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw MobileFailure.message("无法分配 Metal 导出条带。")
        }
        // scalar float[48], kept in the same order as MobileOutput.metal.
        let turns = (edit.quarterTurns % 4 + 4) % 4
        var parameters: [Float] = [
            Float(width), Float(height), Float(rowStridePixels), Float(g.width), Float(g.height),
            Float(y), Float(rows), Float(turns), edit.flipHorizontal ? 1 : 0, edit.flipVertical ? 1 : 0,
            Float(g.legacyCropX), Float(g.legacyCropY), Float(pow(2, edit.postExposure)),
            Float(edit.contrast), Float(edit.shadows), Float(edit.highlights),
            Float(edit.temperature), Float(edit.tint), Float(1 + edit.saturation),
            Float(edit.vibrance), Float(edit.vignette), format == .tiff ? 1 : 0,
            edit.curves == .identity ? 0 : 1
        ]
        parameters += Array(repeating: 0, count: 48 - parameters.count)
        if let sourceRegion {
            parameters[23] = 1; parameters[24] = Float(sourceRegion.minX); parameters[25] = Float(sourceRegion.minY)
        }
        parameters[26] = g.legacy ? 0 : 1
        parameters[27] = Float(x); parameters[28] = Float(tileWidth)
        for index in 0..<6 { parameters[29+index] = g.normalizedAffine[index] }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(source, offset: 0, index: 0)
        encoder.setBuffer(output, offset: 0, index: 1)
        parameters.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
        encoder.setBuffer(curves, offset: 0, index: 3)
        transform.uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 4) }
        encoder.setBuffer(transform.cmax, offset: 0, index: 5)
        let threadWidth = pipeline.threadExecutionWidth
        let threadHeight = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / threadWidth))
        // The output kernel bounds-checks each band, so padded uniform groups
        // avoid requiring nonuniform dispatch without changing output pixels.
        encoder.dispatchThreadgroups(MTLSize(width: (tileWidth - 1) / threadWidth + 1,
                                    height: (rows - 1) / threadHeight + 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1))
        encoder.endEncoding()
        // The export's last GPU commit before the file encoder runs. Checked
        // here, at the commit itself, so a scene transition that lands between
        // the caller's check and this line cannot reach the driver.
        try submissionGate?.requireForeground()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw MobileFailure.message(command.error?.localizedDescription ?? "Metal 照片后处理失败。")
        }
        return ExportStrip(y: y, rows: rows, rowBytes: outputRowBytes,
                           data: Data(bytes: output.contents(), count: byteCount))
    }

    /// The scan is a CPU/file mapping, not a full-image MTLBuffer. Only the
    /// source rectangle covering each output tile plus bilinear halo is uploaded.
    /// An arbitrary rotation can make even one full output row's AABB enormous,
    /// so tiles split in both axes instead of only reducing the output row count.
    func renderWindow(source: MappedRaster, width: Int, height: Int, edit: MobileEdit,
                      colorSpace: MobileColorSpace, format: MobileExportFormat,
                      y: Int, rows: Int, longEdge: Int?) throws -> ExportStrip {
        let g = MobileGeometry.plan(width: width, height: height, edit: edit, longEdge: longEdge)
        guard rows > 0, rows <= 64, y >= 0, y+rows <= g.height else { throw MobileFailure.message("输出条带范围无效。") }
        lastWindowMaximumInputBytes = 0; lastWindowTileCount = 0
        func renderTile(_ region: CGRect, x: Int, y: Int, columns: Int, rows: Int) throws -> ExportStrip {
            try Task.checkCancellation()
            let rw = Int(region.width), rh = Int(region.height), rowBytes = rw*8
            let inputBytes = rowBytes*rh
            if windowInput == nil || windowInput!.length < inputBytes {
                windowInput = nil
                windowInput = device.makeBuffer(length: inputBytes, options: .storageModeShared)
                windowInput?.label = "Mobile source window"
            }
            guard let windowInput else { throw MobileFailure.message("无法创建受限大小的输出采样缓冲区。") }
            let destination = windowInput.contents()
            let sourceOffset = (Int(region.minY)*width+Int(region.minX))*8
            if rw == width {
                memcpy(destination, source.pointer.advanced(by: sourceOffset), inputBytes)
            } else {
                for row in 0..<rh {
                    memcpy(destination.advanced(by: row*rowBytes),
                           source.pointer.advanced(by: sourceOffset+row*width*8), rowBytes)
                }
            }
            let result = try render(source: windowInput, width: width, height: height, rowStridePixels: rw,
                edit: edit, colorSpace: colorSpace, format: format, y: y, rows: rows,
                longEdge: longEdge, sourceRegion: region, x: x, columns: columns)
            lastWindowMaximumInputBytes = max(lastWindowMaximumInputBytes,inputBytes)
            lastWindowTileCount += 1
            return result
        }

        // Most bands fit as a single GPU dispatch. The encoder can consume
        // them directly, with no second allocation or packing copy.
        let band = g.sourceRegion(x: 0, y: y, width: g.width, height: rows)
        if Int(band.width*band.height)*8 <= Self.maximumInputWindowBytes {
            return try renderTile(band, x: 0, y: y, columns: g.width, rows: rows)
        }
        let bytesPerPixel = format == .tiff ? 6 : 4
        let outputRowBytes = g.width*bytesPerPixel
        var packed = Data(count: outputRowBytes*rows)
        func tile(_ x: Int, _ ty: Int, _ columns: Int, _ count: Int) throws {
            try Task.checkCancellation()
            let region = g.sourceRegion(x: x, y: ty, width: columns, height: count)
            let inputBytes = Int(region.width*region.height)*8
            if inputBytes > Self.maximumInputWindowBytes {
                if columns >= count && columns > 1 {
                    let left = columns/2
                    try tile(x,ty,left,count); try tile(x+left,ty,columns-left,count)
                } else if count > 1 {
                    let top = count/2
                    try tile(x,ty,columns,top); try tile(x,ty+top,columns,count-top)
                } else { throw MobileFailure.message("输出采样区域超过内存预算。") }
                return
            }
            let part = try autoreleasepool { try renderTile(region, x: x, y: ty, columns: columns, rows: count) }
            packed.withUnsafeMutableBytes { destination in
                part.data.withUnsafeBytes { source in
                    for row in 0..<count {
                        memcpy(destination.baseAddress!.advanced(by: (ty-y+row)*outputRowBytes+x*bytesPerPixel),
                               source.baseAddress!.advanced(by: row*part.rowBytes), columns*bytesPerPixel)
                    }
                }
            }
        }
        try tile(0,y,g.width,rows)
        return ExportStrip(y: y, rows: rows, rowBytes: outputRowBytes, data: packed)
    }
}
