#if DEBUG
import SwiftUI
import ImageIO

/// Local debug launch hook for device measurements. Normal launches never enter
/// this view. Fixtures live in an isolated Documents/FilmSimExportExperiment-*;
/// imported copies are never added to the user's saved photo library.
struct ExportExperimentView: View {
    @State private var status = "准备导出"
    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--session-export") {
            SessionExportExperimentView()
        } else {
            VStack(spacing: 16) { ProgressView(); Text(status).font(.system(size: 14)) }
                .preferredColorScheme(.dark)
                .task { await run() }
        }
    }
    private func run() async {
        struct Result: Codable {
            var file: String; var width: Int?; var height: Int?; var bytes: Int?; var error: String?
        }
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--filmsim-export-experiment"), flag+1 < args.count else { return }
        let name = args[flag+1]
        guard name.hasPrefix("FilmSimExportExperiment-"), !name.contains("/"), !name.contains("..") else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        let output = folder.appendingPathComponent("Results/Run-\(UUID().uuidString)", isDirectory: true)
        var results: [Result] = []
        let renderer = MobileRenderer()
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            #if os(iOS) && !targetEnvironment(simulator)
            if args.contains("--virtual-address-probe") {
                try MobileVirtualAddressProbe.run(reportURL: output.appendingPathComponent("virtual-address.json"))
                status = "地址映射测试完成"
                return
            }
            #endif
            var copiedEdit: MobileEdit?
            var librarySnapshot: MobilePhoto?
            var files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { MobileLibrary.rawExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            if let sourceFlag = args.firstIndex(of: "--library-fixture"), sourceFlag+1 < args.count {
                let library = try await renderer.loadLibrary()
                if let source = library.first(where: { $0.filename == args[sourceFlag+1] }) {
                    files = [source.sourceURL]
                    librarySnapshot = source
                    if args.contains("--copy-library-edit") { copiedEdit = source.edit }
                }
            }
            if let filter = args.firstIndex(of: "--only-fixture"), filter+1 < args.count {
                files = files.filter { $0.lastPathComponent == args[filter+1] }
            }
            let repeats = args.firstIndex(of: "--repeat-export").flatMap { $0+1 < args.count ? Int(args[$0+1]) : nil } ?? 1
            files = (0..<max(1,min(10,repeats))).flatMap { _ in files }
            let warmCount = args.firstIndex(of: "--warm-preview-count").flatMap { $0+1 < args.count ? Int(args[$0+1]) : nil } ?? 0
            let catalog = MobileStock.load()
            let batchMetrics = ExportMemoryMetrics(label: "batch", reportURL: output.appendingPathComponent("batch.memory.json"))
            for (index, source) in files.enumerated() {
                status = "正在导出 \(index+1) / \(files.count)"
                print("FilmSim experiment: starting \(index+1)/\(files.count) \(source.lastPathComponent)")
                do {
                    var photo = try await renderer.importFile(source)
                    if let librarySnapshot {
                        photo.filename = librarySnapshot.filename
                        photo.capturedAt = librarySnapshot.capturedAt
                    }
                    defer {
                        try? FileManager.default.removeItem(at: photo.sourceURL)
                        try? FileManager.default.removeItem(at: photo.thumbnailURL)
                    }
                    if let copiedEdit { photo.edit = copiedEdit }
                    if args.contains("--migrate-crop") {
                        photo.edit.edgeEnabled = false
                        photo.edit = MobileGeometry.enablingFilmEdge(edit: photo.edit, sourceWidth: photo.width, sourceHeight: photo.height)
                    } else if args.contains("--no-edge") {
                        photo.edit.edgeEnabled = false
                    } else { photo.edit.edgeEnabled = true }
                    if copiedEdit == nil {
                        photo.edit.dateEnabled = true; photo.edit.dateUseShot = false
                        photo.edit.dateDate = Date(timeIntervalSince1970: 1_700_000_000)
                        photo.edit.edgeFrame = index+1
                    }
                    if index == 0, warmCount > 0 {
                        let warmMetrics = ExportMemoryMetrics(label: "warm-preview", reportURL: output.appendingPathComponent("warm-preview.memory.json"))
                        for n in 0..<min(100,warmCount) {
                            var warm = photo.edit
                            warm.filmExposure = Double(n%5-2)*0.2
                            warm.edgeFog = Double(n%8)*0.5
                            warm.edgeCameraSeed = 1+n%3
                            _ = try await renderer.preview(photo: photo, edit: warm, catalog: catalog, token: MobileCancellation())
                            try await Task.sleep(for: .milliseconds(30))
                        }
                        warmMetrics.finish(success: true)
                        print("FilmSim experiment: completed warm previews \(warmCount)")
                    }
                    if args.contains("--geometry-regression") {
                        photo.edit.cropAspect = "free"
                        photo.edit.cropX = 0.1; photo.edit.cropY = 0.08
                        photo.edit.cropWidth = 0.78; photo.edit.cropHeight = 0.82
                        photo.edit.rotationDegrees = 17.5; photo.edit.quarterTurns = 1
                        photo.edit.flipHorizontal = true
                        photo.edit.edgeGate = "rounded"; photo.edit.edgeCameraSeed = 31
                        photo.edit.edgeFrameSeed = 97; photo.edit.edgeFrame = 8
                        photo.edit.edgeFog = 1.4; photo.edit.edgeLeaks = 0.8
                        if args.contains("--source-framing") {
                            photo.edit.edgeCropX = 0.12; photo.edit.edgeCropY = 0.08
                            photo.edit.edgeCropWidth = 0.76; photo.edit.edgeCropHeight = 0.82
                            photo.edit.edgeRotationDegrees = -11.5; photo.edit.edgeQuarterTurns = 1
                            photo.edit.edgeGateOrientation = "portrait"
                        }
                    }
                    var options = MobileExportOptions(); options.format = .jpeg; options.longEdge = nil
                    let prefix = repeats > 1 ? "\(index+1)_" : ""
                    let target = output.appendingPathComponent(prefix+(photo.filename as NSString).deletingPathExtension+".jpg")
                    let saved = try await renderer.export(photo: photo, options: options, catalog: catalog, to: target,
                        token: MobileCancellation(), progress: { _ in })
                    let expected = await renderer.lastExportPixelSize
                    guard let imageSource = CGImageSourceCreateWithURL(saved as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                          let w = properties[kCGImagePropertyPixelWidth] as? Int,
                          let h = properties[kCGImagePropertyPixelHeight] as? Int,
                          w == expected?.width, h == expected?.height,
                          CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary) != nil else {
                        throw MobileFailure.message("导出的 JPEG 尺寸或解码验证失败。")
                    }
                    let size = try saved.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    results.append(Result(file: source.lastPathComponent, width: w, height: h, bytes: size))
                    print("FilmSim experiment: PASS \(source.lastPathComponent) \(w)x\(h) bytes=\(size ?? 0)")
                } catch {
                    results.append(Result(file: source.lastPathComponent, error: error.localizedDescription))
                    print("FilmSim experiment: FAIL \(source.lastPathComponent) \(error.localizedDescription)")
                }
                try JSONEncoder().encode(results).write(to: output.appendingPathComponent("results.json"), options: .atomic)
            }
            await renderer.releaseIdleResources()
            batchMetrics.finish(success: results.allSatisfy { $0.error == nil })
            status = "已完成 \(results.filter { $0.error == nil }.count) / \(files.count)"
            print("FilmSim experiment: COMPLETE \(status)")
        } catch { status = error.localizedDescription; print("FilmSim experiment: ERROR \(status)") }
    }
}
#endif
