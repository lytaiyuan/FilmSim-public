#if DEBUG
import SwiftUI

/// Actual editor/gestures with copied fixtures and a private preference suite.
/// This session never persists edits into the user's photo library database.
@MainActor
struct EditorExperimentView: View {
    @State private var session: MobileSession?
    @State private var status = "正在读取测试照片"
    @State private var showsExport = false
    @State private var preferences: MobileExportPreferences?
    @State private var histogramPreferences: UserDefaults?
    @State private var compareSnapshotReady = false
    @State private var compareStage = "idle"
    @State private var compareError: String?
    @State private var compareTask: Task<Void, Never>?
    private var previewToolsRegression: Bool { ProcessInfo.processInfo.arguments.contains("--preview-tools-regression") }
    private var filmEdgeLaunch: Bool { ProcessInfo.processInfo.arguments.contains("--film-edge") }
    private var compareSnapshotRegression: Bool { ProcessInfo.processInfo.arguments.contains("--compare-snapshot-regression") }
    private var sceneLifecycleRegression: Bool { ProcessInfo.processInfo.arguments.contains("--scene-lifecycle-regression") }
    private var lifecycleDiagnostics: Bool { previewToolsRegression || sceneLifecycleRegression || compareSnapshotRegression }
    /// The film-edge fixture opens the development stage directly on the edge
    /// panel so its framing entry can be driven and captured without first
    /// hunting through the tool row.
    private var initialStage: MobileEditStage { previewToolsRegression || filmEdgeLaunch ? .development : .finishing }
    private var initialTool: EditGroup { filmEdgeLaunch ? .edge : (previewToolsRegression ? .film : .light) }

    var body: some View {
        Group {
            if let session {
                if lifecycleDiagnostics {
                    PhotoEditorView(session: session, onBack: {}, onCopy: {}, onExport: { showsExport = true },
                                    initialStage: initialStage, initialTool: initialTool,
                                    histogramPreferences: histogramPreferences ?? .standard)
                        .mobileSceneLifecycle(session: session)
                } else {
                    PhotoEditorView(session: session, onBack: {}, onCopy: {}, onExport: { showsExport = true },
                                    initialStage: initialStage, initialTool: initialTool,
                                    histogramPreferences: histogramPreferences ?? .standard)
                }
            } else { ProgressView(status).preferredColorScheme(.dark) }
        }
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("--post-crop-regression"), let session {
                Color.clear.frame(width: 1,height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("编辑器几何状态")
                    .accessibilityValue(geometrySnapshot(session))
                    .accessibilityIdentifier("editor-experiment-geometry-state")
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if lifecycleDiagnostics, let session {
                Color.clear.frame(width: 1,height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("编辑器生命周期状态")
                    .accessibilityValue(lifecycleSnapshot(session))
                    .accessibilityIdentifier("editor-experiment-lifecycle-state")
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if compareSnapshotRegression, let session {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("编辑器快照对比状态")
                    .accessibilityValue(compareSnapshot(session))
                    .accessibilityIdentifier("editor-compare-state")
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 6) {
                if compareSnapshotRegression, let session {
                    Button("重开快照") { reopenSnapshot(session) }
                        .accessibilityIdentifier("editor-compare-reopen")
                        .disabled(!compareSnapshotReady || session.isComparing || session.previewRendering || session.busy)
                    Button(session.isComparing ? "松开对比" : "对比原片") {
                        session.setComparing(!session.isComparing)
                    }
                    .accessibilityIdentifier("editor-compare-toggle")
                    .disabled(session.preview?.origin != .snapshot)
                }
                if sceneLifecycleRegression {
                    Button("内存警告") {
                        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification,object: nil)
                    }
                    .accessibilityIdentifier("editor-experiment-memory-warning")
                }
            }
            .font(.system(size: 10)).padding(4)
        }
        .task { await open() }
        .onDisappear { compareTask?.cancel() }
        .sheet(isPresented: $showsExport) {
            if let preferences {
                ExportOptionsSheet(count: 1, originalLabel: "", preferences: preferences) { options in
                    print("FilmSim editor experiment: confirmed quality \(options.quality) format=\(options.format.rawValue)")
                    showsExport = false
                } onExportOriginal: {
                    print("FilmSim editor experiment: original export requested")
                    showsExport = false
                }
            }
        }
    }
    private func open() async {
        guard session == nil else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--filmsim-editor-experiment"), flag+1 < args.count else { return }
        let name = args[flag+1]
        guard name.hasPrefix("FilmSimExportExperiment-"), !name.contains("/"), !name.contains(".."),
              let store = UserDefaults(suiteName: "FilmSim.EditorExperiment.\(name)") else { return }
        preferences = MobileExportPreferences(store: store)
        histogramPreferences = store
        if previewToolsRegression { store.removeObject(forKey: "FilmSim.editor.showHistogram") }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { MobileLibrary.imageExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let url = urls.first else { throw MobileFailure.message("缺少测试照片。") }
            let value = MobileSession(persistsEdits: false)
            while !value.libraryReady {
                if let error = value.error { throw MobileFailure.message(error) }
                try await Task.sleep(for: .milliseconds(10))
            }
            var photo: MobilePhoto
            if let imported = value.photos.first(where: {
                $0.filename == url.lastPathComponent &&
                    FileManager.default.contentsEqual(atPath: $0.sourceURL.path, andPath: url.path)
            }) {
                photo = imported
            } else {
                photo = try await value.renderer.importFile(url)
                // Keep fixture originals indexed across XCTest relaunches.
                try await value.renderer.persist(value.photos + [photo])
            }
            photo.edit.cropAspect = "free"
            if args.contains("--post-crop-regression") {
                // Reproduce the user's pre-edge selection. Actual toggling,
                // migration and undo must go through the editor/session UI.
                photo.edit.edgeEnabled = false
                photo.edit.cropAspect = "original"
                photo.edit.cropX = 0.09278350515463923
                photo.edit.cropY = 0.109106529209622
                photo.edit.cropWidth = 0.79495990836197
                photo.edit.cropHeight = 0.79495990836197
            } else if args.contains("--film-edge") { photo.edit.edgeEnabled = true; photo.edit.dateEnabled = true }
            if args.contains("--compare-snapshot-regression") {
                // A deliberately strong, geometric edit makes the developed
                // frame easy to distinguish from the camera source on screen.
                photo.edit.filmStock = "ilford_hp5_plus_400"
                photo.edit.printStock = value.catalog.first { $0.id == photo.edit.filmStock }?.targetPrint
                    ?? photo.edit.printStock
                photo.edit.postExposure = -1.0
                photo.edit.contrast = 0.4
                photo.edit.cropX = 0.08; photo.edit.cropY = 0.08
                photo.edit.cropWidth = 0.84; photo.edit.cropHeight = 0.84
                photo.edit.quarterTurns = 1
                photo.edit.flipHorizontal = true
            }
            value.photos = [photo]; value.selection = photo.id
            session = value
            value.renderPreview()
            if args.contains("--compare-snapshot-regression") {
                prepareCompareSnapshot(value, photo: photo)
            }
        } catch { status = error.localizedDescription; print("FilmSim editor experiment: FAIL \(status)") }
    }
    /// Wait for the normal live render to publish its settle snapshot, without
    /// opening or changing production snapshot lookup.
    private func prepareCompareSnapshot(_ session: MobileSession, photo: MobilePhoto) {
        compareStage = "waitingForPreview"
        compareTask?.cancel()
        compareTask = Task { @MainActor in
            for _ in 0..<1200 {
                if Task.isCancelled { return }
                if session.preview != nil, !session.previewRendering { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard session.preview != nil, !session.previewRendering else {
                compareError = "首次预览未完成"; compareStage = "failed"; return
            }
            compareStage = "waitingForSnapshot"
            guard let url = try? MobileEditorSnapshotStore.url(for: photo) else {
                compareError = "无法得到快照路径"; compareStage = "failed"; return
            }
            for _ in 0..<1200 {
                if Task.isCancelled { return }
                if FileManager.default.fileExists(atPath: url.path) {
                    compareSnapshotReady = true; compareStage = "snapshotReady"; return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            compareError = "预览快照未在预期时间内发布"; compareStage = "failed"
        }
    }

    private func reopenSnapshot(_ session: MobileSession) {
        guard compareSnapshotReady, let photo = session.currentPhoto else { return }
        compareStage = "reopening"
        // The production select() seeds the current edit's snapshot and skips
        // film development; this is the user's fast reopen path.
        session.select(photo.id)
        compareStage = "reopened"
    }

    private func compareSnapshot(_ session: MobileSession) -> String {
        var state: [String: Any] = [
            "stage": compareStage,
            "snapshotReady": compareSnapshotReady,
            "previewReady": session.preview != nil,
            "snapshotPreview": session.preview?.origin == .snapshot,
            "hasOriginal": session.preview?.original != nil,
            "comparing": session.isComparing,
            "showingOriginal": session.isShowingOriginal,
            "rendering": session.previewRendering
        ]
        if let compareError { state["error"] = compareError }
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// DEBUG-only observation of the real session, not a second test model.
    private func lifecycleSnapshot(_ session: MobileSession) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: session.debugPreviewLifecycleSnapshot,options: [.sortedKeys]),
              let json = String(data: data,encoding: .utf8) else { return "{}" }
        return json
    }

    /// DEBUG-only observation of the real session, not a second test model.
    private func geometrySnapshot(_ session: MobileSession) -> String {
        let edit = session.edit
        let state: [String: Any] = [
            "edgeEnabled": edit.edgeEnabled, "cropAspect": edit.cropAspect,
            "post": [edit.cropX,edit.cropY,edit.cropWidth,edit.cropHeight],
            "source": [edit.edgeCropX,edit.edgeCropY,edit.edgeCropWidth,edit.edgeCropHeight],
            "postPose": [edit.rotationDegrees,Double(edit.quarterTurns),edit.flipHorizontal ? 1.0 : 0.0,edit.flipVertical ? 1.0 : 0.0],
            "sourcePose": [edit.edgeRotationDegrees,Double(edit.edgeQuarterTurns),edit.edgeFlipHorizontal ? 1.0 : 0.0,edit.edgeFlipVertical ? 1.0 : 0.0],
            "sourceOrientation": edit.edgeGateOrientation, "canUndo": session.canUndo
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: state,options: [.sortedKeys]),
              let json = String(data: data,encoding: .utf8) else { return "{}" }
        return json
    }
}
#endif
