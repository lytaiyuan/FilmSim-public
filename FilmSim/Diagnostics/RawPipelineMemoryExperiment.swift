#if DEBUG
import SwiftUI
import Foundation
import Metal
import CoreImage
import ImageIO
import Darwin
import UIKit

/// On-device baseline for the high-resolution RAW pipeline. This entry point
/// never opens the user's library: `--filmsim-raw-memory-experiment` redirects
/// `MobileLibrary.folder` to an isolated directory under Documents, and the
/// fixture is a caller-supplied DNG next to that directory.
///
/// It measures the production decoder, the production renderer admission and
/// the cache package path, then writes `report.json` beside the fixture and
/// prints one `RAWMEM ` JSON line per measurement so a console capture keeps
/// the evidence even when the process is terminated by memory pressure.
@MainActor
struct RawPipelineMemoryExperimentView: View {
    let folderName: String
    @State private var status = "准备测量"
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RAW 管线内存基线").font(.headline)
            Text(status).font(.system(size: 12, design: .monospaced))
            if finished { Text("测量完成。").foregroundStyle(.green) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preferredColorScheme(.dark)
        .task { await run() }
    }

    private func run() async {
        let resolved = folderName
        status = "测量中：\(resolved)"
        let summary = await RawPipelineMemoryRunner(folderName: resolved).run { line in
            status = line
        }
        status = summary
        finished = true
        try? await Task.sleep(for: .milliseconds(600))
        exit(0)
    }
}

// MARK: - Report

private struct RawMemoryDevice: Codable {
    var maxBufferLength: Int?
    var recommendedMaxWorkingSetSize: UInt64?
    var currentAllocatedSize: Int?
    var hasUnifiedMemory: Bool?
    var physicalMemoryBytes: UInt64
}

private struct RawMemoryFixture: Codable {
    var file: String
    var bytes: Int
    var nativeWidth: Int
    var nativeHeight: Int
    var embeddedPreviewWidth: Int?
    var embeddedPreviewHeight: Int?
}

private struct RawMemoryMeasurement: Codable {
    var label: String
    var kind: String
    var limit: Int?
    var width: Int
    var height: Int
    var durationMilliseconds: Double
    var startFootprintBytes: UInt64?
    var peakFootprintBytes: UInt64?
    var peakDeltaBytes: UInt64?
    var endFootprintBytes: UInt64?
    var startAvailableBytes: UInt64?
    var minimumAvailableBytes: UInt64?
    var endAvailableBytes: UInt64?
    var samples: Int
    var error: String?
}

private struct RawMemoryArtifact: Codable {
    var kind: String
    var path: String
    var relativePath: String
    var exists: Bool
    var bytes: Int?
    var width: Int?
    var height: Int?
    var typeIdentifier: String?
    var error: String?
}

private struct RawMemoryAdmission: Codable {
    var label: String
    var width: Int
    var height: Int
    var raw: Bool
    var edge: Bool
    var requiredBytes: UInt64
    var availableBytes: UInt64
    var diskBytes: UInt64
    var admitted: Bool
    var requiredGB: Double
    var availableGB: Double
}

private struct RawMemoryReport: Codable {
    var schemaVersion = 1
    var generatedAt: String
    var deviceModel: String
    var systemName: String
    var systemVersion: String
    var physicalMemoryBytes: UInt64
    var isolatedLibrary: String
    var deviceStats: RawMemoryDevice?
    var fixture: RawMemoryFixture?
    var secondaryFixture: RawMemoryFixture?
    var admissions: [RawMemoryAdmission] = []
    var measurements: [RawMemoryMeasurement] = []
    var decoderVersion: String?
    var supportedDecoderVersions: [String] = []
    var previewError: String?
    var thumbnailPackageDurationMilliseconds: Double?
    var thumbnailPackageGallery: String?
    var thumbnailCacheLookup: Bool?
    var thumbnailPackageFailures: [String] = []
    var artifacts: [RawMemoryArtifact] = []
    var completed = false
}

// MARK: - Runner

private final class RawPipelineMemoryRunner {
    private let folderName: String
    private var report = RawMemoryReport(
        generatedAt: ISO8601DateFormatter().string(from: Date()),
        deviceModel: UIDevice.current.model,
        systemName: UIDevice.current.systemName,
        systemVersion: UIDevice.current.systemVersion,
        physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        isolatedLibrary: "")
    private let catalog = MobileStock.load()

    init(folderName: String) { self.folderName = folderName }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var experimentDirectory: URL { documents.appendingPathComponent(folderName, isDirectory: true) }
    private var fixtureURL: URL { documents.appendingPathComponent("IMG_3524.DNG") }
    private var reportURL: URL { experimentDirectory.appendingPathComponent("report.json") }

    func run(status: @escaping (String) -> Void) async -> String {
        setvbuf(stdout, nil, _IONBF, 0)
        let log = { (line: String) in
            print("RAWMEMLOG \(line)"); fflush(stdout)
            Task { @MainActor in status(line) }
        }
        do {
            try prepareLibrary()
            report.isolatedLibrary = MobileLibrary.folder.path
            log("库目录 \(MobileLibrary.folder.path)")
            guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
                throw MobileFailure.message("缺少测试 DNG：\(fixtureURL.path)")
            }
            let size = try fixtureURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let native = try MobileLibrary.rawPixelSize(fixtureURL)
            report.fixture = RawMemoryFixture(file: fixtureURL.lastPathComponent, bytes: size,
                                             nativeWidth: native.width, nativeHeight: native.height)
            if let probe = CIRAWFilter(imageURL: fixtureURL) {
                report.decoderVersion = String(describing: probe.decoderVersion)
                report.supportedDecoderVersions = probe.supportedDecoderVersions.map { String(describing: $0) }
                log("decoderVersion=\(report.decoderVersion ?? "?") supported=\(report.supportedDecoderVersions)")
            }
            log("源图 \(native.width)x\(native.height) \(size) bytes")
            // Cold derived cache: only this isolated fixture's entries are
            // removed so the package timing and artifacts are freshly made.
            try? MobileThumbnailStore.remove(ids: [photo.id])
            MobileEditorSnapshotStore.remove(ids: [photo.id])
            writeReport()

            // Admitted plan values: the production gate reports these before
            // any decode. They explain the user-visible 2.4 GB message.
            for (label, limit) in [("preview-1536", 1536), ("thumbnail-1536", 1536)] {
                let ratio = min(1, Double(limit) / Double(max(native.width, native.height)))
                let w = max(1, Int(Double(native.width) * ratio)), h = max(1, Int(Double(native.height) * ratio))
                let plan = MobileMemoryPolicy.plan(width: w, height: h, raw: true, edge: false, format: .tiff,
                                                  available: availableMemory(),
                                                  originalWidth: native.width, originalHeight: native.height,
                                                  reducedDecode: true)
                report.admissions.append(.init(label: label, width: w, height: h, raw: true, edge: false,
                                               requiredBytes: plan.requiredBytes, availableBytes: plan.availableBytes,
                                               diskBytes: plan.diskBytes, admitted: plan.isAdmitted,
                                               requiredGB: Double(plan.requiredBytes) / 1_073_741_824,
                                               availableGB: Double(plan.availableBytes) / 1_073_741_824))
                log("\(label) 预检 required=\(plan.requiredBytes) available=\(plan.availableBytes) admitted=\(plan.isAdmitted)")
            }
            writeReport()

            guard let device = MTLCreateSystemDefaultDevice() else {
                throw MobileFailure.message("设备无 Metal。")
            }
            report.deviceStats = RawMemoryDevice(
                maxBufferLength: device.maxBufferLength,
                recommendedMaxWorkingSetSize: device.recommendedMaxWorkingSetSize,
                currentAllocatedSize: device.currentAllocatedSize,
                hasUnifiedMemory: device.hasUnifiedMemory,
                physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
            if let stats = report.deviceStats {
                log("Metal maxBufferLength=\(stats.maxBufferLength ?? 0) recommendedWorkingSet=\(stats.recommendedMaxWorkingSetSize ?? 0) "
                    + "allocated=\(stats.currentAllocatedSize ?? 0) unified=\(stats.hasUnifiedMemory ?? false)")
            }
            writeReport()

            // 1. Production decoder sweep. Smaller limits first so a later
            // memory kill leaves the earlier evidence on the console and disk.
            for limit in [512, 768, 1024, 1536, 2048] {
                let measurement = try measure(label: "decoder-limit\(limit)", kind: "decoder", limit: limit) {
                    let decoder = try MobileImageDecoder(device: device)
                    defer { decoder.context.clearCaches() }
                    let image = try decoder.image(self.photo, edit: self.photo.edit, limit: limit)
                    let raster = try decoder.raster(image, linear: true, token: MobileCancellation())
                    return (raster.width, raster.height)
                }
                report.measurements.append(measurement)
                emit(measurement, log: log)
                writeReport()
            }

            // 2. ImageIO embedded-preview path, a low-memory fallback candidate.
            for size in [4096, 1536, 384] {
                let measurement = try measure(label: "imageio-thumb\(size)", kind: "imageio", limit: size) {
                    let image = try Self.imageIOThumbnail(self.fixtureURL, maximumPixelSize: size)
                    return (image.width, image.height)
                }
                report.measurements.append(measurement)
                emit(measurement, log: log)
                writeReport()
            }
            if let embedded = try? Self.imageIOThumbnail(fixtureURL, maximumPixelSize: 16384) {
                report.fixture?.embeddedPreviewWidth = embedded.width
                report.fixture?.embeddedPreviewHeight = embedded.height
                log("内嵌预览 \(embedded.width)x\(embedded.height)")
            }

            // 2b. Optional 12 MP ProRAW fixture: distinguishes a decoder pool
            // proportional to native pixels from a fixed one.
            if FileManager.default.fileExists(atPath: secondaryFixtureURL.path) {
                let smallBytes = try secondaryFixtureURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let smallNative = try MobileLibrary.rawPixelSize(secondaryFixtureURL)
                report.secondaryFixture = RawMemoryFixture(file: secondaryFixtureURL.lastPathComponent, bytes: smallBytes,
                                                           nativeWidth: smallNative.width, nativeHeight: smallNative.height)
                try prepareLibrary(fixture: secondaryFixtureURL, name: "IMG_3524_12MP.DNG")
                let smallPhoto = photo(fixtureName: "IMG_3524_12MP.DNG")
                log("12MP 源图 \(smallNative.width)x\(smallNative.height) \(smallBytes) bytes")
                let smallRatio = min(1, 1536.0 / Double(max(smallNative.width, smallNative.height)))
                let smallWidth = max(1, Int(Double(smallNative.width) * smallRatio))
                let smallHeight = max(1, Int(Double(smallNative.height) * smallRatio))
                let smallPlan = MobileMemoryPolicy.plan(width: smallWidth, height: smallHeight, raw: true, edge: false,
                                                        format: .tiff, available: availableMemory(),
                                                        originalWidth: smallNative.width, originalHeight: smallNative.height,
                                                        reducedDecode: true)
                report.admissions.append(.init(label: "12mp-preview-1536", width: smallWidth, height: smallHeight,
                                               raw: true, edge: false, requiredBytes: smallPlan.requiredBytes,
                                               availableBytes: smallPlan.availableBytes, diskBytes: smallPlan.diskBytes,
                                               admitted: smallPlan.isAdmitted,
                                               requiredGB: Double(smallPlan.requiredBytes) / 1_073_741_824,
                                               availableGB: Double(smallPlan.availableBytes) / 1_073_741_824))
                for limit in [1536, nil] as [Int?] {
                    let label = limit.map(String.init) ?? "full"
                    let measurement = try measure(label: "decoder-12mp-limit\(label)", kind: "decoder", limit: limit) {
                        let decoder = try MobileImageDecoder(device: device)
                        defer { decoder.context.clearCaches() }
                        let image = try decoder.image(smallPhoto, edit: smallPhoto.edit, limit: limit)
                        let raster = try decoder.raster(image, linear: true, token: MobileCancellation())
                        return (raster.width, raster.height)
                    }
                    report.measurements.append(measurement)
                    emit(measurement, log: log)
                    writeReport()
                }
            }

            // 2c. Draft-mode comparison. The production decoder does not expose
            // draft mode, so this replicates its RAW filter setup with
            // isDraftModeEnabled = true (and reports that in the label).
            for limit in [1536, nil] as [Int?] {
                let label = limit.map(String.init) ?? "full"
                let measurement = try measure(label: "decoder-draft-\(label)", kind: "draft", limit: limit) {
                    try self.draftDecode(photo: self.photo, limit: limit, device: device)
                }
                report.measurements.append(measurement)
                emit(measurement, log: log)
                writeReport()
            }

            // 3. Production preview: this must fail at the current admission
            // gate. Record the exact Chinese message the user sees.
            let renderer = MobileRenderer()
            let previewMeasurement = try await measureAsync(label: "renderer-preview-1536", kind: "preview", limit: 1536) {
                let preview = try await renderer.preview(photo: self.photo, edit: self.photo.edit,
                                                         catalog: self.catalog, token: MobileCancellation())
                return (preview.texture.width, preview.texture.height)
            }
            report.measurements.append(previewMeasurement)
            report.previewError = previewMeasurement.error
            emit(previewMeasurement, log: log)
            writeReport()

            // 4. The cache package the library audit runs for every photo.
            var packageError: String?
            var packageGallery: URL?
            let packageStarted = DispatchTime.now()
            do {
                let result = try await renderer.prepareThumbnailPackage(photo: photo, catalog: catalog, preview: nil,
                                                                        timeZone: .current, token: MobileCancellation())
                packageGallery = result.gallery
                report.thumbnailPackageGallery = result.gallery?.lastPathComponent
                report.thumbnailPackageFailures = result.failures
            } catch { packageError = error.localizedDescription }
            report.thumbnailPackageDurationMilliseconds = milliseconds(packageStarted)
            if let packageError { report.thumbnailPackageFailures.append(packageError) }
            let cachedGalleryURL = (try? MobileThumbnailStore.existing(for: photo, timeZone: .current))
            report.thumbnailCacheLookup = cachedGalleryURL != nil
            let galleryURL = packageGallery ?? cachedGalleryURL
            let originalURL = (try? MobileEditorSnapshotStore.existing(for: photo, kind: .original, timeZone: .current))
            report.artifacts = [artifact(kind: "edited-thumbnail", url: galleryURL),
                                artifact(kind: "original-snapshot", url: originalURL)]
            for value in report.artifacts {
                log("产物 \(value.kind) exists=\(value.exists) bytes=\(value.bytes ?? -1) "
                    + "\(value.width ?? 0)x\(value.height ?? 0) type=\(value.typeIdentifier ?? "?") path=\(value.relativePath)")
            }
            log("缩略图包 \(report.thumbnailPackageDurationMilliseconds ?? -1) ms 失败=\(report.thumbnailPackageFailures) cacheLookup=\(report.thumbnailCacheLookup ?? false)")

            // 4b. Reduced-size JPEG export (decodeLimit 4096): the path the
            // reducedDecode admission branch now admits. Interactively sized
            // export must not regress into a jetsam on a 4 GB phone.
            var options = MobileExportOptions()
            options.longEdge = 4096
            options.format = .jpeg
            options.colorSpace = .sRGB
            let exportURL = experimentDirectory.appendingPathComponent("export-4096.jpg")
            try? FileManager.default.removeItem(at: exportURL)
            let exportMeasurement = try await measureAsync(label: "export-jpeg-4096", kind: "export", limit: 4096) {
                let written = try await renderer.export(photo: self.photo, options: options, catalog: self.catalog,
                                                        to: exportURL, token: MobileCancellation())
                guard let source = CGImageSourceCreateWithURL(written as CFURL,
                                                             [kCGImageSourceShouldCache: false] as CFDictionary),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                    throw MobileFailure.message("导出的 JPEG 无法被 ImageIO 读取。")
                }
                return ((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                        (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
            }
            report.measurements.append(exportMeasurement)
            report.artifacts.append(artifact(kind: "export-4096", url: exportURL))
            emit(exportMeasurement, log: log)
            writeReport()

            await renderer.releaseIdleResources()
            writeReport()

            // 5. Full-resolution decode last: it is the most likely jetsam.
            let full = try measure(label: "decoder-full", kind: "decoder", limit: nil) {
                let decoder = try MobileImageDecoder(device: device)
                defer { decoder.context.clearCaches() }
                let image = try decoder.image(self.photo, edit: self.photo.edit, limit: nil)
                let raster = try decoder.raster(image, linear: true, token: MobileCancellation())
                return (raster.width, raster.height)
            }
            report.measurements.append(full)
            emit(full, log: log)
            writeReport()

            // 6. Warm repeat: the first decode also builds Metal pipelines.
            let repeat1536 = try measure(label: "decoder-limit1536-repeat", kind: "decoder", limit: 1536) {
                let decoder = try MobileImageDecoder(device: device)
                defer { decoder.context.clearCaches() }
                let image = try decoder.image(self.photo, edit: self.photo.edit, limit: 1536)
                let raster = try decoder.raster(image, linear: true, token: MobileCancellation())
                return (raster.width, raster.height)
            }
            report.measurements.append(repeat1536)
            emit(repeat1536, log: log)
            report.completed = true
            writeReport()
            let summary = "完成：\(report.measurements.count) 项测量，报告 \(reportURL.path)"
            print("RAWMEMSUMMARY \(summary)")
            return summary
        } catch {
            report.thumbnailPackageFailures.append("实验中止：\(error.localizedDescription)")
            writeReport()
            let summary = "中止：\(error.localizedDescription)"
            print("RAWMEMSUMMARY \(summary)")
            return summary
        }
    }

    private var cachedPrimaryPhoto: MobilePhoto?
    private var photo: MobilePhoto {
        if let cachedPrimaryPhoto { return cachedPrimaryPhoto }
        let value = photo(fixtureName: report.fixture?.file ?? "IMG_3524.DNG")
        cachedPrimaryPhoto = value
        return value
    }

    private func photo(fixtureName: String) -> MobilePhoto {
        let relative = "Originals/\(fixtureName)"
        let source = MobileLibrary.folder.appendingPathComponent(relative)
        let size = (try? MobileLibrary.rawPixelSize(source)) ?? (width: 8064, height: 6048)
        let id = fixtureName.contains("12MP")
            ? UUID(uuidString: "00000000-0000-0000-0000-000000000049")!
            : UUID(uuidString: "00000000-0000-0000-0000-000000000048")!
        return MobilePhoto(id: id, filename: fixtureName, relativeSource: relative,
                           width: size.width, height: size.height, isRAW: true)
    }

    private var secondaryFixtureURL: URL { documents.appendingPathComponent("IMG_3524_12MP.DNG") }

    private func prepareLibrary() throws {
        try FileManager.default.createDirectory(at: experimentDirectory, withIntermediateDirectories: true)
        try prepareLibrary(fixture: fixtureURL, name: "IMG_3524.DNG")
    }

    private func prepareLibrary(fixture: URL, name: String) throws {
        let library = MobileLibrary.folder
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Originals"), withIntermediateDirectories: true)
        let target = library.appendingPathComponent("Originals/\(name)")
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.copyItem(at: fixture, to: target)
        }
    }

    private func artifact(kind: String, url: URL?) -> RawMemoryArtifact {
        let root = documents.path + "/"
        guard let url else {
            return RawMemoryArtifact(kind: kind, path: "", relativePath: "", exists: false, error: "缺少路径")
        }
        let relative = url.path.replacingOccurrences(of: root, with: "")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return RawMemoryArtifact(kind: kind, path: url.path, relativePath: relative, exists: false, error: "文件不存在")
        }
        let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return RawMemoryArtifact(kind: kind, path: url.path, relativePath: relative, exists: true,
                                     bytes: bytes ?? nil, error: "ImageIO 无法读取")
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        return RawMemoryArtifact(kind: kind, path: url.path, relativePath: relative, exists: true,
                                 bytes: bytes ?? nil, width: width, height: height,
                                 typeIdentifier: CGImageSourceGetType(source) as String?, error: nil)
    }

    private func availableMemory() -> UInt64 {
        #if os(iOS)
        return UInt64(os_proc_available_memory())
        #else
        return ProcessInfo.processInfo.physicalMemory / 2
        #endif
    }

    /// Mirrors MobileImageDecoder.image's RAW configuration with draft mode on.
    private func draftDecode(photo: MobilePhoto, limit: Int?, device: MTLDevice) throws -> (Int, Int) {
        guard let filter = CIRAWFilter(imageURL: photo.sourceURL) else {
            throw MobileFailure.message("系统暂不支持此相机的 RAW 文件。")
        }
        filter.isDraftModeEnabled = true
        filter.isLensCorrectionEnabled = false
        if let limit {
            filter.scaleFactor = min(1, Float(limit) / Float(max(filter.nativeSize.width, filter.nativeSize.height)))
        }
        filter.boostAmount = 0; filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false; filter.localToneMapAmount = 0
        filter.extendedDynamicRangeAmount = 0
        guard let output = filter.outputImage else { throw MobileFailure.message("无法解码 RAW 文件。") }
        let decoder = try MobileImageDecoder(device: device)
        defer { decoder.context.clearCaches() }
        let raster = try decoder.raster(output, linear: true, token: MobileCancellation())
        return (raster.width, raster.height)
    }

    private static func imageIOThumbnail(_ url: URL, maximumPixelSize: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw MobileFailure.message("无法读取 DNG 容器。")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MobileFailure.message("DNG 无可用内嵌预览。")
        }
        return image
    }

    private func measure(label: String, kind: String, limit: Int?,
                         _ body: () throws -> (Int, Int)) rethrows -> RawMemoryMeasurement {
        let metrics = ExportMemoryMetrics(label: label, reportURL: nil, intervalMilliseconds: 10)
        metrics.beginPhase("work")
        let started = DispatchTime.now()
        var width = 0, height = 0
        var failure: String?
        do { (width, height) = try body() }
        catch { failure = error.localizedDescription }
        let duration = milliseconds(started)
        metrics.endPhase("work")
        return measurement(label: label, kind: kind, limit: limit, width: width, height: height,
                           duration: duration, failure: failure, metrics: metrics)
    }

    private func measureAsync(label: String, kind: String, limit: Int?,
                              _ body: () async throws -> (Int, Int)) async throws -> RawMemoryMeasurement {
        let metrics = ExportMemoryMetrics(label: label, reportURL: nil, intervalMilliseconds: 10)
        metrics.beginPhase("work")
        let started = DispatchTime.now()
        var width = 0, height = 0
        var failure: String?
        do { (width, height) = try await body() }
        catch { failure = error.localizedDescription }
        let duration = milliseconds(started)
        metrics.endPhase("work")
        return measurement(label: label, kind: kind, limit: limit, width: width, height: height,
                           duration: duration, failure: failure, metrics: metrics)
    }

    private func measurement(label: String, kind: String, limit: Int?, width: Int, height: Int,
                             duration: Double, failure: String?, metrics: ExportMemoryMetrics) -> RawMemoryMeasurement {
        let data = metrics.finish(success: failure == nil, error: failure)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        func number(_ key: String) -> UInt64? { (object[key] as? NSNumber)?.uint64Value }
        func double(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        let start = number("start_footprint_bytes")
        let peak = number("sampled_peak_bytes")
        return RawMemoryMeasurement(
            label: label, kind: kind, limit: limit, width: width, height: height,
            durationMilliseconds: double("duration_milliseconds") ?? duration,
            startFootprintBytes: start, peakFootprintBytes: peak,
            peakDeltaBytes: peak.flatMap { p in start.map { p > $0 ? p - $0 : 0 } },
            endFootprintBytes: number("end_footprint_bytes"),
            startAvailableBytes: number("start_available_bytes"),
            minimumAvailableBytes: number("minimum_available_bytes"),
            endAvailableBytes: number("end_available_bytes"),
            samples: Int(number("sample_count") ?? 0), error: failure)
    }

    private func emit(_ measurement: RawMemoryMeasurement, log: (String) -> Void) {
        if let data = try? JSONEncoder().encode(measurement) {
            print("RAWMEM \(String(decoding: data, as: UTF8.self))"); fflush(stdout)
        }
        log("\(measurement.label) \(measurement.width)x\(measurement.height) \(Int(measurement.durationMilliseconds))ms "
            + "peak=\(measurement.peakFootprintBytes ?? 0) delta=\(measurement.peakDeltaBytes ?? 0) "
            + "minAvailable=\(measurement.minimumAvailableBytes ?? 0)"
            + (measurement.error.map { " error=\($0)" } ?? ""))
    }

    private func writeReport() {
        do {
            try FileManager.default.createDirectory(at: experimentDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: reportURL, options: .atomic)
        } catch { print("RAWMEMLOG 报告写入失败 \(error.localizedDescription)") }
    }

    private func milliseconds(_ start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }
}
#endif
