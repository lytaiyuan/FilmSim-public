#if DEBUG
import SwiftUI
import Foundation
import Metal
import CoreImage
import ImageIO
import Darwin
import UIKit

/// DEBUG-only matrix measurement for high-resolution third-party RAW files.
/// `--raw-matrix FilmSimRawMatrix` redirects `MobileLibrary.folder` to
/// `Documents/FilmSimRawMatrix`, so nothing is written to the user's library.
/// The first launch with an empty folder only creates the directory so the
/// samples can be copied into it one file at a time.
@MainActor
struct RawMatrixExperimentView: View {
    let folderName: String
    @State private var status = "准备 RAW 矩阵"
    @State private var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("高分辨率 RAW 矩阵").font(.headline)
            Text(status).font(.system(size: 12, design: .monospaced))
            if done { Text("测量完成。").foregroundStyle(.green) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preferredColorScheme(.dark)
        .task {
            let summary = await RawMatrixRunner(folderName: folderName).run { status = $0 }
            status = summary
            done = true
            try? await Task.sleep(for: .milliseconds(600))
            exit(0)
        }
    }
}

// MARK: - Report

private struct MatrixDevice: Codable {
    let maxBufferLength: Int?
    let recommendedMaxWorkingSetSize: UInt64?
    let hasUnifiedMemory: Bool?
    let physicalMemoryBytes: UInt64
}

private struct MatrixFile: Codable {
    let file: String
    let bytes: Int
    var supported: Bool
    var nativeWidth: Int?
    var nativeHeight: Int?
    var megapixels: Double?
    var error: String?
    var buffer4chBytes: UInt64?
    var buffer3chBytes: UInt64?
    var fitsMaxBuffer4ch: Bool?
    var fitsAvailable4ch: Bool?
    var verdict: String?
}

private struct MatrixMeasurement: Codable {
    let label: String
    let kind: String
    var width: Int
    var height: Int
    var durationMilliseconds: Double
    var peakFootprintBytes: UInt64?
    var peakDeltaBytes: UInt64?
    var minAvailableBytes: UInt64?
    var samples: Int
    var error: String?
}

private struct MatrixArtifact: Codable {
    let kind: String
    let path: String
    let exists: Bool
    let bytes: Int?
    let width: Int?
    let height: Int?
    let typeIdentifier: String?
    let error: String?
}

private struct MatrixReport: Codable {
    var schemaVersion = 1
    var generatedAt: String
    var deviceModel: String
    var systemName: String
    var systemVersion: String
    var physicalMemoryBytes: UInt64
    var device: MatrixDevice?
    var folder: String
    var files: [MatrixFile] = []
    var measurements: [MatrixMeasurement] = []
    var artifacts: [MatrixArtifact] = []
    var completed = false
}

// MARK: - Runner

private final class RawMatrixRunner {
    private let folderName: String
    private let documents: URL
    private var report: MatrixReport
    private let catalog = MobileStock.load()
    private let extensions: Set<String> = ["nef", "arw", "dng", "cr3", "raf", "rw2", "orf", "pef", "3fr", "iiq"]

    init(folderName: String) {
        self.folderName = folderName
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        report = MatrixReport(generatedAt: ISO8601DateFormatter().string(from: Date()),
                              deviceModel: UIDevice.current.model,
                              systemName: UIDevice.current.systemName,
                              systemVersion: UIDevice.current.systemVersion,
                              physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
                              folder: folderName)
    }

    private var folder: URL { documents.appendingPathComponent(folderName, isDirectory: true) }
    private var reportURL: URL { folder.appendingPathComponent("report.json") }

    func run(status: @escaping (String) -> Void) async -> String {
        setvbuf(stdout, nil, _IONBF, 0)
        let log = { (line: String) in
            print("RAWMATRIXLOG \(line)"); fflush(stdout)
            Task { @MainActor in status(line) }
        }
        do {
            // A `copy to` aimed at a bare directory path can replace that
            // directory with a file. Recover the isolation folder before use;
            // this only ever touches Documents/FilmSimRawMatrix.
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                try FileManager.default.removeItem(at: folder)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let device = MTLCreateSystemDefaultDevice() else { throw MobileFailure.message("设备无 Metal。") }
            report.device = MatrixDevice(maxBufferLength: device.maxBufferLength,
                                         recommendedMaxWorkingSetSize: device.recommendedMaxWorkingSetSize,
                                         hasUnifiedMemory: device.hasUnifiedMemory,
                                         physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
            log("目录 \(folder.path) maxBufferLength=\(device.maxBufferLength)")
            writeReport()

            // Dedicated 100 MP-class full export measurement. Reuses the same
            // app + samples; only the Fujifilm RAF is decoded and exported.
            let fullExportMode = ProcessInfo.processInfo.environment["FILMSIM_RAW_MATRIX_ONLY_FULL_EXPORT"] ?? ""
            if ["1", "fuji", "fuji18pm", "apple48", "sony"].contains(fullExportMode) {
                let isSony = fullExportMode == "sony"
                let isApple48 = fullExportMode == "apple48"
                let sourceExtension = isSony ? "arw" : (isApple48 ? "dng" : "raf")
                let brand = isSony ? "sony60" : (isApple48 ? "apple48" : (fullExportMode == "fuji18pm" ? "fuji-18pm" : "fuji"))
                let candidates = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                guard let sample = candidates.first(where: {
                    isApple48 ? $0.lastPathComponent.lowercased() == "img_3524.dng"
                              : $0.pathExtension.lowercased() == sourceExtension
                }) else {
                    throw MobileFailure.message("缺少 \(brand) 全幅样片。")
                }
                let name = sample.lastPathComponent
                let native = try MobileLibrary.rawPixelSize(sample)
                let photo = MobilePhoto(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!,
                                        filename: name, relativeSource: name,
                                        width: native.width, height: native.height, isRAW: true)
                log("全幅导出来源 \(name) \(native.width)x\(native.height) MP=\(String(format: "%.1f", Double(native.width)*Double(native.height)/1_000_000))")
                var options = MobileExportOptions()
                options.format = .jpeg
                options.colorSpace = .sRGB
                options.longEdge = nil
                let destination = folder.appendingPathComponent("matrix-full-export-\(brand).jpg")
                try? FileManager.default.removeItem(at: destination)
                let renderer = MobileRenderer()
                let measurement = try await measureAsync(label: "export-full-\(brand)", kind: "export", limit: nil) {
                    let written = try await renderer.export(photo: photo, options: options, catalog: self.catalog,
                                                            to: destination, token: MobileCancellation())
                    guard let source = CGImageSourceCreateWithURL(written as CFURL,
                                                                 [kCGImageSourceShouldCache: false] as CFDictionary),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                        throw MobileFailure.message("全幅导出 JPEG 无法被 ImageIO 读取。")
                    }
                    return ((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                            (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
                }
                report.measurements.append(measurement)
                report.artifacts.append(artifact(kind: "full-export-\(brand)", url: destination))
                emit(measurement, log: log)
                report.completed = true
                writeReport()
                await renderer.releaseIdleResources()
                let summary = "完成（全幅导出 \(brand)）：\(measurement.width)x\(measurement.height) \(Int(measurement.durationMilliseconds))ms 报告 \(reportURL.path)"
                print("RAWMATRIXSUMMARY \(summary)")
                return summary
            }

            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { extensions.contains($0.pathExtension.lowercased()) && !$0.hasDirectoryPath }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !urls.isEmpty else {
                writeReport()
                let summary = "MATRIX_READY：目录已创建，等待样片。"
                print("RAWMATRIXSUMMARY \(summary)")
                return summary
            }
            log("发现 \(urls.count) 个 RAW")

            // 1. Support / native size pass. Cheap and safe for every file.
            for url in urls {
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                var entry = MatrixFile(file: url.lastPathComponent, bytes: bytes, supported: false)
                do {
                    let native = try MobileLibrary.rawPixelSize(url)
                    entry.supported = true
                    entry.nativeWidth = native.width
                    entry.nativeHeight = native.height
                    entry.megapixels = Double(native.width) * Double(native.height) / 1_000_000
                    let buffer4 = UInt64(native.width) * UInt64(native.height) * 16
                    let buffer3 = UInt64(native.width) * UInt64(native.height) * 12
                    entry.buffer4chBytes = buffer4
                    entry.buffer3chBytes = buffer3
                    entry.fitsMaxBuffer4ch = buffer4 <= UInt64(device.maxBufferLength)
                    let available = availableMemory()
                    entry.fitsAvailable4ch = buffer4 <= available
                    if buffer4 > UInt64(device.maxBufferLength) {
                        entry.verdict = "4ch 输入超过 maxBufferLength"
                    } else if buffer4 > available * 3 / 4 {
                        entry.verdict = "buffer 可容纳，但输入就占可用内存 75% 以上"
                    } else {
                        entry.verdict = "4ch 输入 buffer 可容纳"
                    }
                } catch {
                    entry.error = error.localizedDescription
                }
                report.files.append(entry)
                log("\(entry.file) supported=\(entry.supported) \(entry.nativeWidth ?? 0)x\(entry.nativeHeight ?? 0) "
                    + "MP=\(String(format: "%.1f", entry.megapixels ?? 0)) \(entry.verdict ?? entry.error ?? "")")
                writeReport()
            }

            // Decode order: ascending native pixels; unsupported stay first.
            let supported = report.files.filter { $0.supported }
                .sorted { ($0.nativeWidth ?? 0) * ($0.nativeHeight ?? 0) < ($1.nativeWidth ?? 0) * ($1.nativeHeight ?? 0) }
            func url(_ name: String) -> URL { folder.appendingPathComponent(name) }
            func photo(_ name: String) -> MobilePhoto {
                let native = (try? MobileLibrary.rawPixelSize(url(name))) ?? (width: 1, height: 1)
                return MobilePhoto(id: UUID(), filename: name, relativeSource: name,
                                   width: native.width, height: native.height, isRAW: true)
            }

            // 2. 1536 decodes (production decoder).
            for file in supported {
                guard let name = Optional(file.file) else { continue }
                let measurement = try measure(label: "decode1536-\(name)", kind: "decoder", limit: 1536) {
                    try self.decode(photo: photo(name), limit: 1536, device: device)
                }
                report.measurements.append(measurement)
                emit(measurement, log: log)
                writeReport()
            }

            // 3. Interactive preview and 4096 exports for the two headline
            // cameras, before the risky full-resolution decodes.
            let renderer = MobileRenderer()
            if let fuji = supported.first(where: { $0.file.lowercased().contains("fuji") || $0.file.lowercased().hasSuffix(".raf") }) {
                let name = fuji.file
                let preview = try await measureAsync(label: "preview1536-\(name)", kind: "preview", limit: 1536) {
                    let image = try await renderer.preview(photo: photo(name), edit: MobileEdit(),
                                                           catalog: self.catalog, token: MobileCancellation())
                    return (image.texture.width, image.texture.height)
                }
                report.measurements.append(preview)
                emit(preview, log: log)
                writeReport()
                try await export(name: name, longEdge: 4096, kind: "export4096-fuji",
                                 renderer: renderer, photo: photo(name), log: log)
            }
            if let sony = supported.first(where: { $0.file.lowercased().contains("sony") || $0.file.lowercased().hasSuffix(".arw") }) {
                try await export(name: sony.file, longEdge: 4096, kind: "export4096-sony",
                                 renderer: renderer, photo: photo(sony.file), log: log)
            }
            await renderer.releaseIdleResources()

            // 4. Full-resolution decode attempts, largest last.
            for file in supported {
                let name = file.file
                let measurement = try measure(label: "decodefull-\(name)", kind: "decoder", limit: nil) {
                    try self.decode(photo: photo(name), limit: nil, device: device)
                }
                report.measurements.append(measurement)
                emit(measurement, log: log)
                writeReport()
            }

            report.completed = true
            writeReport()
            let summary = "完成：\(report.files.count) 文件，\(report.measurements.count) 项测量，报告 \(reportURL.path)"
            print("RAWMATRIXSUMMARY \(summary)")
            return summary
        } catch {
            writeReport()
            let summary = "中止：\(error.localizedDescription)"
            print("RAWMATRIXSUMMARY \(summary)")
            return summary
        }
    }

    private func export(name: String, longEdge: Int, kind: String, renderer: MobileRenderer,
                        photo: MobilePhoto, log: (String) -> Void) async throws {
        var options = MobileExportOptions()
        options.format = .jpeg
        options.colorSpace = .sRGB
        options.longEdge = longEdge
        let destination = folder.appendingPathComponent("\(kind).jpg")
        try? FileManager.default.removeItem(at: destination)
        let measurement = try await measureAsync(label: kind, kind: "export", limit: longEdge) {
            let written = try await renderer.export(photo: photo, options: options, catalog: self.catalog,
                                                    to: destination, token: MobileCancellation())
            guard let source = CGImageSourceCreateWithURL(written as CFURL,
                                                         [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                throw MobileFailure.message("导出的 JPEG 无法被 ImageIO 读取。")
            }
            return ((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                    (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
        }
        report.measurements.append(measurement)
        report.artifacts.append(artifact(kind: kind, url: destination))
        emit(measurement, log: log)
        writeReport()
    }

    private func decode(photo: MobilePhoto, limit: Int?, device: MTLDevice) throws -> (Int, Int) {
        let decoder = try MobileImageDecoder(device: device)
        defer { decoder.context.clearCaches() }
        let image = try decoder.image(photo, edit: photo.edit, limit: limit)
        let raster = try decoder.raster(image, linear: true, token: MobileCancellation())
        return (raster.width, raster.height)
    }

    private func measure(label: String, kind: String, limit: Int?,
                         _ body: () throws -> (Int, Int)) rethrows -> MatrixMeasurement {
        let metrics = ExportMemoryMetrics(label: label, reportURL: nil, intervalMilliseconds: 10)
        metrics.beginPhase("work")
        let started = DispatchTime.now()
        var width = 0, height = 0
        var failure: String?
        do { (width, height) = try body() }
        catch { failure = error.localizedDescription }
        let duration = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        metrics.endPhase("work")
        return measurement(label: label, kind: kind, width: width, height: height,
                           duration: duration, failure: failure, metrics: metrics)
    }

    private func measureAsync(label: String, kind: String, limit: Int?,
                              _ body: () async throws -> (Int, Int)) async throws -> MatrixMeasurement {
        let metrics = ExportMemoryMetrics(label: label, reportURL: nil, intervalMilliseconds: 10)
        metrics.beginPhase("work")
        let started = DispatchTime.now()
        var width = 0, height = 0
        var failure: String?
        do { (width, height) = try await body() }
        catch { failure = error.localizedDescription }
        let duration = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        metrics.endPhase("work")
        return measurement(label: label, kind: kind, width: width, height: height,
                           duration: duration, failure: failure, metrics: metrics)
    }

    private func measurement(label: String, kind: String, width: Int, height: Int,
                             duration: Double, failure: String?, metrics: ExportMemoryMetrics) -> MatrixMeasurement {
        let data = metrics.finish(success: failure == nil, error: failure)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        func number(_ key: String) -> UInt64? { (object[key] as? NSNumber)?.uint64Value }
        let start = number("start_footprint_bytes")
        let peak = number("sampled_peak_bytes")
        return MatrixMeasurement(label: label, kind: kind, width: width, height: height,
                                 durationMilliseconds: duration, peakFootprintBytes: peak,
                                 peakDeltaBytes: peak.flatMap { p in start.map { p > $0 ? p - $0 : 0 } },
                                 minAvailableBytes: number("minimum_available_bytes"),
                                 samples: Int(number("sample_count") ?? 0), error: failure)
    }

    private func artifact(kind: String, url: URL) -> MatrixArtifact {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return MatrixArtifact(kind: kind, path: url.path, exists: false, bytes: nil, width: nil,
                                  height: nil, typeIdentifier: nil, error: "文件不存在")
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return MatrixArtifact(kind: kind, path: url.path, exists: true, bytes: bytes, width: nil,
                                  height: nil, typeIdentifier: nil, error: "ImageIO 无法读取")
        }
        return MatrixArtifact(kind: kind, path: url.path, exists: true, bytes: bytes,
                              width: (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                              height: (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                              typeIdentifier: CGImageSourceGetType(source) as String?, error: nil)
    }

    private func availableMemory() -> UInt64 {
        #if os(iOS)
        return UInt64(os_proc_available_memory())
        #else
        return ProcessInfo.processInfo.physicalMemory / 2
        #endif
    }

    private func emit(_ measurement: MatrixMeasurement, log: (String) -> Void) {
        if let data = try? JSONEncoder().encode(measurement) {
            print("RAWMATRIX \(String(decoding: data, as: UTF8.self))"); fflush(stdout)
        }
        log("\(measurement.label) \(measurement.width)x\(measurement.height) \(Int(measurement.durationMilliseconds))ms "
            + "peak=\(measurement.peakFootprintBytes ?? 0) minAvail=\(measurement.minAvailableBytes ?? 0)"
            + (measurement.error.map { " error=\($0)" } ?? ""))
    }

    private func writeReport() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: reportURL, options: .atomic)
        } catch { print("RAWMATRIXLOG 报告写入失败 \(error.localizedDescription)") }
    }
}
#endif
