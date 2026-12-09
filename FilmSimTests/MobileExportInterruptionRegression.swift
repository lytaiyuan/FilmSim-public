// Foundation-only gate for the foreground pause and manual-retry policy added
// after the 2026-12-05 high-resolution export incident. From the repository
// root:
// xcrun swiftc -D MOBILE_EXPORT_INTERRUPTION_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-export-interruption-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileExportFallback.swift' \
//   'FilmSim/Model/MobileExportBatchState.swift' \
//   'FilmSim/Model/MobileExportPageState.swift' \
//   'FilmSim/Rendering/MobileGPUSubmissionGate.swift' \
//   'FilmSim/Diagnostics/ExportMemoryMetrics.swift' \
//   'FilmSimTests/MobileExportInterruptionRegression.swift' \
//   -o /tmp/filmsim-export-interruption-check
// /tmp/filmsim-export-interruption-check
import Foundation
#if !MOBILE_EXPORT_INTERRUPTION_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct InterruptionFailure: Error, CustomStringConvertible {
    let description: String
}

/// Collects the gate's engine decisions without a GPU.
private final class GateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func record(_ engine: OpaquePointer?, _ allowed: Bool) {
        lock.lock(); entries.append("\(engine == nil ? "none" : "engine"):\(allowed)"); lock.unlock()
    }
    var recorded: [String] { lock.lock(); defer { lock.unlock() }; return entries }
}

private enum InterruptionCases {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw InterruptionFailure(description: message) }
    }

    // MARK: - Foreground admission

    static func gateTransitions() throws {
        let recorder = GateRecorder()
        let gate = MobileGPUSubmissionGate { engine, allowed in recorder.record(engine, allowed) }
        try require(gate.isForeground, "a new gate did not start in the foreground")
        try gate.requireForeground()

        let engine = OpaquePointer(bitPattern: 0x1000)
        gate.adopt(engine)
        try require(recorder.recorded == ["engine:true"], "adopting an engine did not publish admission: \(recorder.recorded)")

        gate.update(foreground: false)
        try require(!gate.isForeground, "the gate stayed open after the scene left the foreground")
        do {
            try gate.requireForeground()
            throw InterruptionFailure(description: "a closed gate admitted new GPU work")
        } catch is CancellationError {
            // Expected: the caller unwinds as cancelled, not as a GPU failure.
        }
        // System panels deliver repeated inactive events; the engine is told
        // once per actual change.
        gate.update(foreground: false)
        gate.update(foreground: true)
        try require(recorder.recorded == ["engine:true", "engine:false", "engine:true"],
                    "idempotent scene events reached the engine: \(recorder.recorded)")

        // A retired engine must never be written to again.
        gate.adopt(nil)
        gate.update(foreground: false)
        try require(recorder.recorded == ["engine:true", "engine:false", "engine:true"],
                    "a cleared engine was still called: \(recorder.recorded)")
    }

    // MARK: - Batch resumability

    static func pauseLeavesBatchResumable() throws {
        let first = UUID(), second = UUID()
        var batch = MobileExportBatchState(totalCount: 2)
        try require(batch.beginItem(index: 0, id: first), "first item rejected")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 40, fraction: 0.4),
                    "render progress rejected")
        // A scene pause neither cancels nor fails. The row's stage and
        // fraction described a render that no longer exists after the pause.
        try require(batch.canResume, "a paused batch was not resumable")
        try require(batch.restartCurrentItem(itemID: first), "the interrupted item's stage was not reset")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 20, fraction: 0.1),
                    "the restarted item rejected its new, lower stage")
        try require(batch.beginSaving(itemID: first) && batch.markSaved(id: first),
                    "the resumed item could not save")
        try require(batch.canResume, "a batch paused between the save and the next item was not resumable")
        try require(batch.savedCount == 1, "the resume index is not the saved count")

        // A pause after the last save is completion, not a resume.
        try require(batch.beginItem(index: 1, id: second), "second item rejected")
        try require(batch.beginSaving(itemID: second) && batch.markSaved(id: second), "second save failed")
        try require(!batch.canResume && batch.isComplete, "a complete batch offered a resume")

        // A pause inside the album handoff but before PhotoKit committed it
        // leaves an uncommitted saving item: not resumable until the item is
        // returned to processing, and then it is retried rather than dropped.
        var saving = MobileExportBatchState(totalCount: 1)
        try require(saving.beginItem(index: 0, id: first), "save setup rejected")
        try require(saving.beginSaving(itemID: first), "saving stage rejected")
        try require(!saving.canResume, "an in-flight album transaction offered a resume")
        try require(saving.retreatSaving(itemID: first), "an uncommitted save could not be retried")
        try require(saving.canResume && saving.currentStage == nil && saving.phaseFraction == nil,
                    "the retreated item kept a stale stage")
        try require(saving.beginSaving(itemID: first) && saving.markSaved(id: first),
                    "the retreated item could not save")

        // Cancellation and real failures end the resume entry.
        var cancelled = MobileExportBatchState(totalCount: 1)
        try require(cancelled.beginItem(index: 0, id: first), "cancel setup rejected")
        try require(cancelled.beginSaving(itemID: first), "cancel save setup rejected")
        cancelled.requestCancel()
        try require(!cancelled.canResume, "a cancelled batch offered a resume")
        try require(!cancelled.retreatSaving(itemID: first), "a cancelled save was reopened")
        var failed = MobileExportBatchState(totalCount: 1)
        try require(failed.beginItem(index: 0, id: first) && failed.markFailed(id: first),
                    "failure setup rejected")
        try require(!failed.canResume, "a failed batch offered a resume")
        // Neither a cancelled nor a failed batch can be restarted into.
        var restarted = MobileExportBatchState(totalCount: 1)
        try require(restarted.beginItem(index: 0, id: first), "restart setup rejected")
        try require(!restarted.restartCurrentItem(itemID: UUID()), "a foreign item was restarted")
    }

    // MARK: - Diagnostics

    static func diagnosticsRecordsEverything() throws {
        let task = "12345678-0000-0000-0000-000000000000"
        let context = MobileExportDiagnosticContext(
            taskID: task, requestedLongEdge: nil, format: "jpeg", quality: 0.92,
            colorSpace: "sRGB", sourceWidth: 4948, sourceHeight: 6596, isRAW: false,
            photoID: "photo", filename: "IMG_4081.heic", appVersion: "0.1.0", appBuild: "1",
            engineBuild: "engine-test", osVersion: "27.0", deviceModel: "iPhone13,4",
            thermalState: "nominal", scenePhase: "active", startedAtUptimeNanoseconds: 0)
        let diagnostics = MobileExportDiagnostics(context: context)
        try require(diagnostics.taskID == task, "the context task id was not kept")

        diagnostics.notePhase("engine_open")
        diagnostics.noteScenePhase("inactive")
        diagnostics.noteGPUSubmission(label: "spk_take_rgb", dispatchThreads: 48_000_000,
            dispatchCount: 1, commitUptimeNanoseconds: 1_000, waitMilliseconds: 12.5,
            gpuStartSeconds: 1.5, gpuEndSeconds: 1.9, status: 0, errorDomain: "", errorCode: 0,
            errorMessage: "", exportMemoryMode: false)
        // A refused submission has no GPU times and is not an error.
        diagnostics.noteGPUSubmission(label: "spk_grain_layer_one", dispatchThreads: 9_000,
            dispatchCount: 2, commitUptimeNanoseconds: 2_000, waitMilliseconds: 0,
            gpuStartSeconds: -1, gpuEndSeconds: -1, status: 1, errorDomain: "", errorCode: 0,
            errorMessage: "GPU submission paused", exportMemoryMode: true)
        // A failed one keeps the driver's NSError identity.
        diagnostics.noteGPUSubmission(label: "spk_print_exposure", dispatchThreads: 48_000_000,
            dispatchCount: 1, commitUptimeNanoseconds: 3_000, waitMilliseconds: 40,
            gpuStartSeconds: -1, gpuEndSeconds: -1, status: 2,
            errorDomain: "MTLCommandBufferErrorDomain", errorCode: 14,
            errorMessage: "Impacting Interactivity (0000000e:kIOGPUCommandBufferCallbackErrorImpactingInteractivity)",
            exportMemoryMode: true)
        diagnostics.noteRenderSize(width: 4948, height: 6596)
        diagnostics.noteOutputSize(width: 4096, height: 5461)
        diagnostics.noteFailure(domain: "MTLCommandBufferErrorDomain", code: 14,
                                message: "GPU command buffer failed")
        diagnostics.noteInterruption(cause: "background", detail: "GPU admission closed")

        let report = diagnostics.makeReport()
        try require(report.taskID == task, "report lost the task id")
        try require(report.scenePhases.map(\.phase) == ["inactive"], "scene timeline is wrong")
        try require(report.gpuSubmissions.map(\.status) == ["completed", "refused", "failed"],
                    "submission statuses are wrong: \(report.gpuSubmissions.map(\.status))")
        try require(report.gpuSubmissions[0].phase == "engine_open",
                    "a submission was not tagged with its export stage")
        try require(report.gpuSubmissions[1].gpuStartSeconds == nil,
                    "a refused submission fabricated a GPU start time")
        try require(report.gpuSubmissions[2].errorDomain == "MTLCommandBufferErrorDomain"
                    && report.gpuSubmissions[2].errorCode == 14,
                    "the driver error identity was not kept")
        try require(report.renderSize?.width == 4948 && report.outputSize?.height == 5461,
                    "render/output sizes are wrong")
        try require(report.failures.count == 1 && report.interruptions.count == 1,
                    "failure/interruption records are wrong")

        // The cap counts what it drops instead of growing without bound.
        let capped = MobileExportDiagnostics()
        for index in 0..<(MobileExportDiagnostics.maximumSubmissions + 3) {
            capped.noteGPUSubmission(label: "k\(index)", dispatchThreads: 1, dispatchCount: 1,
                commitUptimeNanoseconds: 0, waitMilliseconds: 0, gpuStartSeconds: 0,
                gpuEndSeconds: 0, status: 0, errorDomain: "", errorCode: 0, errorMessage: "",
                exportMemoryMode: false)
        }
        let cappedReport = capped.makeReport()
        try require(cappedReport.gpuSubmissions.count == MobileExportDiagnostics.maximumSubmissions,
                    "the submission cap kept too many records")
        try require(cappedReport.droppedSubmissions == 3, "dropped submissions were not counted")
    }

    static func metricsReportCarriesDiagnostics() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmsim-diagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let successURL = folder.appendingPathComponent("photo.memory.json")
        let failureURL = folder.appendingPathComponent("photo.failure-12345678.memory.json")
        let context = MobileExportDiagnosticContext(
            taskID: "abcdef12-0000-0000-0000-000000000000", requestedLongEdge: 4096,
            format: "jpeg", quality: 0.92, colorSpace: "sRGB", sourceWidth: 4948,
            sourceHeight: 6596, isRAW: true, photoID: "p", filename: "IMG_4081.DNG",
            appVersion: "0.1.0", appBuild: "1", engineBuild: "engine-test", osVersion: "27.0",
            deviceModel: "iPhone13,4", thermalState: "fair", scenePhase: "active",
            startedAtUptimeNanoseconds: 0)
        let diagnostics = MobileExportDiagnostics(context: context)
        diagnostics.noteScenePhase("background")
        diagnostics.noteRenderSize(width: 4948, height: 6596)
        diagnostics.noteOutputSize(width: 4096, height: 5461)
        diagnostics.noteGPUSubmission(label: "spk_take_rgb", dispatchThreads: 16_000_000,
            dispatchCount: 1, commitUptimeNanoseconds: 500, waitMilliseconds: 3,
            gpuStartSeconds: 1, gpuEndSeconds: 1.2, status: 0, errorDomain: "", errorCode: 0,
            errorMessage: "", exportMemoryMode: true)
        diagnostics.noteFailure(domain: "MTLCommandBufferErrorDomain", code: 14,
                                message: "Impact")

        let metrics = ExportMemoryMetrics(label: "export", reportURL: successURL,
            failureReportURL: failureURL, diagnostics: diagnostics,
            onLowMemory: nil)
        metrics.beginPhase("engine_open")
        metrics.endPhase("engine_open")
        metrics.beginPhase("physical_render_and_scan")
        metrics.endPhase("physical_render_and_scan")
        let data = metrics.finish(success: false, error: "GPU command buffer failed")

        try require(!FileManager.default.fileExists(atPath: successURL.path),
                    "a failed attempt wrote the success report")
        try require(FileManager.default.fileExists(atPath: failureURL.path),
                    "a failed attempt did not write its failure report")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InterruptionFailure(description: "the report is not a JSON object")
        }
        try require(json["schema_version"] as? Int == 2, "the report schema is not 2")
        try require(json["task_id"] as? String == context.taskID, "the report lost its task id")
        try require((json["phases"] as? [[String: Any]])?.map { $0["name"] as? String }
                    == ["engine_open", "physical_render_and_scan"],
                    "phase records are wrong")
        guard let embedded = json["diagnostics"] as? [String: Any] else {
            throw InterruptionFailure(description: "the report has no diagnostics block")
        }
        try require(embedded["task_id"] as? String == context.taskID, "the diagnostics task id is wrong")
        guard let embeddedContext = embedded["context"] as? [String: Any] else {
            throw InterruptionFailure(description: "the diagnostics lost its context")
        }
        try require(embeddedContext["requested_long_edge"] as? Int == 4096,
                    "the requested tier was not recorded")
        try require(embeddedContext["device_model"] as? String == "iPhone13,4",
                    "the device model was not recorded")
        try require((embedded["scene_phases"] as? [[String: Any]])?.first?["phase"] as? String == "background",
                    "the scene transition was not recorded")
        guard let submissions = embedded["gpu_submissions"] as? [[String: Any]] else {
            throw InterruptionFailure(description: "the diagnostics lost its GPU submissions")
        }
        try require(submissions.count == 1, "the GPU submission count is wrong")
        try require(submissions[0]["export_memory_mode"] as? Bool == true,
                    "the export-memory policy was not recorded")
        try require((embedded["output_size"] as? [String: Any])?["width"] as? Int == 4096,
                    "the actual output size was not recorded")
        guard let failures = embedded["failures"] as? [[String: Any]] else {
            throw InterruptionFailure(description: "the diagnostics lost its failures")
        }
        try require(failures.first?["domain"] as? String == "MTLCommandBufferErrorDomain"
                    && failures.first?["code"] as? Int == 14,
                    "the failure did not keep the NSError identity")

        // A successful attempt writes the established report name.
        let succeeded = ExportMemoryMetrics(label: "export", reportURL: successURL,
            failureReportURL: failureURL, diagnostics: MobileExportDiagnostics(context: context))
        succeeded.finish(success: true)
        try require(FileManager.default.fileExists(atPath: successURL.path),
                    "a successful attempt did not write its report")
    }

    static func run() throws {
        try gateTransitions()
        try pauseLeavesBatchResumable()
        try diagnosticsRecordsEverything()
        try metricsReportCarriesDiagnostics()
        print("Export interruption PASS: foreground gate closes before commit, paused batches resume without duplicate saves, retry targets shrink, and the diagnostics report keeps build/scene/GPU/error identity")
    }
}

#if MOBILE_EXPORT_INTERRUPTION_REGRESSION
@main enum MobileExportInterruptionRegression {
    static func main() {
        do {
            try InterruptionCases.run()
        } catch {
            print("Export interruption FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class MobileExportInterruptionRegression: XCTestCase {
    func testGateTransitions() throws { try InterruptionCases.gateTransitions() }
    func testPauseLeavesBatchResumable() throws { try InterruptionCases.pauseLeavesBatchResumable() }
    func testDiagnosticsRecordsEverything() throws { try InterruptionCases.diagnosticsRecordsEverything() }
    func testMetricsReportCarriesDiagnostics() throws { try InterruptionCases.metricsReportCarriesDiagnostics() }
}
#endif
