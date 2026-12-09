// Production progress + codec gate; see Tools/check-export-progress.sh.
#if MOBILE_EXPORT_PROGRESS_REGRESSION
import Foundation
import CoreGraphics

private enum ProgressFailure: Error { case failed(String), cancelled }
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw ProgressFailure.failed(message) }
}
private final class ProgressCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [MobileExportProgress] = []
    private var compatibility: [Double] = []
    func status(_ event: MobileExportProgress) { lock.lock(); stored.append(event); lock.unlock() }
    func legacy(_ fraction: Double) { lock.lock(); compatibility.append(fraction); lock.unlock() }
    var events: [MobileExportProgress] { lock.lock(); defer { lock.unlock() }; return stored }
    var fractions: [Double] { lock.lock(); defer { lock.unlock() }; return compatibility }
}
private final class WriterCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ExportWriter.Update] = []
    private var publicationBeforeCommit = false
    private var cancelled = false
    let cancelAtCommit: Bool
    let target: URL
    init(target: URL, cancelAtCommit: Bool = false) { self.target = target; self.cancelAtCommit = cancelAtCommit }
    func record(_ event: ExportWriter.Update) {
        lock.lock(); defer { lock.unlock() }
        stored.append(event)
        if event.stage == .committing {
            publicationBeforeCommit = FileManager.default.fileExists(atPath: target.path)
            if cancelAtCommit { cancelled = true }
        }
    }
    func check() throws { lock.lock(); let stop = cancelled; lock.unlock(); if stop { throw ProgressFailure.cancelled } }
    var events: [ExportWriter.Update] { lock.lock(); defer { lock.unlock() }; return stored }
    var wasPublishedEarly: Bool { lock.lock(); defer { lock.unlock() }; return publicationBeforeCommit }
}

@main enum MobileExportProgressRegression {
    static func main() async throws {
        let capture = ProgressCapture()
        let reporter = MobileExportProgressReporter(status: { capture.status($0) }, legacy: { capture.legacy($0) })
        reporter.begin(.preparing); reporter.begin(.decoding)
        reporter.rows(.decoding, completed: 64, total: 129)
        reporter.rows(.decoding, completed: 129, total: 129)
        reporter.begin(.developing)
        reporter.rows(.scanning, completed: 64, total: 129)
        reporter.rows(.scanning, completed: 129, total: 129)
        reporter.rows(.encoding, completed: 64, total: 129)
        reporter.rows(.encoding, completed: 129, total: 129)
        reporter.begin(.writing)
        try require(capture.events.first(where: { $0.stage == .developing })?.fraction == nil,
                    "Physics must not invent a percentage")
        try require(capture.events.first(where: { $0.stage == .decoding && $0.completedUnits == 64 })?.fraction == 64.0/129,
                    "Decode progress must use actual rows")
        try require(!capture.fractions.contains(1) && !capture.events.contains(where: { $0.stage == .completed }),
                    "Last encoding row must not claim file completion")
        reporter.complete(); let count = capture.events.count
        reporter.rows(.encoding, completed: 1, total: 129)
        try require(capture.events.count == count && capture.events.last?.stage == .completed && capture.fractions.last == 1,
                    "Only explicit successful publication may finish progress")
        try require(MobileExportProgress(stage: .encoding, fraction: .nan).fraction == nil,
                    "Nonfinite progress must be indeterminate")
        try require(MobileExportProgress(stage: .encoding, completedUnits: 5, totalUnits: 0).fraction == nil,
                    "Unknown total must not invent a fraction")
        print("PASS phase progress and completion semantics")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FilmSimProgress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = CGColorSpace(name: CGColorSpace.sRGB)!.copyICCData()! as Data
        for format: NativeExportFormat in [.jpeg, .tiff16, .png] {
            let target = folder.appendingPathComponent("progress.\(format.rawValue)")
            let rows = WriterCapture(target: target)
            let layout: ExportPixelLayout = format == .tiff16 ? .rgb16LittleEndian : .rgba8
            let descriptor = ExportRasterDescriptor(width: 3, height: 129, pixelLayout: layout, iccProfile: profile)
            _ = try await ExportWriter.write(descriptor: descriptor, to: target, format: format,
                readRows: { y, count in ExportStrip(y: y, rows: count, rowBytes: 3*layout.bytesPerPixel,
                    data: Data(repeating: 80, count: 3*layout.bytesPerPixel*count)) }, status: { rows.record($0) })
            let rowStage: ExportWriter.Stage = format == .png ? .preparingPixels : .encoding
            let measured = rows.events.filter { $0.stage == rowStage }.compactMap(\.completedRows)
            try require(measured == [0, 64, 128, 129], "Codec progress must count real rows including tail")
            try require(rows.events.last?.stage == .committing && !rows.wasPublishedEarly,
                        "Writing stage must precede atomic publication")
            if format != .tiff16 {
                let finishing = rows.events.first { $0.stage == .finalizing }
                try require(finishing != nil && finishing?.completedRows == nil && finishing?.totalRows == nil,
                            "Opaque finalization must be busy, not a made-up fraction")
            }
        }
        let target = folder.appendingPathComponent("cancelled.jpg")
        let stopped = WriterCapture(target: target, cancelAtCommit: true)
        do {
            _ = try await ExportWriter.write(descriptor: .init(width: 3, height: 2, pixelLayout: .rgba8, iccProfile: profile),
                to: target, format: .jpeg, checkCancellation: { try stopped.check() },
                readRows: { y, rows in ExportStrip(y: y, rows: rows, rowBytes: 12, data: Data(repeating: 50, count: rows*12)) },
                status: { stopped.record($0) })
            throw ProgressFailure.failed("Cancellation before publication succeeded")
        } catch ProgressFailure.cancelled { }
        try require(!FileManager.default.fileExists(atPath: target.path), "Cancelled commit published an image")
        print("PASS codec row counts, busy finalization, publication and cancellation")
    }
}
#endif
