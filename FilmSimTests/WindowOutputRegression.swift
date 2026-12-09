// Real-GPU full-buffer/windowed-output agreement gate. From repository root:
// xcrun swiftc -D WINDOW_OUTPUT_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-window-module-cache \
//   -import-objc-header 'FilmSim/Rendering/FilmSim-Bridging-Header.h' \
//   -I engine/include 'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Model/MobileGeometry.swift' \
//   'FilmSim/Storage/MobileLibrary.swift' \
//   'FilmSim/Storage/MobileLibraryDeletion.swift' \
//   'FilmSim/Storage/MobileCaptureStore.swift' \
//   'FilmSim/Storage/MobileThumbnailStore.swift' \
//   'FilmSim/Storage/MobilePhotoLibrarySaver.swift' \
//   'FilmSim/Rendering/MappedRaster.swift' \
//   'FilmSim/Rendering/MobileColourTransform.swift' \
//   'FilmSim/Rendering/MobilePostProcessor.swift' \
//   'FilmSim/Rendering/MobileImageDecoder.swift' \
//   'FilmSim/Export/ExportRaster.swift' \
//   'FilmSimTests/WindowOutputRegression.swift' \
//   'FilmSimTests/SourceFramingRegression.swift' \
//   /tmp/export-pipeline-engine.dylib -o /tmp/filmsim-window-check
// CFFIXED_USER_HOME=/tmp/filmsim-window-home /tmp/filmsim-window-check \
//   'FilmSim/Rendering/MobileOutput.metal' engine/resources
//
// Compile the production shader at runtime for tests only; no product metallib
// is generated. The production MappedRaster, postprocessor and output transform
// are used directly. Foundation Documents is isolated under /tmp so personal
// image libraries are never touched. This checks exact pre-codec bytes, not JPEG.
#if WINDOW_OUTPUT_REGRESSION
import Foundation
import Metal

private struct WindowFailure: Error, CustomStringConvertible {
    let description: String
}
private final class GeometryScanRows {
    var width = 0, height = 0
    var pixels: [UInt16] = []
    func accept(_ rows: spk_row_span) -> Int32 {
        guard let source = rows.rgba16 else { return 1 }
        if pixels.isEmpty {
            width = Int(rows.width); height = Int(rows.height)
            pixels = [UInt16](repeating: 0,count: width*height*4)
        }
        for r in 0..<Int(rows.rows) {
            _ = pixels.withUnsafeMutableBytes { destination in
                memcpy(destination.baseAddress!.advanced(by: (Int(rows.y0)+r)*width*8),
                    source.advanced(by: r*Int(rows.row_stride_px)*4),width*8)
            }
        }
        return 0
    }
}

@main enum WindowOutputRegression {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw WindowFailure(description: "usage: window-check shader.metal engine/resources")
        }
        let documents = MobileLibrary.folder.path
        guard documents.hasPrefix("/tmp/") || documents.hasPrefix("/private/tmp/") else {
            throw WindowFailure(description: "Use CFFIXED_USER_HOME=/tmp/...; refusing to write a personal Documents folder")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw WindowFailure(description: "No Metal device") }
        guard let engine = spk_engine_create(CommandLine.arguments[2], Unmanaged.passUnretained(device).toOpaque()) else {
            throw WindowFailure(description: "Engine: \(String(cString: spk_last_error(nil)))")
        }
        defer { spk_engine_destroy(engine) }
        let options = MTLCompileOptions()
        if #available(macOS 15.0, iOS 18.0, *) {
            options.mathMode = .safe; options.mathFloatingPointFunctions = .precise
        } else { options.fastMathEnabled = false }
        let library = try device.makeLibrary(source: String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8), options: options)
        let post = try MobilePostProcessor(device: device, engine: engine, library: library)
        var comparisons = 0, bands = 0

        func source(width: Int, height: Int) throws -> (MappedRaster, MTLBuffer, Int) {
            let mapped = try MappedRaster(device: device, byteCount: width * height * 8, gpuVisible: false)
            let destination = mapped.pointer.assumingMemoryBound(to: UInt16.self)
            let stride = width + 7
            var padded = [UInt16](repeating: 0xDEAD, count: stride * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    for c in 0..<3 {
                        let value = UInt16((x * 353 + y * 997 + c * 15017 + (x*y)%317) % 65536)
                        destination[(y*width+x)*4+c] = value
                        padded[(y*stride+x)*4+c] = value
                    }
                    destination[(y*width+x)*4+3] = 65535
                    padded[(y*stride+x)*4+3] = 65535
                }
            }
            guard let full = device.makeBuffer(bytes: padded, length: padded.count*2, options: .storageModeShared) else {
                throw WindowFailure(description: "Cannot create baseline input")
            }
            return (mapped, full, stride)
        }

        func compare(_ mapped: MappedRaster, _ full: MTLBuffer, stride: Int, width: Int, height: Int,
                     edit: MobileEdit, longEdge: Int?, target: MobileColorSpace = .sRGB,
                     format: MobileExportFormat) throws {
            let size = post.dimensions(width: width, height: height, edit: edit, longEdge: longEdge)
            for y in Swift.stride(from: 0, to: size.height, by: 64) {
                let rows = min(64, size.height-y)
                let reference = try post.render(source: full, width: width, height: height, rowStridePixels: stride,
                    edit: edit, colorSpace: target, format: format, y: y, rows: rows, longEdge: longEdge)
                let window = try post.renderWindow(source: mapped, width: width, height: height,
                    edit: edit, colorSpace: target, format: format, y: y, rows: rows, longEdge: longEdge)
                guard reference.y == window.y, reference.rows == window.rows,
                      reference.rowBytes == window.rowBytes, reference.data.count == window.data.count else {
                    throw WindowFailure(description: "Window strip metadata mismatch")
                }
                if reference.data != window.data {
                    let offset = zip(reference.data, window.data).enumerated().first { $0.element.0 != $0.element.1 }!.offset
                    throw WindowFailure(description: "Window mismatch turn=\(edit.quarterTurns) hflip=\(edit.flipHorizontal) vflip=\(edit.flipVertical) crop=\(edit.cropAspect) limit=\(String(describing:longEdge)) format=\(format) y=\(y) scalar=\(offset) ref=\(reference.data[offset]) window=\(window.data[offset])")
                }
                guard post.lastWindowMaximumInputBytes <= MobilePostProcessor.maximumInputWindowBytes else {
                    throw WindowFailure(description: "Window exceeded its hard GPU staging budget")
                }
                bands += 1
            }
            comparisons += 1
        }

        var edit = MobileEdit()
        edit.postExposure = 0.13; edit.contrast = 0.19; edit.shadows = 0.23; edit.highlights = -0.17
        edit.temperature = 0.08; edit.tint = -0.05; edit.saturation = 0.07; edit.vibrance = 0.2
        edit.vignette = 0.63; edit.curves = .soft
        edit.curves.blue = [.init(x:0,y:0.02),.init(x:0.31,y:0.27),.init(x:1,y:0.96)]
        // An independent integer-pixel crop reference catches the old shader's
        // missing explicit crop, even if full/window paths agree with each other.
        try autoreleasepool {
            let (_,full,stride) = try source(width: 512,height: 512)
            let input = full.contents().assumingMemoryBound(to: UInt16.self)
            for turns in 0..<4 { for flags in 0..<4 {
                var value = MobileEdit(); value.cropX = 0.125; value.cropY = 0.25
                value.cropWidth = 0.5; value.cropHeight = 0.5; value.quarterTurns = turns
                value.flipHorizontal = flags&1 != 0; value.flipVertical = flags&2 != 0
                let plan = MobileGeometry.plan(width: 512,height: 512,edit: value,longEdge: nil)
                var pixels = [UInt16](repeating: 0,count: plan.width*plan.height*4)
                for y in 0..<plan.height { for x in 0..<plan.width {
                    let p = plan.sourcePoint(x:Double(x),y:Double(y))
                    let sx = Int(p.x.rounded()), sy = Int(p.y.rounded())
                    for c in 0..<4 { pixels[(y*plan.width+x)*4+c] = input[(sy*stride+sx)*4+c] }
                } }
                let cropped = device.makeBuffer(bytes: pixels,length: pixels.count*2,options: .storageModeShared)!
                for y in Swift.stride(from:0,to:plan.height,by:64) {
                    let rows = min(64,plan.height-y)
                    let actual = try post.render(source: full,width:512,height:512,rowStridePixels:stride,
                        edit:value,colorSpace:.proPhoto,format:.tiff,y:y,rows:rows,longEdge:nil)
                    let reference = try post.render(source: cropped,width:plan.width,height:plan.height,rowStridePixels:plan.width,
                        edit:MobileEdit(),colorSpace:.proPhoto,format:.tiff,y:y,rows:rows,longEdge:nil)
                    guard actual.data == reference.data else { throw WindowFailure(description:"Explicit off-center crop/visual flip mapping ignored or transposed") }
                }
            } }
        }
        print("PASS independent off-center crop/quarter/visual-flip reference")
        if ProcessInfo.processInfo.environment["FILMSIM_GEOMETRY_PROBE_ONLY"] == "1" { return }
        for (width,height) in [(517,391),(391,517)] {
            try autoreleasepool {
                let (mapped, full, stride) = try source(width: width, height: height)
                for turns in 0..<4 {
                    for flips in 0..<4 {
                        for aspect in ["original","1:1","4:5","16:9"] {
                            for limit in [Int?.none,Int?.some(137)] {
                                for format in [MobileExportFormat.jpeg,.tiff] {
                                    var value = edit; value.quarterTurns = turns
                                    value.flipHorizontal = flips & 1 != 0; value.flipVertical = flips & 2 != 0
                                    value.cropAspect = aspect
                                    try autoreleasepool {
                                        try compare(mapped, full, stride: stride, width: width, height: height,
                                            edit: value, longEdge: limit, format: format)
                                    }
                                }
                            }
                        }
                    }
                }
                for angle in [-37.2,0.25,45.0] { for turns in 0..<4 { for flags in 0..<4 {
                    for rect in [CGRect(x:0,y:0,width:1,height:1),CGRect(x:0.07,y:0.19,width:0.67,height:0.53)] {
                        var value = edit; value.rotationDegrees = angle; value.quarterTurns = turns
                        value.flipHorizontal = flags&1 != 0; value.flipVertical = flags&2 != 0
                        value.cropX = rect.minX; value.cropY = rect.minY; value.cropWidth = rect.width; value.cropHeight = rect.height
                        try compare(mapped,full,stride:stride,width:width,height:height,edit:value,longEdge:nil,
                            format:flags&1 == 0 ? .jpeg : .tiff)
                    }
                } } }
            }
        }
        // A severe downsample produces a source footprint >16 MiB for a
        // 64-output-row request, exercising renderWindow's internal split.
        try autoreleasepool {
            let (mapped,full,stride) = try source(width: 2049, height: 1025)
            for turns in [0,1] {
                for target in MobileColorSpace.allCases {
                    for format in [MobileExportFormat.jpeg,.tiff] {
                        var value = edit; value.quarterTurns = turns
                        try compare(mapped, full, stride: stride, width: 2049, height: 1025,
                            edit: value, longEdge: 128, target: target, format: format)
                    }
                }
            }
        }
        // Render a real physical film edge/date, then rotate/crop the complete
        // scan. Output geometry must neither ignore nor reconstruct its border.
        try autoreleasepool {
            let input = (0..<(300*200*3)).map { Float($0%337)/173 }
            var message: UnsafeMutablePointer<CChar>?
            let session = input.withUnsafeBufferPointer { pixels -> OpaquePointer? in
                var image = spk_image(data:pixels.baseAddress,width:300,height:200,channels:3)
                return spk_open(engine,&image,#"{"grain_active":false,"glare_active":false,"overscan_active":true,"overscan_format":"135","date_imprint_active":true,"date_imprint_text":"'26 11 05"}"#,&message)
            }
            if let message { spk_string_free(message) }
            guard let session else { throw WindowFailure(description:"Cannot open edge fixture") }
            defer { spk_session_release(session) }
            let scan = GeometryScanRows(); var metadata = spk_result()
            let status = spk_reprint_rows(session,"full",64,{ context,rows in
                guard let context,let rows else { return 1 }
                return Unmanaged<GeometryScanRows>.fromOpaque(context).takeUnretainedValue().accept(rows.pointee)
            },Unmanaged.passUnretained(scan).toOpaque(),&metadata)
            guard status == SPK_OK else { throw WindowFailure(description:"Cannot render edge fixture") }
            let mapped = try MappedRaster(device:device,byteCount:scan.width*scan.height*8,gpuVisible:false)
            _ = scan.pixels.withUnsafeBytes { memcpy(mapped.pointer,$0.baseAddress!,scan.width*scan.height*8) }
            let full = device.makeBuffer(bytes:scan.pixels,length:scan.pixels.count*2,options:.storageModeShared)!
            for angle in [-31.5,0,17.2] {
                var value = edit; value.rotationDegrees = angle; value.quarterTurns = 1; value.edgeEnabled = true
                value.cropX = 0.12; value.cropY = 0.08; value.cropWidth = 0.73; value.cropHeight = 0.69
                try compare(mapped,full,stride:scan.width,width:scan.width,height:scan.height,edit:value,longEdge:nil,format:.tiff)
            }
        }
        print("Window output PASS: \(comparisons) configurations, \(bands) strips; RGBA8/RGB16 bytes match full GPU input across turns, flips, crop, resize, curves, vignette, tail and bounded-window subdivision")
        try SourceFramingCases.run(device: device)
    }
}
#endif
