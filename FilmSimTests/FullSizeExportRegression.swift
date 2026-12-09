// Real RAW → physical film/print → GPU grade → scanline JPEG on Simulator/Mac.
// Reads production sources and a built App's resources; no photograph is bundled.
// From repository root after building the FilmSim simulator target:
// python3 'Tools/check-full-export.py' --device <UDID> \
//   --derived-data /tmp/FilmSimBuildFix --output /tmp/filmsim-full-export \
//   --repeat 3 /path/to/sample.DNG
// Add --platform mac to exercise the same production renderer on macOS Metal.
// Add --crop-long-edge 2048 with a large RGB fixture to test the capped crop.
// The DEBUG measurement seam is explicitly enabled in this regression only.
#if FULL_SIZE_EXPORT_REGRESSION
import Foundation
import CoreImage
import ImageIO
import Metal
import Dispatch
import Darwin

private enum FullExportFailure: Error, CustomStringConvertible {
    case message(String)
    var description: String { switch self { case .message(let text): text } }
}
private func check(_ value: @autoclosure () throws -> Bool, _ text: String) throws {
    if try !value() { throw FullExportFailure.message(text) }
}
private final class FullExportProgressAudit: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [MobileExportProgress] = []
    private var prematureCompletion = false
    private let target: URL
    init(target: URL) { self.target = target }
    func accept(_ event: MobileExportProgress) {
        lock.lock()
        let changed = events.last?.stage != event.stage
        events.append(event)
        if event.stage == .completed && !FileManager.default.fileExists(atPath: target.path) { prematureCompletion = true }
        lock.unlock()
        if changed { print("FULL_EXPORT_PHASE",event.stage.rawValue,"fraction",event.fraction.map(String.init(describing:)) ?? "busy") }
    }
    func validate() throws {
        lock.lock(); let captured = events; let early = prematureCompletion; lock.unlock()
        try check(!early && captured.last?.stage == .completed, "Completion preceded file publication")
        try check(captured.filter { $0.stage == .completed }.count == 1, "Export reported completion more than once")
        for stage: MobileExportStage in [.decoding,.scanning,.encoding] {
            let rows = captured.filter { $0.stage == stage && $0.completedUnits != nil }
            try check(!rows.isEmpty && rows.last?.fraction == 1, "Missing real row progress for \(stage.rawValue)")
            try check(rows.allSatisfy { $0.totalUnits! > 0 && $0.completedUnits! <= $0.totalUnits! }, "Invalid row progress")
        }
        try check(captured.contains { $0.stage == .developing && $0.fraction == nil }, "Physical render must be honestly indeterminate")
        try check(captured.contains { $0.stage == .writing && $0.fraction == nil }, "File finalization must be honestly indeterminate")
    }
}
private func exactRead(_ file: FileHandle, _ count: Int) throws -> Data {
    var result = Data()
    while result.count < count {
        guard let next = try file.read(upToCount: count-result.count), !next.isEmpty else {
            throw FullExportFailure.message("JPEG header ended unexpectedly")
        }
        result.append(next)
    }
    return result
}
private func checkJPEG(_ url: URL, width: Int, height: Int, profile: Data) throws -> UInt64 {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let size = try file.seekToEnd()
    try check(size > 4, "JPEG is empty")
    try file.seek(toOffset: size-2)
    try check(try exactRead(file, 2) == Data([0xff,0xd9]), "JPEG missing complete EOI marker")
    try file.seek(toOffset: 0)
    try check(try exactRead(file, 2) == Data([0xff,0xd8]), "JPEG missing SOI marker")
    var icc: [Int: Data] = [:], iccCount = 0
    var sawBaseline = false
    while true {
        let prefix = try exactRead(file, 1)[0]
        try check(prefix == 0xff, "Malformed JPEG header marker")
        var marker = try exactRead(file, 1)[0]
        while marker == 0xff { marker = try exactRead(file, 1)[0] }
        if marker == 0xda { break }
        try check(marker != 0xd9, "JPEG ended before image scan")
        if marker == 0x01 || (0xd0...0xd7).contains(marker) { continue }
        let length = try exactRead(file, 2)
        let count = Int(length[0])*256+Int(length[1])
        try check(count >= 2, "JPEG marker length invalid")
        let data = try exactRead(file, count-2)
        if marker == 0xc0 {
            try check(data.count >= 6 && data[0] == 8 && data[5] == 3, "JPEG must be baseline 8-bit RGB")
            let actualH = Int(data[1])*256+Int(data[2]), actualW = Int(data[3])*256+Int(data[4])
            try check(actualW == width && actualH == height, "JPEG SOF dimensions differ from full output plan")
            sawBaseline = true
        }
        if marker == 0xe2 && data.count >= 14 && data.prefix(12) == Data("ICC_PROFILE\0".utf8) {
            let index = Int(data[12]), total = Int(data[13])
            try check(index > 0 && total > 0 && index <= total && icc[index] == nil, "Invalid JPEG ICC chunks")
            try check(iccCount == 0 || iccCount == total, "Inconsistent JPEG ICC chunk count")
            iccCount = total; icc[index] = data.subdata(in: 14..<data.count)
        }
    }
    try check(sawBaseline && iccCount > 0 && icc.count == iccCount, "JPEG missing baseline scan or ICC")
    var joined = Data()
    for index in 1...iccCount { joined.append(icc[index]!) }
    try check(joined == profile, "JPEG did not preserve requested ICC profile")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any] else {
        throw FullExportFailure.message("ImageIO cannot read exported JPEG")
    }
    try check(properties[kCGImagePropertyPixelWidth] as? Int == width && properties[kCGImagePropertyPixelHeight] as? Int == height,
              "ImageIO dimensions differ from encoded output plan")
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    try check(orientation == 1, "JPEG retains an unapplied source orientation")
    let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                  kCGImageSourceThumbnailMaxPixelSize:320,
                                  kCGImageSourceShouldCacheImmediately:true]
    try check(CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) != nil,
              "JPEG cannot be decoded at thumbnail size")
    return size
}

/// Closes GPU admission from inside the renderer's own progress callback, so
/// the gate check lands in the middle of a banded export rather than at a
/// timing the harness has to guess.
private final class GateCloseGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let gate: MobileGPUSubmissionGate
    private var closed = false
    init(gate: MobileGPUSubmissionGate) { self.gate = gate }
    /// Closes on the first engine-driven developing event, not the reporter's
    /// stage entry: the entry happens before the engine is asked to render, and
    /// a gate closed there would stop the export at its pre-render check
    /// instead of exercising the engine's own commit gate.
    func observe(_ event: MobileExportProgress) {
        guard event.stage == .developing, event.fraction != nil else { return }
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        if first { gate.update(foreground: false) }
    }
    var didClose: Bool {
        lock.lock()
        let value = closed
        lock.unlock()
        return value
    }
}

private func catalog(_ app: URL) throws -> [MobileStock] {
    struct Row: Decodable { let id:String; let name:String; let stage:String; let type:String?; let monochrome:Bool?; let targetPrint:String? }
    struct Rows: Decodable { let stocks:[Row] }
    let rows = try JSONDecoder().decode(Rows.self,from:Data(contentsOf:app.appendingPathComponent("SpektraResources/StockCatalog.json")))
    return rows.stocks.map { MobileStock(id:$0.id,name:$0.name,isFilm:$0.stage=="filming",
        isMonochrome:$0.monochrome ?? false,isPositive:$0.type=="positive",targetPrint:$0.targetPrint) }
}

@main enum FullSizeExportRegression {
    static func main() async throws {
        setbuf(stdout,nil)
        let arguments = CommandLine.arguments
        guard arguments.count >= 6 else {
            throw FullExportFailure.message("usage: FullSizeExportRegression App.app output-folder repeat quarter-turns [--crop-long-edge pixels] files...")
        }
        let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        #if os(macOS)
        try check(documents.path.hasPrefix("/tmp/") || documents.path.hasPrefix("/private/tmp/") || documents.path.hasPrefix("/var/folders/") || documents.path.hasPrefix("/private/var/folders/"),
                  "Refusing to import outside isolated temporary macOS documents")
        #else
        try check(documents.path.contains("CoreSimulator"), "Refusing to import outside an iOS Simulator documents folder")
        #endif
        #if DEBUG
        setenv("FILMSIM_EXPORT_MEASURE","1",1)
        #endif
        let app = URL(fileURLWithPath:arguments[1],isDirectory:true)
        let output = URL(fileURLWithPath:arguments[2],isDirectory:true)
        let repetitions = max(1,Int(arguments[3]) ?? 1), turns = Int(arguments[4]) ?? 0
        var files = arguments.dropFirst(5)
        var cropLongEdge: Int?
        if files.first == "--crop-long-edge" {
            guard files.count >= 3, let cap = Int(files[files.startIndex + 1]), cap > 0 else {
                throw FullExportFailure.message("A positive crop size and at least one fixture are required")
            }
            cropLongEdge = cap
            files = files.dropFirst(2)
        }
        let stocks = try catalog(app)
        #if os(macOS)
        guard let device = MTLCreateSystemDefaultDevice(),
              let shader = ProcessInfo.processInfo.environment["FILMSIM_TEST_POST_SHADER"] else {
            throw FullExportFailure.message("Mac regression requires Metal and production shader path")
        }
        let compile = MTLCompileOptions(); compile.fastMathEnabled = false
        let library = try await device.makeLibrary(source:String(contentsOfFile:shader,encoding:.utf8),options:compile)
        let renderer = MobileRenderer(resourceDirectory:app.appendingPathComponent("SpektraResources/engine"),postLibrary:library)
        #else
        let renderer = MobileRenderer(resourceDirectory:app.appendingPathComponent("SpektraResources/engine"),
                                      postLibraryURL:app.appendingPathComponent("default.metallib"))
        #endif
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let runFolder = output.appendingPathComponent("run-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:runFolder,withIntermediateDirectories:true)
        print("FULL_EXPORT_RUN",runFolder.path,"repetitions",repetitions,"quarterTurns",turns)
        var failures = 0, number = 0
        for repetition in 1...repetitions {
            for path in files {
                number += 1
                let source = URL(fileURLWithPath:path)
                let destination = runFolder.appendingPathComponent(String(format:"%03d",number)+"_"+source.deletingPathExtension().lastPathComponent+".jpg")
                var imported: MobilePhoto?
                let started = DispatchTime.now().uptimeNanoseconds
                let label = "\(number):\(source.lastPathComponent)"
                let heartbeat = DispatchSource.makeTimerSource(queue:DispatchQueue.global(qos:.utility))
                heartbeat.schedule(deadline:.now()+10,repeating:10)
                heartbeat.setEventHandler { print("FULL_EXPORT_RUNNING",label,"elapsedSeconds",Double(DispatchTime.now().uptimeNanoseconds-started)/1e9) }
                heartbeat.resume()
                defer {
                    heartbeat.setEventHandler {}; heartbeat.cancel()
                    if let imported { try? FileManager.default.removeItem(at:imported.sourceURL); try? FileManager.default.removeItem(at:imported.thumbnailURL) }
                }
                do {
                    print("FULL_EXPORT_IMPORT",label,"repeat",repetition)
                    var photo = try await renderer.importFile(source)
                    imported = photo
                    photo.edit.filmStock = stocks.contains(where:{$0.id=="cinestill_800t"}) ? "cinestill_800t" : "kodak_portra_400"
                    photo.edit.printStock = stocks.first(where:{$0.id==photo.edit.filmStock})?.targetPrint ?? "kodak_portra_endura"
                    photo.edit.edgeEnabled = cropLongEdge == nil; photo.edit.edgeFormat = "135_full"; photo.edit.edgeFrame = number
                    photo.edit.grainActive = true; photo.edit.halationActive = true; photo.edit.glareActive = true
                    photo.edit.dateEnabled = true; photo.edit.dateUseShot = false
                    photo.edit.dateDate = Date(timeIntervalSince1970:1793836800)
                    photo.edit.quarterTurns = turns; photo.edit.curves = .soft; photo.edit.vignette = 0.1
                    if cropLongEdge != nil {
                        photo.edit.cropAspect = "free"
                        photo.edit.cropX = 0.25; photo.edit.cropY = 0.25
                        photo.edit.cropWidth = 0.5; photo.edit.cropHeight = 0.5
                    }
                    var options = MobileExportOptions(); options.format = .jpeg; options.longEdge = cropLongEdge
                    let external = ExportMemoryMetrics(label:"full-export-\(number)",reportURL:destination.deletingPathExtension().appendingPathExtension("external-memory.json"))
                    let audit = FullExportProgressAudit(target: destination)
                    do {
                        let saved = try await renderer.export(photo:photo,options:options,catalog:stocks,to:destination,
                            token:MobileCancellation(), status: { audit.accept($0) }) { fraction in
                                if fraction == 0.02 || fraction == 0.55 || fraction >= 1 { print("FULL_EXPORT_PROGRESS",label,fraction) }
                            }
                        external.finish(success:true)
                        try audit.validate()
                        guard let expected = await renderer.lastExportPixelSize else { throw FullExportFailure.message("Renderer did not report planned output geometry") }
                        if let cropLongEdge {
                            let cropWidth = Double(turns % 2 == 0 ? photo.width : photo.height) / 2
                            let cropHeight = Double(turns % 2 == 0 ? photo.height : photo.width) / 2
                            let scale = min(1, Double(cropLongEdge) / max(cropWidth, cropHeight))
                            let requiredWidth = max(1, Int((cropWidth * scale).rounded()))
                            let requiredHeight = max(1, Int((cropHeight * scale).rounded()))
                            try check(max(expected.width, expected.height) == max(requiredWidth, requiredHeight) &&
                                      abs(expected.width - requiredWidth) <= 1 && abs(expected.height - requiredHeight) <= 1,
                                      "Capped crop has incorrect output size: \(expected.width)×\(expected.height), expected \(requiredWidth)×\(requiredHeight)")
                        } else {
                            try check(max(expected.width,expected.height) >= max(photo.width,photo.height), "Full-resolution export unexpectedly reduced the source long edge")
                        }
                        let bytes = try checkJPEG(saved,width:expected.width,height:expected.height,
                            profile:MobileColourTransform.iccProfile(for:options.colorSpace))
                        print("FULL_EXPORT_PASS",label,"source",photo.width,photo.height,"output",expected.width,expected.height,
                              "bytes",bytes,"elapsedSeconds",Double(DispatchTime.now().uptimeNanoseconds-started)/1e9,"file",saved.path)
                    } catch {
                        external.finish(success:false,error:error.localizedDescription)
                        throw error
                    }
                } catch {
                    failures += 1
                    print("FULL_EXPORT_FAIL",label,String(describing:error))
                }
            }
        }
        if ProcessInfo.processInfo.environment["FILMSIM_GATE_CHECK"] == "1" {
            try await gateCheck(renderer: renderer, runFolder: runFolder, stocks: stocks)
        }
        let released = ExportMemoryMetrics(label:"batch-release",reportURL:runFolder.appendingPathComponent("batch-release.json"))
        await renderer.releaseIdleResources()
        released.finish(success:true)
        print("FULL_EXPORT_COMPLETE","total",number,"failures",failures,"folder",runFolder.path)
        if failures>0 { exit(1) }
    }

    /// A scene transition must stop a running export at its next submission,
    /// leave no partial file behind, record the refusal in the diagnostics,
    /// and leave the renderer able to finish the same photo afterwards.
    private static func gateCheck(renderer: MobileRenderer, runFolder: URL,
                                  stocks: [MobileStock]) async throws {
        let source = runFolder.appendingPathComponent("gate-fixture.png")
        try makeGateFixture(source)
        var photo = try await renderer.importFile(source)
        defer {
            try? FileManager.default.removeItem(at: photo.sourceURL)
            try? FileManager.default.removeItem(at: photo.thumbnailURL)
        }
        photo.edit.filmStock = stocks.contains(where: { $0.id == "kodak_portra_400" })
            ? "kodak_portra_400" : (stocks.first?.id ?? photo.edit.filmStock)
        photo.edit.printStock = stocks.first(where: { $0.id == photo.edit.filmStock })?.targetPrint
            ?? photo.edit.printStock
        var options = MobileExportOptions(); options.format = .jpeg
        let destination = runFolder.appendingPathComponent("gate-check.jpg")
        let context = MobileExportDiagnosticContext.make(
            taskID: UUID().uuidString, engineBuild: String(cString: spk_build_info()),
            longEdge: nil, format: "jpeg", quality: options.quality, colorSpace: "sRGB",
            sourceWidth: photo.width, sourceHeight: photo.height, isRAW: false,
            photoID: photo.id.uuidString, filename: photo.filename, scenePhase: "active")
        let diagnostics = MobileExportDiagnostics(context: context)
        let guardBox = GateCloseGuard(gate: renderer.gpuGate)
        var cancelled = false
        do {
            _ = try await renderer.export(photo: photo, options: options, catalog: stocks,
                to: destination, token: MobileCancellation(), diagnostics: diagnostics,
                status: { event in guardBox.observe(event) })
        } catch is CancellationError {
            cancelled = true
        }
        try check(guardBox.didClose, "the developing phase never arrived, so admission was never closed")
        try check(cancelled, "a closed GPU gate did not cancel the export")
        try check(!FileManager.default.fileExists(atPath: destination.path),
                  "a refused submission still published a partial export file")
        let report = diagnostics.makeReport()
        try check(report.gpuSubmissions.contains { $0.status == "refused" },
                  "no refused submission was recorded: \(report.gpuSubmissions.map(\.status))")
        try check(report.interruptions.contains { $0.cause == "background" },
                  "the scene interruption was not recorded")
        let failureReport = destination.deletingPathExtension()
            .appendingPathExtension("failure-\(String(diagnostics.taskID.prefix(8))).memory.json")
        try check(FileManager.default.fileExists(atPath: failureReport.path),
                  "the interrupted attempt wrote no diagnostics report")
        // Admission must reopen cleanly: the same renderer then finishes the
        // photo, which is the resume path's underlying contract.
        renderer.gpuGate.update(foreground: true)
        let saved = try await renderer.export(photo: photo, options: options, catalog: stocks,
            to: destination, token: MobileCancellation())
        guard let size = await renderer.lastExportPixelSize else {
            throw FullExportFailure.message("the resumed export reported no output geometry")
        }
        let bytes = try checkJPEG(saved, width: size.width, height: size.height,
            profile: MobileColourTransform.iccProfile(for: options.colorSpace))
        print("FULL_EXPORT_GATE_PASS", "refused", report.gpuSubmissions.filter { $0.status == "refused" }.count,
              "output", size.width, size.height, "bytes", bytes, "failures", report.failures.count)
    }

    /// A 4096x3072 frame, above the engine's 8 MP banded-export threshold, so
    /// the gate is exercised on the path the incident used.
    private static func makeGateFixture(_ url: URL) throws {
        let width = 4096, height = 3072
        var pixels = [UInt8](repeating: 0, count: width*height*4)
        for y in 0..<height {
            for x in 0..<width {
                let position = (y*width+x)*4
                pixels[position] = UInt8((x*255)/width)
                pixels[position+1] = UInt8((y*255)/height)
                pixels[position+2] = UInt8(((x/64+y/64)%2)*80+60)
                pixels[position+3] = 255
            }
        }
        guard let colour = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: width*4, space: colour,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              // The PNG UTI, spelled out so this harness keeps its short
              // import list (UniformTypeIdentifiers is not imported here).
              let writer = CGImageDestinationCreateWithURL(url as CFURL,
                "public.png" as CFString, 1, nil) else {
            throw FullExportFailure.message("cannot create the gate-check fixture")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else {
            throw FullExportFailure.message("cannot write the gate-check fixture")
        }
    }
}
#endif
