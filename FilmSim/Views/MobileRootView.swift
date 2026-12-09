import SwiftUI
import UniformTypeIdentifiers
import UIKit

private enum MobileRootSheet: String, Identifiable {
    case importPhotos, photoPicker, systemPhotoPicker, copy, export, about, captureSave
    var id: Self { self }
}

@MainActor
struct MobileRootView: View {
    @Bindable var session: MobileSession
    #if DEBUG
    var captureWorkflow: MobileCameraWorkflowHarness? = nil
    #endif
    @State private var activeSheet: MobileRootSheet?
    @State private var photoPickerLibrary = MobilePhotoPickerLibrary()
    @State private var showsFileImporter = false
    @State private var showsCamera = false
    @State private var capturedPhotoToOpen: UUID?
    @State private var isEditing = false
    @State private var filter: MobileLibraryFilter = .all
    @State private var transferring = false
    @State private var transferProgress = 0.0
    @State private var transferStatus = ""
    @State private var transferGeneration = UUID()
    @State private var importTask: Task<Void, Never>?
    @State private var pendingDeletion: Set<UUID> = []
    @State private var showsDeleteConfirmation = false
    @Environment(\.openURL) private var openURL
    @Environment(\.mobileLibraryLayout) private var libraryLayout

    private var working: Bool { session.busy || transferring }
    private var showsLibraryToolbar: Bool {
        if #available(iOS 27.1, *) {
            return libraryLayout.usesSystemBrowsingToolbar && !session.isSelecting
        }
        return false
    }

    var body: some View {
        ZStack {
            MobileTheme.background.ignoresSafeArea()
            if isEditing, session.currentPhoto != nil {
                PhotoEditorView(session: session, onBack: {
                    isEditing = false
                    session.selection = nil
                    session.releasePreview()
                }, onCopy: { activeSheet = .copy }, onExport: { activeSheet = .export },
                   onCaptureStatus: { activeSheet = .captureSave })
            } else {
                VStack(spacing: 0) {
                    PhotoLibraryView(session: session, filter: $filter, onImport: showImportOptions,
                                     onCapture: openCamera, onOpen: openPhoto, onCopy: prepareLibraryCopy,
                                     onExport: { activeSheet = .export }, onExportOriginal: exportOriginal,
                                     onSettings: showSettings, onDelete: requestDeletion,
                                     showsHeader: !showsLibraryToolbar)
                }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if #available(iOS 27.1, *), showsLibraryToolbar {
                        ToolbarItem(placement: .principal) {
                            FilmSimBrandTitle(fontSize: 24)
                        }
                        DuoLibraryToolbar(onImport: showImportOptions, onCapture: openCamera, onSettings: showSettings)
                    }
                }
                .mobileSystemNavigation(navigationBarVisibility: showsLibraryToolbar ? .automatic : .hidden)
            }
            if working, session.exportPage == nil { progressOverlay }
            if let exportPage = session.exportPage {
                MobileExportPage(session: session, state: exportPage,
                                 onCancel: { session.cancelExport() },
                                 onResume: { session.resumeInterruptedExport() },
                                 onRetry: { longEdge in session.resumeInterruptedExport(longEdge: longEdge) },
                                 onDismiss: { session.dismissExportPage() })
                    .zIndex(2)
            }
        }
        .foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .tint(MobileTheme.accent)
        #if DEBUG
        .task(id: captureWorkflow?.handoffRequestID) {
            guard let workflow = captureWorkflow, let capture = workflow.pendingCapture else { return }
            do { workflow.didAccept(try await completeCameraCapture(capture)) }
            catch { workflow.handoffError = error.localizedDescription }
        }
        #endif
        .sheet(item: $activeSheet, onDismiss: {
            if let id = capturedPhotoToOpen {
                capturedPhotoToOpen = nil
                openPhoto(id)
                session.resumeCaptureSaves()
            }
        }) { sheet in
            switch sheet {
            case .importPhotos:
                MobileImportSheet(choosePhotos: { activeSheet = .photoPicker }, chooseFiles: {
                    activeSheet = nil
                    showsFileImporter = true
                })
            case .photoPicker:
                MobilePhotoPicker(library: photoPickerLibrary, onCancel: { activeSheet = nil },
                                  onSystemPicker: { activeSheet = .systemPhotoPicker }) { identifiers in
                    guard importTask == nil, !working else { return }
                    activeSheet = nil
                    importTask = Task { await importPickedPhotos(identifiers) }
                }
            case .systemPhotoPicker:
                MobileSystemPhotoPicker { providers in
                    activeSheet = nil
                    guard importTask == nil, !working, !providers.isEmpty else { return }
                    importTask = Task { await importSystemPhotos(providers) }
                }
            case .copy:
                CopySettingsSheet(photo: copySourcePhoto) { selection in
                    session.copySettings(selection: selection)
                    activeSheet = nil
                }
            case .export:
                ExportOptionsSheet(count: session.exportSelection.count,
                                   originalLabel: session.exportOriginalLabel,
                                   framedCount: session.exportSelection.filter { $0.edit.isFrameEnabled }.count,
                                   maxPixelCount: session.exportSelection.map {
                                       max(0, $0.width * $0.height)
                                   }.max(),
                                   sourceLongEdge: session.exportSelection.map {
                                       max($0.width, $0.height)
                                   }.max()) { options in
                    activeSheet = nil
                    Task { await session.export(options) }
                } onExportOriginal: {
                    activeSheet = nil
                    exportOriginals(Set(session.exportSelection.map(\.id)))
                }
            case .about:
                aboutView
            case .captureSave:
                MobileCaptureSaveView(session: session)
            }
        }
        .fullScreenCover(isPresented: $showsCamera, onDismiss: {
            guard let id = capturedPhotoToOpen else { return }
            capturedPhotoToOpen = nil
            openPhoto(id)
            session.resumeCaptureSaves()
        }) {
            MobileCameraView(onCancel: { showsCamera = false }, onCapture: { capture in
                _ = try await completeCameraCapture(capture)
            })
            // A full-screen presentation needs its own visible hinge observer;
            // the library's presenter can leave the active view hierarchy.
            .mobileAdaptiveInterfaceOrientation()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.image, .rawImage], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await session.importURLs(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { session.error = error.localizedDescription }
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { session.error != nil && !transferring },
                                                 set: { if !$0 { session.error = nil } })) {
            if !session.libraryReady {
                Button("重试读取照片库") { Task { await session.retryLibraryLoad() } }
            }
            if session.libraryNeedsRebuild {
                Button("重建照片库索引", role: .destructive) { Task { await session.rebuildLibrary() } }
            }
            if session.needsPhotoSettings {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("知道了", role: .cancel) { session.error = nil }
        } message: { Text(session.error ?? "") }
        .alert("删除 \(pendingDeletion.count) 张照片？", isPresented: $showsDeleteConfirmation) {
            Button("删除 \(pendingDeletion.count) 张照片", role: .destructive) {
                let ids = pendingDeletion; pendingDeletion = []
                Task { await session.deletePhotos(ids) }
            }
            .accessibilityIdentifier("library-delete-confirm")
            Button("取消", role: .cancel) { pendingDeletion = [] }
                .accessibilityIdentifier("library-delete-cancel")
        } message: { Text("仅删除 FilmSim 内的照片副本和编辑记录。") }
    }

    private func showImportOptions() {
        activeSheet = .importPhotos
    }

    private func showSettings() {
        activeSheet = .about
    }

    private func requestDeletion(_ ids: Set<UUID>) {
        guard !working else { return }
        pendingDeletion = ids.intersection(Set(session.photos.map(\.id)))
        if !pendingDeletion.isEmpty { showsDeleteConfirmation = true }
    }


    private var copySourcePhoto: MobilePhoto? {
        if session.isSelecting, session.picked.count == 1, let id = session.picked.first {
            return session.photos.first { $0.id == id }
        }
        return session.currentPhoto
    }

    private func openPhoto(_ id: UUID) {
        session.endSelection()
        session.select(id)
        isEditing = true
    }

    /// The long-press menu exports one photo; the sheet exports whatever is
    /// selected. Both copy the stored file rather than rendering it.
    private func exportOriginal(_ id: UUID) {
        exportOriginals([id])
    }

    private func exportOriginals(_ ids: Set<UUID>? = nil) {
        guard !working else { return }
        Task { await session.exportOriginals(ids: ids) }
    }

    private func openCamera() {
        guard !working else { return }
        session.releasePreview()
        showsCamera = true
    }

    private func completeCameraCapture(_ capture: MobileStagedCapture) async throws -> UUID {
        let id = try await session.acceptCapture(capture)
        if showsCamera {
            capturedPhotoToOpen = id
            showsCamera = false
        } else {
            openPhoto(id)
            session.resumeCaptureSaves()
        }
        return id
    }

    private func prepareLibraryCopy() {
        guard session.picked.count == 1 else { return }
        activeSheet = .copy
    }

    /// Import, deletion and library-loading work keep the compact overlay. The
    /// export process owns the full-screen `MobileExportPage` instead.
    private var progressOverlay: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    ProgressView().tint(MobileTheme.accent)
                    Text(session.isDeletingPhotos ? "正在删除照片"
                         : (transferring || session.importProgress != nil ? "正在导入照片" : "正在读取照片库"))
                        .font(.system(size: 17, weight: .medium))
                    Spacer(minLength: 0)
                }
                if !session.isDeletingPhotos {
                    ProgressView(value: transferring ? transferProgress : (session.importProgress ?? 0))
                        .tint(MobileTheme.accent)
                }
                if transferring {
                    Text(transferStatus).font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
                    Button("取消导入") { importTask?.cancel() }
                        .font(.system(size: 12)).foregroundStyle(MobileTheme.accent)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
            }
            .padding(25).frame(maxWidth: 330)
            .background(MobileTheme.surface, in: RoundedRectangle(cornerRadius: 20))
            .padding(24)
        }
    }

    private var aboutView: some View {
        MobileAboutView()
    }

    private func importPickedPhotos(_ identifiers: [String]) async {
        guard !working, !identifiers.isEmpty else { return }
        transferring = true
        transferProgress = 0
        let run = UUID(); transferGeneration = run
        session.error = nil
        defer { transferring = false; importTask = nil }
        let importer = MobilePhotoAssetImporter()
        for (index, identifier) in MobilePhotoPickerOrdering.importOrder(identifiers).enumerated() {
            do {
                try Task.checkCancellation()
                transferStatus = "已导入 \(index) / \(identifiers.count) 张，正在读取原片"
                let file = try await importer.importAsset(identifier: identifier) { progress in
                    Task { @MainActor in
                        guard transferring, transferGeneration == run else { return }
                        transferStatus = "已导入 \(index) / \(identifiers.count) 张，正在下载原片 \(Int(progress*100))%"
                    }
                }
                defer { MobilePhotoAssetImporter.discardTemporaryFile(file) }
                try Task.checkCancellation()
                transferStatus = "已导入 \(index) / \(identifiers.count) 张，正在保存原片"
                await session.importURLs([file])
                if session.error != nil { return }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                session.error = "无法导入第 \(index + 1) 张照片：\(error.localizedDescription)"
                return
            }
            transferProgress = Double(index + 1) / Double(identifiers.count)
        }
    }

    private func importSystemPhotos(_ providers: [NSItemProvider]) async {
        defer { importTask = nil }
        guard !working, !providers.isEmpty else { return }
        transferring = true
        transferProgress = 0
        session.error = nil
        defer { transferring = false }

        var failures: [String] = []
        var imported = 0
        let total = providers.count
        // Newest imports are displayed first, so commit in reverse pick order.
        for (index, provider) in providers.reversed().enumerated() {
            let transfer = UUID()
            transferGeneration = transfer
            let progressLabel = "已导入 \(imported) / \(total) 张"
            do {
                try Task.checkCancellation()
                transferStatus = "\(progressLabel)，正在读取照片"
                let photo = try await MobileSystemPhotoImport.stage(provider) { fraction in
                    Task { @MainActor in
                        guard transferring, transferGeneration == transfer else { return }
                        transferStatus = "\(progressLabel)，正在读取照片 \(Int(fraction * 100))%"
                        transferProgress = max(transferProgress, (Double(index) + fraction * 0.8) / Double(total))
                    }
                }
                defer { photo.discard() }
                try Task.checkCancellation()
                transferGeneration = UUID()
                transferStatus = "\(progressLabel)，正在保存照片"
                // Finish the local commit before reacting to cancellation so
                // copying the original and saving its index stay together.
                await Task { await session.importURLs([photo.url]) }.value
                if let error = session.error {
                    session.error = nil
                    failures.append("第 \(total - index) 张：\(error)")
                } else {
                    imported += 1
                }
            } catch {
                if Task.isCancelled { break }
                failures.append("第 \(total - index) 张：\(error.localizedDescription)")
            }
            transferGeneration = UUID()
            transferProgress = Double(index + 1) / Double(total)
        }
        if !failures.isEmpty {
            let details = failures.prefix(3).joined(separator: "\n")
            session.error = "已导入 \(imported) 张，\(failures.count) 张未完成。\n\(details)"
        }
    }
}
