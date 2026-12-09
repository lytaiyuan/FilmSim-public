#if DEBUG
import CryptoKit
import Darwin
import ImageIO
import SwiftUI

/// Exercises the real session/UI and native Photos adapter. Only explicit debug
/// launches enter here; input copies are never persisted to the user's library.
@MainActor
struct SessionExportExperimentView: View {
    @State private var session: MobileSession?
    @State private var status = "准备验证"
    @State private var regressionState = ""

    private var previewSnapshotRegression: Bool {
        ProcessInfo.processInfo.arguments.contains("--preview-snapshot-regression")
    }

    var body: some View {
        Group {
            if let session {
                if previewSnapshotRegression {
                    // Exercise the real editor preview while the regression
                    // drives edit/export/reopen through the same session.
                    PhotoEditorView(session: session, onBack: {}, onCopy: {}, onExport: {},
                                    initialStage: .finishing, initialTool: .light)
                } else {
                    MobileRootView(session: session)
                }
            }
            else { ProgressView(status).preferredColorScheme(.dark) }
        }
        .overlay(alignment: .topLeading) {
            if !regressionState.isEmpty {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("预览快照导出回归状态")
                    .accessibilityValue(regressionState)
                    .accessibilityIdentifier("preview-snapshot-export-regression-state")
                    .allowsHitTesting(false)
            }
        }
        .task { await run() }
    }

    private func run() async {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--filmsim-export-experiment"), flag+1 < args.count else { return }
        let name = args[flag+1]
        guard name.hasPrefix("FilmSimExportExperiment-"), !name.contains("/"), !name.contains("..") else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        let output = folder.appendingPathComponent("Results/Session-\(UUID().uuidString)", isDirectory: true)
        var imports: [MobilePhoto] = []
        defer {
            session?.selection = nil; session?.releasePreview(); session?.photos = []
            for photo in imports {
                try? FileManager.default.removeItem(at: photo.sourceURL)
                try? FileManager.default.removeItem(at: photo.thumbnailURL)
            }
        }
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let supported = MobileLibrary.rawExtensions.union(["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff"])
            var files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { supported.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            if let filter = args.firstIndex(of: "--only-fixture"), filter+1 < args.count {
                files = files.filter { $0.lastPathComponent == args[filter+1] }
            }
            guard !files.isEmpty else { throw MobileFailure.message("没有测试照片。") }
            if args.contains("--filmsim-export-probe") {
                await runExportProbe(files: files, output: output, args: args)
                return
            }
            if args.contains("--preview-snapshot-regression") {
                await runPreviewSnapshotRegression(files: files, output: output)
                return
            }
            if args.contains("--pause-resume-regression") {
                await runPauseResumeRegression(files: files, output: output)
                return
            }
            let saver = ExperimentPhotoLibrarySaver()
            let model = MobileSession(photoLibrary: saver)
            let cancelAfterFirstSave = args.contains("--cancel-after-first-save")
            if cancelAfterFirstSave { await saver.cancelAfterFirstCommit { model.cancelExport() } }
            while !model.libraryReady { try await Task.sleep(for: .milliseconds(10)) }
            let importer = MobileRenderer()
            for file in files {
                var photo = try await importer.importFile(file)
                photo.edit.edgeEnabled = true; photo.edit.dateEnabled = true
                imports.append(photo)
            }
            model.photos = imports
            model.isSelecting = true; model.picked = Set(imports.map(\.id))
            session = model
            var options = MobileExportOptions()
            if let format = args.firstIndex(of: "--export-format"), format+1 < args.count,
               let value = MobileExportFormat(rawValue: args[format+1]) { options.format = value }
            let trace = ExperimentProgressTrace()
            let observer = Task { @MainActor in
                while !Task.isCancelled {
                    trace.record(model)
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                }
            }
            await model.export(options)
            observer.cancel(); trace.record(model)
            let receipts = await saver.receipts()
            let denied = args.contains("--expect-photos-denied")
            let passed = denied
                ? model.needsPhotoSettings && model.exportResults.isEmpty && receipts.isEmpty
                : cancelAfterFirstSave
                    ? model.error == nil && model.exportBatch?.cancelRequested == true &&
                        model.exportSavedFiles.count == 1 && receipts.count == 1 && model.exportResults.count == 1
                    : model.error == nil && model.exportBatch?.isComplete == true && receipts.count == files.count
            let report = ExperimentSessionReport(passed: passed && trace.fractionsValid, expectedPermissionDenied: denied,
                cancelAfterFirstSave: cancelAfterFirstSave,
                format: options.format.rawValue, inputs: files.map(\.lastPathComponent),
                generatedFiles: model.exportResults.map(\.path), savedCount: model.exportSavedFiles.count,
                assetIdentifiers: receipts.compactMap(\.assetLocalIdentifier), error: model.error,
                stages: trace.stages, fractionsValid: trace.fractionsValid)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output.appendingPathComponent("session-results.json"), options: .atomic)
            print("FilmSim session experiment: \(passed && trace.fractionsValid ? "PASS" : "FAIL") \(receipts.count)/\(files.count) format=\(options.format.rawValue) report=\(output.path)")
        } catch {
            status = error.localizedDescription
            print("FilmSim session experiment: FAIL \(status)")
        }
    }

    /// Device A/B probe: real renderer and export pipeline with a fake
    /// PhotoKit boundary. Writes probe.json under the run's output folder,
    /// prints PROBE_RESULT and exits so `devicectl process launch --console`
    /// returns. Never touches the user's photo library.
    private func runExportProbe(files: [URL], output: URL, args: [String]) async {
        print("FilmSim export probe: begin \(files.map(\.lastPathComponent).joined(separator: ","))")
        let saver = ProbePhotoLibrarySaver()
        let model = MobileSession(photoLibrary: saver)
        var imports: [MobilePhoto] = []
        do {
            while !model.libraryReady { try await Task.sleep(for: .milliseconds(10)) }
            let importer = MobileRenderer()
            for file in files {
                var photo = try await importer.importFile(file)
                photo.edit.edgeEnabled = !args.contains("--no-edge")
                photo.edit.edgeFormat = "135_full"
                photo.edit.dateEnabled = true
                photo.edit.grainActive = true
                photo.edit.halationActive = true
                photo.edit.glareActive = true
                imports.append(photo)
            }
            model.photos = imports
            model.isSelecting = true
            model.picked = Set(imports.map(\.id))
            session = model
            var options = MobileExportOptions()
            if let index = args.firstIndex(of: "--export-format"), index + 1 < args.count,
               let value = MobileExportFormat(rawValue: args[index + 1]) { options.format = value }
            if let index = args.firstIndex(of: "--probe-long-edge"), index + 1 < args.count,
               let value = Int(args[index + 1]), value > 0 { options.longEdge = value }
            let fixedSeeds = ProcessInfo.processInfo.environment["SPEKTRAFILM_FIXED_SEEDS"] ?? "unset"
            let blurMode = ProcessInfo.processInfo.environment["SPEKTRAFILM_EXPORT_BLUR"] ?? "whole(default)"
            let cancelAfter = args.firstIndex(of: "--probe-cancel-after-ms").flatMap { index in
                index + 1 < args.count ? Int(args[index + 1]) : nil
            }
            let cancelState = ProbeCancelState()
            var cancelTask: Task<Void, Never>?
            if let cancelAfter, cancelAfter > 0 {
                cancelTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(cancelAfter))
                    guard !Task.isCancelled else { return }
                    cancelState.markRequested()
                    model.cancelExport()
                }
            }
            let started = DispatchTime.now().uptimeNanoseconds
            await model.export(options)
            let ended = DispatchTime.now().uptimeNanoseconds
            let totalSeconds = Double(ended - started) / 1_000_000_000
            cancelTask?.cancel()
            let receipts = await saver.receipts()
            var reports: [[String: Any]] = []
            for url in model.exportResults {
                reports.append(ProbeReport.summary(for: url, output: output))
            }
            let probe: [String: Any] = [
                "kind": "export_probe",
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "machine": ProcessInfo.processInfo.hostName,
                "fixture": files.map(\.lastPathComponent),
                "format": options.format.rawValue,
                "long_edge": options.longEdge ?? 0,
                "edge_enabled": !args.contains("--no-edge"),
                "fixed_seeds_env": fixedSeeds,
                "blur_mode_env": blurMode,
                "cancel_requested_ms": cancelAfter ?? 0,
                "cancel_requested_after_seconds": cancelState.requestSeconds(since: started) ?? -1,
                "cancel_to_stop_seconds": cancelState.stopLatency(ended: ended) ?? -1,
                "total_seconds": totalSeconds,
                "saved_count": model.exportSavedFiles.count,
                "receipt_count": receipts.count,
                "result_count": model.exportResults.count,
                "error": model.error ?? "",
                "results": reports
            ]
            let data = try JSONSerialization.data(withJSONObject: probe, options: [.prettyPrinted, .sortedKeys])
            let reportURL = output.appendingPathComponent("probe.json")
            try data.write(to: reportURL, options: .atomic)
            let line = String(decoding: data, as: UTF8.self).split(separator: "\n").joined(separator: " ")
            print("PROBE_RESULT \(line)")
            print("FilmSim export probe: report=\(reportURL.path)")
        } catch {
            print("FilmSim export probe: FAIL \(error.localizedDescription)")
        }
        model.selection = nil
        model.releasePreview()
        model.photos = []
        session = nil
        for photo in imports {
            try? FileManager.default.removeItem(at: photo.sourceURL)
            try? FileManager.default.removeItem(at: photo.thumbnailURL)
        }
        print("PROBE_DONE")
        fflush(stdout)
        Darwin.exit(0)
    }

    /// Deterministic regression for the foreground pause added after the
    /// 2026-12-05 incident. It drives the real session and renderer: the
    /// developing stage is interrupted with a scene transition, the page must
    /// publish its resume entry, the resumed run must finish, and the photo
    /// must reach the library exactly once. A fake saver keeps this
    /// independent of PhotoKit permission and timing; the native adapter is
    /// covered by the `--session-export` modes.
    private func runPauseResumeRegression(files: [URL], output: URL) async {
        regressionState = "running"
        var report = PauseResumeReport(passed: false, pausedInDeveloping: false,
            interruptedPage: false, resumed: false, savedCount: 0, receiptCount: 0,
            duplicateReceipts: 0, error: nil, generatedFiles: 0)
        do {
            guard let file = files.first else { throw MobileFailure.message("没有测试照片。") }
            let saver = PauseResumePhotoLibrarySaver()
            let model = MobileSession(photoLibrary: saver, persistsEdits: false)
            while !model.libraryReady {
                if let error = model.error { throw MobileFailure.message(error) }
                try await Task.sleep(for: .milliseconds(10))
            }
            let importer = MobileRenderer()
            var photo = try await importer.importFile(file)
            defer {
                try? FileManager.default.removeItem(at: photo.sourceURL)
                try? FileManager.default.removeItem(at: photo.thumbnailURL)
            }
            photo.edit.edgeEnabled = true
            photo.edit.dateEnabled = true
            model.photos = [photo]
            model.isSelecting = true
            model.picked = [photo.id]
            session = model
            var options = MobileExportOptions()
            options.format = .jpeg
            let audit = PauseResumeAudit()
            let monitor = Task { @MainActor in
                // Wait for real render work, then close admission the way a
                // system transition would.
                for _ in 0..<6000 where !Task.isCancelled {
                    if case .exporting = model.exportPage,
                       (model.exportBatch?.currentStage ?? 0) >= 40 {
                        audit.pausedInDeveloping = true
                        model.scenePhaseChanged(.inactive)
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                for _ in 0..<600 where !Task.isCancelled {
                    if case .interrupted = model.exportPage { audit.interruptedPage = true; break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard audit.interruptedPage else { return }
                if ProcessInfo.processInfo.arguments.contains("--hold-interruption") {
                    // Leave the interrupted page on screen so the host can
                    // capture it; no resume happens in this mode.
                    audit.held = true
                    for _ in 0..<1200 where !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    return
                }
                // The export task publishes the page and clears its own state
                // just after; retry until the resume is accepted.
                for _ in 0..<200 where !Task.isCancelled {
                    model.scenePhaseChanged(.active)
                    model.resumeInterruptedExport()
                    if case .interrupted = model.exportPage {
                        try? await Task.sleep(for: .milliseconds(10))
                    } else {
                        audit.resumed = true
                        break
                    }
                }
                for _ in 0..<9000 where !Task.isCancelled {
                    if !model.busy, case .completed = model.exportPage { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
            await model.export(options)
            await monitor.value
            let receipts = await saver.receipts()
            if audit.held {
                let held = PauseHoldReport(pausedInDeveloping: audit.pausedInDeveloping,
                    interruptedPage: audit.interruptedPage, savedCount: model.exportSavedFiles.count,
                    generatedFiles: model.exportResults.count, phase: model.exportPhase,
                    status: model.exportStatus)
                regressionState = "interrupted"
                if let data = try? JSONEncoder().encode(held) {
                    try? data.write(to: output.appendingPathComponent("pause-hold.json"), options: .atomic)
                }
                print("FilmSim session experiment: HOLD interrupt-page saved=\(model.exportSavedFiles.count)")
                return
            }
            let duplicates = receipts.count - Set(receipts.map(\.sourceURL)).count
            report = PauseResumeReport(
                passed: audit.pausedInDeveloping && audit.interruptedPage && audit.resumed &&
                    model.error == nil && model.exportBatch?.isComplete == true &&
                    receipts.count == 1 && model.exportSavedFiles.count == 1 &&
                    model.exportResults.count == 1 && duplicates == 0,
                pausedInDeveloping: audit.pausedInDeveloping,
                interruptedPage: audit.interruptedPage,
                resumed: audit.resumed,
                savedCount: model.exportSavedFiles.count,
                receiptCount: receipts.count,
                duplicateReceipts: duplicates,
                error: model.error,
                generatedFiles: model.exportResults.count)
            print("FilmSim session experiment: \(report.passed ? "PASS" : "FAIL") pause-resume paused=\(audit.pausedInDeveloping) interrupted=\(audit.interruptedPage) resumed=\(audit.resumed) saved=\(model.exportSavedFiles.count) receipts=\(receipts.count)")
        } catch {
            report.error = error.localizedDescription
            print("FilmSim session experiment: FAIL pause-resume \(report.error ?? "")")
        }
        regressionState = report.passed ? "passed" : "failed"
        if let data = try? JSONEncoder().encode(report) {
            try? data.write(to: output.appendingPathComponent("pause-resume.json"), options: .atomic)
        }
    }

    /// Deterministic regression for the stale-preview fix. It drives the real
    /// session/renderer but never reaches PhotoKit: the saver below only
    /// records receipts. Edit A publishes a snapshot, the photo is reopened
    /// from it, edit B is completed and exported, then edit C is left pending
    /// across another export so the final catch-up must render current pixels.
    private func runPreviewSnapshotRegression(files: [URL], output: URL) async {
        regressionState = "running"
        var failures: [String] = []
        var errorMessage: String?
        var reopenedWithSnapshot = false
        var completedPreviewMatches = false
        var completedExportKeptPreview = false
        var completedExportNoExtraDevelop = false
        var staleSnapshotBeforeExport = false
        var pendingExportKeptPreview = false
        var pendingExportCaughtUp = false
        var staleSnapshotRejected = false
        var savedCount = 0
        var reopenedKey = ""
        var completedKey = ""
        var finalKey = ""
        do {
            guard let file = files.first else { throw MobileFailure.message("没有测试照片。") }
            let saver = PreviewSnapshotRegressionPhotoLibrarySaver()
            let model = MobileSession(photoLibrary: saver, persistsEdits: false)
            while !model.libraryReady {
                if let error = model.error { throw MobileFailure.message(error) }
                try await Task.sleep(for: .milliseconds(10))
            }
            let importer = MobileRenderer()
            var photo = try await importer.importFile(file)
            defer {
                try? FileManager.default.removeItem(at: photo.sourceURL)
                try? FileManager.default.removeItem(at: photo.thumbnailURL)
            }
            photo.edit.edgeEnabled = true
            photo.edit.dateEnabled = true
            model.photos = [photo]
            model.selection = photo.id
            session = model
            model.renderPreview()
            try await waitForPreview(model, "initial edit A")
            try await waitForSnapshot(model)
            let startsAfterA = renderStarts(model)
            reopenedKey = previewKey(model)
            model.selection = nil
            model.select(photo.id)
            try await waitForPreview(model, "reopen from snapshot A")
            let reopened = model.debugPreviewSnapshotState
            reopenedWithSnapshot = renderStarts(model) == startsAfterA &&
                snapshotMatchesCurrent(reopened) && previewKey(model) == reopenedKey
            if !reopenedWithSnapshot { failures.append("reopen did not reuse the matching snapshot") }

            // Complete edit B in the live preview. The in-memory snapshot is
            // still A, so the export that follows must not expose or accept it.
            model.edit.filmExposure = 0.4
            try await waitForPreview(model, "edit B")
            let beforeCompletedExport = model.debugPreviewSnapshotState
            completedKey = snapshotString(beforeCompletedExport, "previewKey")
            let completedTexture = textureID(model)
            completedPreviewMatches = snapshotMatchesCurrent(beforeCompletedExport) && !completedKey.isEmpty
            staleSnapshotBeforeExport = !snapshotBool(beforeCompletedExport, "snapshotMatchesCurrent")
            let startsBeforeCompletedExport = renderStarts(model)
            var options = MobileExportOptions()
            options.quality = 0.8
            let completedExport = await exportAndObserve(model, options: options,
                expectedKey: completedKey, expectedTexture: completedTexture)
            let afterCompletedExport = model.debugPreviewSnapshotState
            completedExportKeptPreview = completedExport.sawExport &&
                completedExport.keptDisplayedPreview &&
                snapshotString(afterCompletedExport, "previewKey") == completedKey &&
                textureID(model) == completedTexture
            completedExportNoExtraDevelop = renderStarts(model) == startsBeforeCompletedExport
            if !completedPreviewMatches { failures.append("completed edit B did not match its preview") }
            if !completedExportKeptPreview { failures.append("completed edit B was not retained through export") }
            if !completedExportNoExtraDevelop { failures.append("completed edit B was developed again after export") }
            if !staleSnapshotBeforeExport { failures.append("test setup did not keep a stale snapshot A before export") }

            // Leave edit C pending, export immediately, then require the
            // post-export render to install C rather than stale snapshot A.
            let startsBeforePendingExport = renderStarts(model)
            model.edit.filmExposure = 0.75
            let pendingKey = snapshotString(model.debugPreviewSnapshotState, "currentKey")
            let pendingExport = await exportAndObserve(model, options: options,
                expectedKey: completedKey, expectedTexture: completedTexture)
            pendingExportKeptPreview = pendingExport.sawExport && pendingExport.keptDisplayedPreview && pendingKey != completedKey
            try await waitForPreview(model, "pending edit C catch-up")
            let final = model.debugPreviewSnapshotState
            finalKey = snapshotString(final, "previewKey")
            pendingExportCaughtUp = renderStarts(model) > startsBeforePendingExport &&
                snapshotMatchesCurrent(final) && finalKey == snapshotString(final, "currentKey") &&
                finalKey != completedKey
            staleSnapshotRejected = pendingExportKeptPreview && !snapshotBool(final, "snapshotMatchesCurrent")
            if !pendingExportKeptPreview { failures.append("pending edit C replaced the last displayed texture during export") }
            if !pendingExportCaughtUp { failures.append("pending edit C did not render after export") }
            if !staleSnapshotRejected { failures.append("stale snapshot A was accepted as edit C") }
            savedCount = await saver.receipts().count
            if savedCount != 2 { failures.append("fake Photos adapter received \(savedCount) saves instead of 2") }
            if model.error != nil { failures.append("session error: \(model.error!)") }
        } catch {
            errorMessage = error.localizedDescription
        }
        let report = PreviewSnapshotExportRegressionReport(
            passed: failures.isEmpty && errorMessage == nil, failures: failures,
            reopenedWithSnapshot: reopenedWithSnapshot,
            completedPreviewMatches: completedPreviewMatches,
            completedExportKeptPreview: completedExportKeptPreview,
            completedExportNoExtraDevelop: completedExportNoExtraDevelop,
            staleSnapshotBeforeExport: staleSnapshotBeforeExport,
            pendingExportKeptPreview: pendingExportKeptPreview,
            pendingExportCaughtUp: pendingExportCaughtUp,
            staleSnapshotRejected: staleSnapshotRejected,
            savedCount: savedCount, error: errorMessage,
            reopenedKey: reopenedKey, completedKey: completedKey, finalKey: finalKey)
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output.appendingPathComponent("preview-snapshot-results.json"), options: .atomic)
        } catch { errorMessage = error.localizedDescription }
        let passed = report.passed && errorMessage == nil
        let messages = failures + (errorMessage.map { ["error: \($0)"] } ?? [])
        regressionState = passed ? "passed" : "failed: " + messages.joined(separator: "; ")
        print("FilmSim preview snapshot export regression: \(passed ? "PASS" : "FAIL") \(regressionState)")
    }

    private func waitForPreview(_ model: MobileSession, _ label: String) async throws {
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            let state = model.debugPreviewSnapshotState
            let rendering = model.debugPreviewLifecycleSnapshot["rendering"] as? Bool ?? true
            if snapshotMatchesCurrent(state) && !rendering { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MobileFailure.message("预览未完成：\(label)")
    }

    private func waitForSnapshot(_ model: MobileSession) async throws {
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if let photo = model.currentPhoto,
               (try? MobileEditorSnapshotStore.existing(for: photo)) != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MobileFailure.message("编辑快照未发布。")
    }

    private func exportAndObserve(_ model: MobileSession, options: MobileExportOptions,
                                  expectedKey: String, expectedTexture: String) async -> PreviewSnapshotExportObservation {
        let observation = PreviewSnapshotExportObservation()
        let observer = Task { @MainActor in
            while !Task.isCancelled {
                let state = model.debugPreviewSnapshotState
                if snapshotBool(state, "exporting") {
                    observation.sawExport = true
                    let texture = textureID(model)
                    let key = snapshotString(state, "previewKey")
                    if texture.isEmpty || texture != expectedTexture || key != expectedKey {
                        observation.keptDisplayedPreview = false
                    }
                } else if observation.sawExport {
                    break
                }
                do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
            }
        }
        // Let the observer enter its loop before the export becomes observable.
        try? await Task.sleep(for: .milliseconds(10))
        await model.export(options)
        observer.cancel()
        await observer.value
        return observation
    }

    private func renderStarts(_ model: MobileSession) -> Int {
        model.debugPreviewLifecycleSnapshot["renderStarts"] as? Int ?? 0
    }
    private func textureID(_ model: MobileSession) -> String {
        model.debugPreviewLifecycleSnapshot["textureID"] as? String ?? ""
    }
    private func previewKey(_ model: MobileSession) -> String {
        snapshotString(model.debugPreviewSnapshotState, "previewKey")
    }
    private func snapshotMatchesCurrent(_ state: [String: Any]) -> Bool {
        snapshotBool(state, "previewMatchesCurrent")
    }
    private func snapshotBool(_ state: [String: Any], _ key: String) -> Bool {
        state[key] as? Bool ?? false
    }
    private func snapshotString(_ state: [String: Any], _ key: String) -> String {
        state[key] as? String ?? ""
    }
}

private actor PreviewSnapshotRegressionPhotoLibrarySaver: MobilePhotoLibrarySaving {
    private var saved: [MobilePhotoLibrarySaveReceipt] = []
    func authorize() async throws {}
    func save(_ fileURL: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        let receipt = MobilePhotoLibrarySaveReceipt(sourceURL: fileURL,
            assetLocalIdentifier: "snapshot-regression-\(saved.count + 1)")
        saved.append(receipt)
        return receipt
    }
    func receipts() -> [MobilePhotoLibrarySaveReceipt] { saved }
}

@MainActor private final class PreviewSnapshotExportObservation {
    var sawExport = false
    var keptDisplayedPreview = true
}

private struct PreviewSnapshotExportRegressionReport: Encodable {
    let passed: Bool
    let failures: [String]
    let reopenedWithSnapshot: Bool
    let completedPreviewMatches: Bool
    let completedExportKeptPreview: Bool
    let completedExportNoExtraDevelop: Bool
    let staleSnapshotBeforeExport: Bool
    let pendingExportKeptPreview: Bool
    let pendingExportCaughtUp: Bool
    let staleSnapshotRejected: Bool
    let savedCount: Int
    let error: String?
    let reopenedKey: String
    let completedKey: String
    let finalKey: String
}

@MainActor private final class PauseResumeAudit {
    var pausedInDeveloping = false
    var interruptedPage = false
    var resumed = false
    var held = false
}

private struct PauseHoldReport: Encodable {
    let pausedInDeveloping: Bool
    let interruptedPage: Bool
    let savedCount: Int
    let generatedFiles: Int
    let phase: String
    let status: String
}

private struct PauseResumeReport: Encodable {
    let passed: Bool
    let pausedInDeveloping: Bool
    let interruptedPage: Bool
    let resumed: Bool
    let savedCount: Int
    let receiptCount: Int
    let duplicateReceipts: Int
    var error: String?
    let generatedFiles: Int
}

/// Records each album handoff instead of submitting it. The pause contract is
/// about how many times a photo reaches the library and in what state, not
/// about PhotoKit itself.
private actor PauseResumePhotoLibrarySaver: MobilePhotoLibrarySaving {
    private var saved: [MobilePhotoLibrarySaveReceipt] = []
    func authorize() async throws {}
    func save(_ url: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        let receipt = MobilePhotoLibrarySaveReceipt(sourceURL: url,
            assetLocalIdentifier: "pause-resume-\(saved.count + 1)")
        saved.append(receipt)
        print("FilmSim session experiment: pause-resume save \(receipt.assetLocalIdentifier ?? "unknown")")
        return receipt
    }
    func receipts() -> [MobilePhotoLibrarySaveReceipt] { saved }
}

private actor ExperimentPhotoLibrarySaver: MobilePhotoLibrarySaving {
    private let saver = MobilePhotoLibrarySaver()
    private var saved: [MobilePhotoLibrarySaveReceipt] = []
    private var afterFirstCommit: (@MainActor @Sendable () -> Void)?
    func cancelAfterFirstCommit(_ action: @escaping @MainActor @Sendable () -> Void) { afterFirstCommit = action }
    func authorize() async throws { try await saver.authorize() }
    func save(_ url: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        let receipt = try await saver.save(url)
        saved.append(receipt)
        print("FilmSim session experiment: Photos committed \(receipt.assetLocalIdentifier ?? "unknown")")
        if saved.count == 1, let action = afterFirstCommit {
            afterFirstCommit = nil
            await action()
        }
        return receipt
    }
    func receipts() -> [MobilePhotoLibrarySaveReceipt] { saved }
}

@MainActor private final class ExperimentProgressTrace {
    private(set) var stages: [String] = []
    private(set) var fractionsValid = true
    private var previousKey = ""
    private var previousFraction: Double?
    func record(_ session: MobileSession) {
        guard session.exportProgress != nil else { return }
        let key = "\(session.exportBatch?.currentIndex ?? -1):\(session.exportPhase)"
        let fraction = session.exportBatch?.phaseFraction
        if let fraction {
            fractionsValid = fractionsValid && fraction.isFinite && (0...1).contains(fraction)
            if key == previousKey, let previousFraction { fractionsValid = fractionsValid && fraction >= previousFraction }
        }
        if key != previousKey {
            stages.append(key)
            print("FilmSim session experiment: stage \(key) saved=\(session.exportSavedFiles.count)")
        }
        previousKey = key; previousFraction = fraction
    }
}

private struct ExperimentSessionReport: Encodable {
    let passed: Bool
    let expectedPermissionDenied: Bool
    let cancelAfterFirstSave: Bool
    let format: String
    let inputs: [String]
    let generatedFiles: [String]
    let savedCount: Int
    let assetIdentifiers: [String]
    let error: String?
    let stages: [String]
    let fractionsValid: Bool
}

// MARK: - Device export probe

@MainActor private final class ProbeCancelState {
    private var requestedAt: UInt64?
    func markRequested() { requestedAt = DispatchTime.now().uptimeNanoseconds }
    func requestSeconds(since start: UInt64) -> Double? {
        guard let requestedAt, requestedAt >= start else { return nil }
        return Double(requestedAt - start) / 1_000_000_000
    }
    func stopLatency(ended: UInt64) -> Double? {
        guard let requestedAt, ended >= requestedAt else { return nil }
        return Double(ended - requestedAt) / 1_000_000_000
    }
}

/// Records the album handoff without submitting it: the probe measures the
/// renderer/file path and must never add assets to the user's library.
private actor ProbePhotoLibrarySaver: MobilePhotoLibrarySaving {
    private var saved: [MobilePhotoLibrarySaveReceipt] = []
    func authorize() async throws {}
    func save(_ url: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        let receipt = MobilePhotoLibrarySaveReceipt(sourceURL: url,
            assetLocalIdentifier: "probe-\(saved.count + 1)")
        saved.append(receipt)
        return receipt
    }
    func receipts() -> [MobilePhotoLibrarySaveReceipt] { saved }
}

private enum ProbeReport {
    static func summary(for file: URL, output: URL) -> [String: Any] {
        var row: [String: Any] = ["file": file.lastPathComponent, "path": file.path]
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           let size = attributes[.size] as? NSNumber { row["bytes"] = size.intValue }
        if let data = try? Data(contentsOf: file) {
            row["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            row["width"] = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            row["height"] = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            row["orientation"] = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 0
        }
        let memoryURL = file.deletingPathExtension().appendingPathExtension("memory.json")
        if let memory = memorySummary(at: memoryURL, output: output) { row["memory"] = memory }
        return row
    }

    static func memorySummary(at url: URL, output: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var summary: [String: Any] = ["path": url.path]
        if let duration = (object["duration_milliseconds"] as? NSNumber)?.doubleValue {
            summary["duration_seconds"] = duration / 1000
        }
        if let peak = (object["sampled_peak_bytes"] as? NSNumber)?.doubleValue {
            summary["peak_footprint_bytes"] = Int(peak)
        }
        if let phases = object["phases"] as? [[String: Any]] {
            summary["phases"] = phases.map { phase -> [String: Any] in
                ["name": phase["name"] as? String ?? "",
                 "duration_seconds": ((phase["duration_milliseconds"] as? NSNumber)?.doubleValue ?? 0) / 1000]
            }
        }
        if let diagnostics = object["diagnostics"] as? [String: Any],
           let submissions = diagnostics["gpu_submissions"] as? [[String: Any]] {
            var maximumGPU = 0.0
            var maximumWait = 0.0
            var maximumLabel = ""
            for submission in submissions {
                let start = (submission["gpu_start_seconds"] as? NSNumber)?.doubleValue ?? -1
                let end = (submission["gpu_end_seconds"] as? NSNumber)?.doubleValue ?? -1
                let gpuMilliseconds = (end - start) * 1000
                if gpuMilliseconds > maximumGPU {
                    maximumGPU = gpuMilliseconds
                    maximumLabel = submission["label"] as? String ?? ""
                }
                maximumWait = max(maximumWait,
                    (submission["wait_milliseconds"] as? NSNumber)?.doubleValue ?? 0)
            }
            summary["gpu_submissions"] = submissions.count
            summary["max_gpu_submission_ms"] = maximumGPU
            summary["max_gpu_submission_label"] = maximumLabel
            summary["max_wait_ms"] = maximumWait
            summary["dropped_submissions"] = (diagnostics["dropped_submissions"] as? NSNumber)?.intValue ?? 0
        }
        try? FileManager.default.copyItem(at: url, to: output.appendingPathComponent(url.lastPathComponent))
        return summary
    }
}
#endif
