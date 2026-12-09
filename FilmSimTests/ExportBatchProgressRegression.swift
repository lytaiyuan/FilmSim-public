// Foundation-only gate; uses the same production reducer the session owns:
// xcrun swiftc -D EXPORT_BATCH_PROGRESS_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-batch-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileExportBatchState.swift' \
//   'FilmSim/Rendering/MobileExportProgress.swift' \
//   'FilmSimTests/ExportBatchProgressRegression.swift' \
//   -o /tmp/filmsim-batch-progress-check
// /tmp/filmsim-batch-progress-check
import Foundation
#if !EXPORT_BATCH_PROGRESS_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct ExportBatchFailure: Error, CustomStringConvertible {
    let description: String
}

private enum ExportBatchCases {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ExportBatchFailure(description: message) }
    }

    static func noPrematureCompletion() throws {
        var batch = MobileExportBatchState(totalCount: 1)
        let photo = UUID()
        try require(batch.beginItem(index: 0, id: photo), "first photo rejected")
        try require(batch.accept(runID: batch.runID, itemID: photo, stage: 5, fraction: 1), "final renderer stage rejected")
        try require(batch.phaseFraction == 1, "real stage progress lost")
        try require(!batch.isComplete && batch.savedCount == 0 && batch.overallFraction == 0,
                    "render/file completion reported the batch complete before PhotoKit success")
        try require(!batch.markSaved(id: photo), "save result accepted without an album transaction")
        try require(batch.beginSaving(itemID: photo), "album stage rejected")
        try require(batch.isSaving && batch.phaseFraction == nil && !batch.isComplete,
                    "pending PhotoKit save reported determinate completion")
        try require(batch.markSaved(id: photo), "confirmed album save rejected")
        try require(batch.isComplete && batch.overallFraction == 1 && batch.savedCount == 1,
                    "confirmed album save did not complete batch")
        try require(!batch.markSaved(id: photo) && batch.savedCount == 1, "duplicate album result counted twice")
        try require(!batch.markFailed(id: photo), "late failure rewrote an already saved photo")
    }

    static func rejectsStaleAndInvalidEvents() throws {
        var batch = MobileExportBatchState(totalCount: 2)
        let first = UUID(), second = UUID()
        try require(!batch.beginItem(index: 1, id: first), "batch skipped first index")
        try require(batch.beginItem(index: 0, id: first), "first photo rejected")
        try require(!batch.beginItem(index: 0, id: second), "in-flight photo replaced")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 2, fraction: 0.8), "valid progress rejected")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 2, fraction: 0.3), "same-stage event rejected")
        try require(batch.phaseFraction == 0.8, "out-of-order same-stage event regressed progress")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 2, fraction: nil), "same-stage unknown rejected")
        try require(batch.phaseFraction == 0.8, "unknown sample erased known progress")
        for value in [Double.nan, .infinity, -.infinity, -0.1, 1.1] {
            try require(!batch.accept(runID: batch.runID, itemID: first, stage: 3, fraction: value), "invalid fraction accepted")
        }
        try require(batch.currentStage == 2 && batch.phaseFraction == 0.8, "invalid event mutated stage")
        try require(!batch.accept(runID: UUID(), itemID: first, stage: 10, fraction: 1), "old run accepted")
        try require(!batch.accept(runID: batch.runID, itemID: second, stage: 10, fraction: 1), "wrong item accepted")
        try require(!batch.accept(runID: batch.runID, itemID: first, stage: -1, fraction: 1), "negative stage accepted")
        try require(!batch.accept(runID: batch.runID, itemID: first, stage: 1, fraction: 1), "stage regressed")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 3, fraction: nil), "opaque new stage rejected")
        try require(batch.currentStage == 3 && batch.phaseFraction == nil, "new stage fabricated a percentage")
        try require(!batch.beginSaving(itemID: first, stage: 2), "saving stage moved backward")
        try require(batch.beginSaving(itemID: first), "saving rejected")
        try require(!batch.accept(runID: batch.runID, itemID: first, stage: 101, fraction: 1), "renderer overwrote saving stage")
        try require(batch.markSaved(id: first), "first album success rejected")
        try require(batch.overallFraction == 0.5 && !batch.isComplete, "saved count progress is wrong")
        try require(!batch.beginItem(index: 1, id: first), "same photo ID processed twice")
        try require(batch.beginItem(index: 1, id: second), "next sequential photo rejected")
        try require(!batch.accept(runID: batch.runID, itemID: first, stage: 999, fraction: 1), "late previous-photo event accepted")
        try require(!batch.markSaved(id: first), "late previous save result accepted")
        try require(batch.currentItemID == second && batch.currentStage == nil && batch.phaseFraction == nil,
                    "late event contaminated next photo")
    }

    static func cancellationAndPartialFailure() throws {
        let first = UUID(), second = UUID(), third = UUID()
        var batch = MobileExportBatchState(totalCount: 3)
        try require(batch.beginItem(index: 0, id: first) && batch.beginSaving(itemID: first) && batch.markSaved(id: first),
                    "setup save failed")
        try require(batch.beginItem(index: 1, id: second) && batch.beginSaving(itemID: second), "second save rejected")
        batch.requestCancel()
        try require(batch.cancelRequested && batch.isSaving, "cancellation erased in-flight save")
        try require(batch.markSaved(id: second), "cancelled in-flight save success was lost")
        try require(batch.savedCount == 2 && batch.overallFraction == 2.0/3.0 && !batch.isComplete,
                    "partial save count after cancellation is wrong")
        try require(!batch.beginItem(index: 2, id: third), "cancellation started another photo")
        try require(!batch.markSaved(id: second) && batch.savedCount == 2, "cancelled duplicate result counted twice")

        var failed = MobileExportBatchState(totalCount: 2)
        try require(failed.beginItem(index: 0, id: first) && failed.beginSaving(itemID: first) && failed.markSaved(id: first),
                    "failure setup save failed")
        try require(failed.beginItem(index: 1, id: second) && failed.beginSaving(itemID: second), "failure setup transaction rejected")
        failed.requestCancel()
        try require(failed.markFailed(id: second), "cancelled in-flight save failure was lost")
        try require(failed.savedCount == 1 && failed.failedCount == 1 && failed.hasFailed && !failed.isComplete,
                    "partial album failure fabricated a success")
        try require(!failed.markSaved(id: second) && !failed.markFailed(id: second), "terminal save outcome changed")
        try require(!failed.beginItem(index: 1, id: third), "failed batch started another photo")

        var uncancelledFailure = MobileExportBatchState(totalCount: 2)
        try require(uncancelledFailure.beginItem(index: 0, id: first) && uncancelledFailure.markFailed(id: first),
                    "ordinary render failure rejected")
        try require(!uncancelledFailure.cancelRequested && uncancelledFailure.failedCount == 1,
                    "ordinary failure was classified as cancellation")
        try require(!uncancelledFailure.beginItem(index: 0, id: second), "ordinary failure started another photo")
        try require(!uncancelledFailure.accept(runID: uncancelledFailure.runID, itemID: first, stage: 2, fraction: 1),
                    "failed photo accepted a late success sample")

        var rendering = MobileExportBatchState(totalCount: 1)
        try require(rendering.beginItem(index: 0, id: first), "cancel setup rejected")
        rendering.requestCancel()
        try require(!rendering.beginSaving(itemID: first), "cancelled render submitted a new album transaction")
        try require(!rendering.accept(runID: rendering.runID, itemID: first, stage: 1, fraction: 1), "cancelled render accepted progress")
        try require(!rendering.markSaved(id: first) && rendering.savedCount == 0, "cancelled render fabricated a save")

        var authorization = MobileExportBatchState(totalCount: 1)
        authorization.requestCancel()
        try require(!authorization.beginItem(index: 0, id: first), "cancelled authorization started rendering")

        var final = MobileExportBatchState(totalCount: 1)
        try require(final.beginItem(index: 0, id: first) && final.beginSaving(itemID: first), "final save setup failed")
        final.requestCancel()
        try require(final.markSaved(id: first) && final.isComplete, "last confirmed save hidden by late cancellation")
    }

    static func developProgressMapping() throws {
        // Engine node progress -> one monotonic developing fraction. The
        // engine reports each segment from 0 to 100.
        func check(_ stage: String, _ pct: Double, _ fraction: Double, _ detail: String) throws {
            guard let update = MobileDevelopProgress.update(stage: stage, pct: pct) else {
                throw ExportBatchFailure(description: "mapping returned nil for \(stage) \(pct)")
            }
            try require(abs(update.fraction - fraction) < 1e-9,
                        "\(stage) \(pct) mapped to \(update.fraction), expected \(fraction)")
            try require(update.detail == detail,
                        "\(stage) detail was \(update.detail), expected \(detail)")
        }
        try check("preprocess.input_cast", 0, 0.0, "准备 · 输入")
        try check("preprocess.auto_exposure", 100, 0.05, "准备 · 自动曝光")
        try check("filming.expose.halation", 0, 0.05, "显影 · 光晕")
        try check("filming.expose.halation", 50, 0.35, "显影 · 光晕")
        try check("filming.develop.grain", 100, 0.65, "显影 · 颗粒")
        try check("printing.expose.contrast_mask", 0, 0.65, "印相 · 蒙版")
        try check("printing.overscan.light", 50, 0.825, "印相 · 片边光")
        try check("printing.expose.print_exposure", 100, 1.0, "印相 · 印相曝光")
        // Out-of-range input clamps instead of producing a non-finite fraction.
        try check("filming.develop.curves", 150, 0.65, "显影 · 曲线")
        try check("filming.develop.curves", -5, 0.05, "显影 · 曲线")
        try require(MobileDevelopProgress.update(stage: "filming.expose.exposure", pct: .nan) == nil,
                    "NaN progress produced a mapping")
        try require(MobileDevelopProgress.update(stage: "unknown.stage", pct: 50) == nil,
                    "unknown stage produced a mapping")
    }

    static func emptyBatch() throws {
        var batch = MobileExportBatchState(totalCount: 0)
        try require(batch.isComplete && batch.overallFraction == 1, "empty batch is not safely complete")
        try require(!batch.beginItem(index: 0, id: UUID()), "empty batch started a photo")
    }


    static func stageBandsCoverTheWholeRender() throws {
        let bands: [(Int, Double, Double)] = [
            (10, 0.00, 0.01), (20, 0.01, 0.06), (30, 0.06, 0.07), (40, 0.07, 0.92),
            (50, 0.92, 0.96), (55, 0.96, 0.97), (60, 0.97, 0.99), (70, 0.99, 1.00),
            (80, 1.00, 1.00),
        ]
        for (stage, start, end) in bands {
            var batch = MobileExportBatchState(totalCount: 1)
            let photo = UUID()
            try require(batch.beginItem(index: 0, id: photo), "band \(stage) item rejected")
            try require(batch.accept(runID: batch.runID, itemID: photo, stage: stage, fraction: 0),
                        "band \(stage) start rejected")
            try require(abs(batch.overallRenderFraction - start) < 1e-9,
                        "band \(stage) start was \(batch.overallRenderFraction), expected \(start)")
            try require(batch.accept(runID: batch.runID, itemID: photo, stage: stage, fraction: 1),
                        "band \(stage) end rejected")
            try require(abs(batch.overallRenderFraction - end) < 1e-9,
                        "band \(stage) end was \(batch.overallRenderFraction), expected \(end)")
        }
    }

    static func overallRenderProgressIsMonotonic() throws {
        var batch = MobileExportBatchState(totalCount: 1)
        let photo = UUID()
        try require(batch.beginItem(index: 0, id: photo), "single item rejected")
        try require(batch.overallRenderFraction == 0, "new item did not start at zero")
        var last = 0.0
        func advance(_ stage: Int, _ fraction: Double?, _ expected: Double, _ label: String) throws {
            try require(batch.accept(runID: batch.runID, itemID: photo, stage: stage, fraction: fraction),
                        "\(label) rejected")
            let now = batch.overallRenderFraction
            try require(now + 1e-12 >= last, "\(label) regressed from \(last) to \(now)")
            try require(abs(now - expected) < 1e-9, "\(label) was \(now), expected \(expected)")
            last = now
        }
        try advance(10, nil, 0.00, "preparing")
        try advance(20, 0.5, 0.035, "decoding half")
        try advance(30, nil, 0.06, "opening")
        try advance(40, 0.5, 0.495, "developing half")
        try advance(50, 0.5, 0.94, "scanning half")
        try advance(55, nil, 0.96, "processing")
        try advance(60, 0.5, 0.98, "encoding half")
        try advance(70, nil, 0.99, "writing")
        try advance(70, 1, 1.0, "writing complete")
        try require(batch.phaseFraction == 1, "same-stage endpoint was not kept")
        try require(batch.beginSaving(itemID: photo), "saving rejected")
        try require(abs(batch.overallRenderFraction - 1) < 1e-9, "saving did not finish the item render")
        try require(batch.phaseFraction == nil, "saving fabricated a measurable fraction")
        try require(!batch.isComplete, "saving reported the batch complete before PhotoKit")
        try require(batch.markSaved(id: photo), "confirmed save rejected")
        try require(batch.overallRenderFraction == 1 && batch.isComplete,
                    "confirmed save did not finish the batch")
    }

    static func equalBandStageChangeDoesNotRegress() throws {
        var batch = MobileExportBatchState(totalCount: 1)
        let photo = UUID()
        try require(batch.beginItem(index: 0, id: photo), "item rejected")
        try require(batch.accept(runID: batch.runID, itemID: photo, stage: 2, fraction: 1),
                    "low preparation sample rejected")
        let high = batch.overallRenderFraction
        try require(high > 0, "preparation sample did not advance")
        try require(batch.accept(runID: batch.runID, itemID: photo, stage: 3, fraction: nil),
                    "opaque same-band stage rejected")
        try require(abs(batch.overallRenderFraction - high) < 1e-9,
                    "opaque same-band stage rewound overall progress")
    }

    static func multiItemOverallCrossesPhotos() throws {
        var batch = MobileExportBatchState(totalCount: 2)
        let first = UUID(), second = UUID()
        var last = 0.0
        func check(_ expected: Double, _ label: String) throws {
            let now = batch.overallRenderFraction
            try require(now + 1e-12 >= last, "\(label) regressed from \(last) to \(now)")
            try require(abs(now - expected) < 1e-9, "\(label) was \(now), expected \(expected)")
            last = now
        }
        try require(batch.beginItem(index: 0, id: first), "first item rejected")
        try check(0, "first begin")
        try require(batch.accept(runID: batch.runID, itemID: first, stage: 50, fraction: 0.5),
                    "first scanning sample rejected")
        try check(0.47, "first scanning half")
        try require(batch.beginSaving(itemID: first), "first saving rejected")
        try check(0.5, "first saving")
        try require(batch.markSaved(id: first), "first save rejected")
        try check(0.5, "first saved")
        try require(batch.beginItem(index: 1, id: second), "second item rejected")
        try check(0.5, "second begin")
        try require(batch.accept(runID: batch.runID, itemID: second, stage: 20, fraction: 0.5),
                    "second decoding sample rejected")
        try check(0.5175, "second decoding half")
        try require(batch.accept(runID: batch.runID, itemID: second, stage: 50, fraction: 0.5),
                    "second scanning sample rejected")
        try check(0.97, "second scanning half")
        try require(batch.beginSaving(itemID: second), "second saving rejected")
        try check(1.0, "second saving")
        try require(batch.markSaved(id: second), "second save rejected")
        try check(1.0, "second saved")
        try require(batch.isComplete && batch.savedCount == 2, "two-photo batch did not complete")
    }

    static func failureAndCancellationFreezeProgress() throws {
        let first = UUID(), second = UUID()
        var failed = MobileExportBatchState(totalCount: 2)
        try require(failed.beginItem(index: 0, id: first), "failure item rejected")
        try require(failed.accept(runID: failed.runID, itemID: first, stage: 50, fraction: 0.5),
                    "failure scanning sample rejected")
        let frozen = failed.overallRenderFraction
        try require(frozen > 0 && frozen < 1, "failure sample did not leave the item in progress")
        try require(failed.markFailed(id: first), "render failure rejected")
        try require(abs(failed.overallRenderFraction - frozen) < 1e-9,
                    "failure rewound the progress bar")
        try require(failed.hasFailed && !failed.isComplete, "failure fabricated completion")
        try require(!failed.beginItem(index: 1, id: second), "failed batch started another photo")

        var cancelled = MobileExportBatchState(totalCount: 2)
        try require(cancelled.beginItem(index: 0, id: first), "cancel item rejected")
        try require(cancelled.accept(runID: cancelled.runID, itemID: first, stage: 40, fraction: 0.5),
                    "cancel developing sample rejected")
        let beforeCancel = cancelled.overallRenderFraction
        cancelled.requestCancel()
        try require(!cancelled.accept(runID: cancelled.runID, itemID: first, stage: 60, fraction: 1),
                    "cancelled batch accepted fresh render progress")
        try require(abs(cancelled.overallRenderFraction - beforeCancel) < 1e-9,
                    "cancellation rewound the progress bar")
        try require(!cancelled.beginSaving(itemID: first) && !cancelled.markSaved(id: first),
                    "cancelled render fabricated an album save")
    }

    static func emptyBatchOverallRenderIsComplete() throws {
        let batch = MobileExportBatchState(totalCount: 0)
        try require(batch.overallRenderFraction == 1, "empty batch overall render is not complete")
    }

    static func retryRestartsLowerStages() throws {
        var batch = MobileExportBatchState(totalCount: 1)
        let photo = UUID()
        try require(batch.beginItem(index: 0, id: photo), "retry item rejected")
        try require(batch.accept(runID: batch.runID, itemID: photo, stage: 50, fraction: 0.8),
                    "original full-resolution progress rejected")
        let frozen = batch.overallRenderFraction
        try require(batch.restartCurrentItem(itemID: photo), "retry did not restart the item")
        try require(batch.currentStage == nil && batch.phaseFraction == nil,
                    "retry kept the failed stage/fraction")
        try require(batch.accept(runID: batch.runID, itemID: photo, stage: 20, fraction: 0.1),
                    "retry's lower stage was still rejected")
        try require(batch.overallRenderFraction >= frozen,
                    "retry regressed the visible batch fraction")
        try require(batch.beginSaving(itemID: photo), "retry could not enter the album stage")
        try require(batch.markSaved(id: photo), "retry could not be saved")
    }

    static func run() throws {
        try retryRestartsLowerStages()
        try stageBandsCoverTheWholeRender()
        try overallRenderProgressIsMonotonic()
        try equalBandStageChangeDoesNotRegress()
        try multiItemOverallCrossesPhotos()
        try failureAndCancellationFreezeProgress()
        try emptyBatchOverallRenderIsComplete()
        try noPrematureCompletion()
        try rejectsStaleAndInvalidEvents()
        try cancellationAndPartialFailure()
        try emptyBatch()
        try developProgressMapping()
    }
}

#if EXPORT_BATCH_PROGRESS_REGRESSION
@main enum ExportBatchProgressRegression {
    static func main() {
        do {
            try ExportBatchCases.run()
            print("Export batch progress PASS: actual save completion, stale/invalid stages, duplicate callbacks, cancellation and partial failures; developing node progress mapping")
        } catch {
            print("Export batch progress FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class ExportBatchProgressRegression: XCTestCase {
    func testFileCompletionWaitsForAlbumSuccess() throws { try ExportBatchCases.noPrematureCompletion() }
    func testStaleAndInvalidEvents() throws { try ExportBatchCases.rejectsStaleAndInvalidEvents() }
    func testCancellationAndPartialFailure() throws { try ExportBatchCases.cancellationAndPartialFailure() }
    func testEmptyBatch() throws { try ExportBatchCases.emptyBatch() }
    func testStageBands() throws { try ExportBatchCases.stageBandsCoverTheWholeRender() }
    func testOverallRenderMonotonic() throws { try ExportBatchCases.overallRenderProgressIsMonotonic() }
    func testEqualBandStageChange() throws { try ExportBatchCases.equalBandStageChangeDoesNotRegress() }
    func testMultiItemOverall() throws { try ExportBatchCases.multiItemOverallCrossesPhotos() }
    func testFailureAndCancellationFreeze() throws { try ExportBatchCases.failureAndCancellationFreezeProgress() }
    func testEmptyBatchOverallRender() throws { try ExportBatchCases.emptyBatchOverallRenderIsComplete() }
    func testDevelopProgressMapping() throws { try ExportBatchCases.developProgressMapping() }
    func testRetryRestartsLowerStages() throws { try ExportBatchCases.retryRestartsLowerStages() }
}
#endif
