import Foundation
import Observation
import CoreGraphics
import ImageIO
import Metal

enum MobileCropScope: Equatable, Sendable { case finished, filmGate }

@Observable @MainActor
final class MobileSession {
    var photos: [MobilePhoto] = []
    var selection: UUID?
    var picked: Set<UUID> = []
    var isSelecting = false
    var importProgress: Double?
    var exportProgress: Double?
    var error: String?
    var exportResults: [URL] = []
    private(set) var exportSavedFiles: Set<URL> = []
    private(set) var exportBatch: MobileExportBatchState?
    private(set) var exportPhase = ""
    /// Drives the full-screen export page. Set by both export paths so the
    /// process and its result are presented as one page, not a transient popup.
    private(set) var exportPage: MobileExportPageState?
    private(set) var needsPhotoSettings = false
    var exportStatus = ""
    private var comparing = false
    /// Assigning true loads the fixed source snapshot for the current photo.
    /// Assigning false immediately restores the edited view but deliberately
    /// lets an already requested source finish and cache itself. Actual
    /// invalidation uses the explicit cancel entry points below. Reading it
    /// participates in Observation through `comparing`.
    var isComparing: Bool {
        get { comparing }
        set {
            guard comparing != newValue else { return }
            comparing = newValue
            if newValue {
                startCompareOriginalIfNeeded()
            } else if compareOriginalTask == nil {
                // Releasing compare restores the edited view immediately. An
                // already requested original keeps loading and caches itself;
                // thumbnail work waits until that request clears.
                startThumbnailWork()
            }
        }
    }
    /// Keep showing the developed frame until the source snapshot is ready.
    var isShowingOriginal: Bool { isComparing && preview?.original != nil }
    var preview: MobilePreview?
    var previewRendering = false
    /// A previously completed preview for the open photo, painted until the
    /// live render for the current edit lands. It can transiently show the
    /// last good picture after the edit changes; only a matching identity may
    /// seed new pixels.
    private(set) var previewSnapshot: CGImage?
    /// The photo/edit key the cached snapshot was published for. Display may
    /// keep using a previous snapshot as a transient fallback, but only an
    /// exact match may seed a preview or a thumbnail for the current edit.
    @ObservationIgnored private var previewSnapshotPhotoID: UUID?
    @ObservationIgnored private var previewSnapshotKey: String?
    /// Present the crop editor. The source is rendered once when it opens; the
    /// editor transforms that picture and writes geometry on confirm.
    private(set) var cropEditing = false
    private(set) var cropScope: MobileCropScope = .finished
    private(set) var cropSource: CGImage?
    private(set) var cropSourceError: String?
    @ObservationIgnored private var cropPhotoID: UUID?
    @ObservationIgnored private var cropSourceTask: Task<Void, Never>?
    private(set) var isDeletingPhotos = false
    private(set) var libraryReady = false
    private(set) var isCommittingCapture = false
    private(set) var capturePhotoSaves: [MobileCapturePhotoSave] = []
    private(set) var libraryNeedsRebuild = false
    private(set) var savingCaptureID: UUID?
    private(set) var captureSaveNotice: String?
    private(set) var captureSaveNoticeID: UUID?
    private var thumbnailURLs: [UUID: URL] = [:]
    let catalog = MobileStock.load()
    @ObservationIgnored let renderer = MobileRenderer()
    @ObservationIgnored private let photoLibrary: any MobilePhotoLibrarySaving
    @ObservationIgnored private let persistsEdits: Bool
    @ObservationIgnored private var histories: [UUID: [MobileEdit]] = [:]
    @ObservationIgnored private var clipboard: (edit: MobileEdit, selection: MobileCopySelection)?
    @ObservationIgnored private var gestureStart: (UUID, MobileEdit)?
    /// The order the library showed when a photo was opened; swiping the editor
    /// moves through exactly that list (filtered or not) instead of the whole
    /// album.
    @ObservationIgnored private var openOrder: [UUID] = []
    /// Decoded neighbours for the editor's pager, kept across drags so a
    /// second swipe never pays for another JPEG decode.
    @ObservationIgnored private var neighborImageCache: [UUID: (key: String, image: CGImage)] = [:]
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var compareOriginalTask: Task<Void, Never>?
    @ObservationIgnored private var compareOriginalToken = MobileCancellation()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    /// A scene pause or GPU failure that kept the batch resumable. Nil unless
    /// the export page is offering a resume/retry entry.
    @ObservationIgnored private var pausedExport: MobilePausedExport?
    @ObservationIgnored private var exportPauseRequested = false
    /// The attempt the scene timeline is recorded against. Set while one
    /// renderer attempt is running; updated from the main actor by the scene
    /// modifier, which is why the diagnostics object itself takes a lock.
    @ObservationIgnored private var activeExportDiagnostics: MobileExportDiagnostics?
    @ObservationIgnored private var lastExportSize: MobileExportPixelSize?
    @ObservationIgnored private var exportRetryLongEdge: Int?
    @ObservationIgnored private var exportFallbackUsed = false
    @ObservationIgnored private var captureSaveTask: Task<Void, Never>?
    /// Momentary no-frame comparison: hides the mount and personal signature
    /// while keeping the filmed edge and grading. Never persisted, never an
    /// undo step, and reset when the photo or scene changes. Only the
    /// setPictureFrameBypassed entry point changes it.
    var isPictureFrameBypassed = false
    /// A referenced PNG signature could not be loaded. The editor must show
    /// this instead of silently printing an unsigned photo.
    var frameSignatureUnavailable = false
    /// Short user-facing note from the mount editor (copied text saved behind a
    /// closed frame, unknown preset, ...). Cleared by the panel after showing.
    var frameNotice: String?
    /// Local personal-signature library. Serialized by its actor; the session
    /// only hands decoded images to the renderer.
    @ObservationIgnored let signatureStore = MobileSignatureStore()
    @ObservationIgnored var frameSignatureImageCache: [String: CGImage] = [:]
    /// Deferred signature-asset cleanup runs once per launch after the library
    /// and its undo/copy/export references are known.
    @ObservationIgnored private var signatureCleanupDone = false
    /// Pixel identity of the live preview: resultKey includes the mount, baseKey
    /// is the same edit with the mount removed. Both are unhashed thumbnail keys.
    @ObservationIgnored private var previewResultKey: String?
    @ObservationIgnored private var previewBaseKey: String?
    @ObservationIgnored private var previewToken = MobileCancellation()
    @ObservationIgnored private var exportToken = MobileCancellation()
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailToken: MobileCancellation?
    @ObservationIgnored private var thumbnailRequests: [UUID: MobilePhoto] = [:]
    @ObservationIgnored private var visibleThumbnails: Set<UUID> = []
    @ObservationIgnored private var thumbnailFailures: [UUID: String] = [:]
    @ObservationIgnored private var thumbnailWorkSuspended = false
    @ObservationIgnored private var recheckThumbnailsOnActivation = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var previewEdit: MobileEdit?
    @ObservationIgnored private var previewPhotoID: UUID?
    @ObservationIgnored private var previewPhotoKey: String?
    @ObservationIgnored private var sceneLifecycle = MobileSceneLifecycle()
    #if DEBUG
    private var debugScenePhase = "active"
    private var debugInactiveCount = 0
    private var debugBackgroundCount = 0
    private var debugRenderRequests = 0
    private var debugRenderStarts = 0
    private var debugReleases = 0
    var debugPreviewLifecycleSnapshot: [String: Any] {
        ["phase": debugScenePhase, "inactiveCount": debugInactiveCount,
         "backgroundCount": debugBackgroundCount, "generation": generation,
         "renderRequests": debugRenderRequests, "renderStarts": debugRenderStarts,
         "releases": debugReleases, "textureID": preview.map { String(describing: ObjectIdentifier($0.texture)) } ?? "",
         "rendering": previewRendering, "thumbnailPending": thumbnailRequests.count,
         "thumbnailWorkerActive": thumbnailTask != nil, "thumbnailSuspended": thumbnailWorkSuspended,
         "isComparing": isComparing, "showingOriginal": isShowingOriginal,
         "hasOriginal": preview?.original != nil, "snapshotPreview": preview?.origin == .snapshot]
    }
    /// DEBUG-only identity of the display texture and cached snapshot. Used by
    /// the snapshot/export regression; production observation never needs it.
    var debugPreviewSnapshotState: [String: Any] {
        let photo = currentPhoto
        let currentKey = photo.map { thumbnailKey(for: $0) } ?? ""
        let previewMatches = photo.map { current in
            preview != nil && previewPhotoID == current.id && previewPhotoKey == currentKey &&
                previewEdit == current.edit
        } ?? false
        let snapshotMatches = photo.map { current in
            previewSnapshot != nil && previewSnapshotPhotoID == current.id && previewSnapshotKey == currentKey
        } ?? false
        return ["currentKey": currentKey,
                "previewKey": previewPhotoKey ?? "",
                "previewPhotoID": previewPhotoID?.uuidString ?? "",
                "previewMatchesCurrent": previewMatches,
                "snapshotKey": previewSnapshotKey ?? "",
                "snapshotPhotoID": previewSnapshotPhotoID?.uuidString ?? "",
                "snapshotMatchesCurrent": snapshotMatches,
                "exporting": exportProgress != nil]
    }
    #endif
    /// The edit the on-screen preview was rendered for. The crop UI rotates the
    /// texture by the difference while a gesture runs, so an angle change is
    /// visible immediately and only one render happens when the gesture ends.
    var finishedPreviewReady: Bool {
        guard let photo = currentPhoto, preview != nil,
              previewPhotoID == photo.id, previewPhotoKey == thumbnailKey(for: photo) else { return false }
        return previewEdit == photo.edit
    }
    var busy: Bool { !libraryReady || importProgress != nil || exportProgress != nil || isDeletingPhotos || isCommittingCapture }
    var currentPhoto: MobilePhoto? { photos.first { $0.id == selection } }
    var edit: MobileEdit {
        get { currentPhoto?.edit ?? MobileEdit() }
        set { updateEdit { $0 = newValue } }
    }
    var canUndo: Bool { selection.map { !(histories[$0] ?? []).isEmpty } ?? false }
    var hasClipboard: Bool { clipboard != nil }
    var canPaste: Bool { hasClipboard && (currentPhoto != nil || !picked.isEmpty) }

    init(photoLibrary: any MobilePhotoLibrarySaving = MobilePhotoLibrarySaver(), persistsEdits: Bool = true) {
        self.photoLibrary = photoLibrary
        self.persistsEdits = persistsEdits
        Task { await retryLibraryLoad() }
    }
    func retryLibraryLoad() async {
        guard !libraryReady else { return }
        error = nil
        do {
            let loaded = try await renderer.loadLibrary()
            // Publish the edited thumbnails that survived on disk before the
            // gallery's first frame. Without this the cells fall back to the
            // ungraded import preview and only swap to the developed picture
            // once the lazy worker reaches them.
            thumbnailURLs = await renderer.knownThumbnailURLs(for: loaded)
            neighborImageCache = [:]
            photos = loaded
            libraryReady = true
            libraryNeedsRebuild = false
            queueThumbnailPackages(for: loaded)
            startThumbnailWork()
            await cleanupSignatureAssetsIfSafe()
            do { capturePhotoSaves = try await renderer.capturePhotoSaves() }
            catch { captureSaveNotice = "相册保存状态暂时无法读取：\(error.localizedDescription)" }
        } catch {
            // Never publish an empty, writable snapshot over an unreadable
            // existing library. A retry must succeed before mutations resume.
            libraryNeedsRebuild = error is MobileLibraryIndexError
            self.error = "无法读取照片库：\(error.localizedDescription)"
        }
        resumeCaptureSaves()
    }
    /// Explicit recovery path for a missing/corrupt index with surviving
    /// originals. Only offered after the load reports the rebuildable state.
    func rebuildLibrary() async {
        guard !libraryReady, libraryNeedsRebuild else { return }
        error = nil
        do {
            let rebuilt = try await renderer.rebuildLibrary()
            thumbnailURLs = await renderer.knownThumbnailURLs(for: rebuilt)
            photos = rebuilt
            libraryReady = true
            libraryNeedsRebuild = false
            queueThumbnailPackages(for: rebuilt)
            startThumbnailWork()
            await cleanupSignatureAssetsIfSafe()
            do { capturePhotoSaves = try await renderer.capturePhotoSaves() }
            catch { captureSaveNotice = "相册保存状态暂时无法读取：\(error.localizedDescription)" }
            resumeCaptureSaves()
        } catch {
            self.error = "重建照片库索引失败：\(error.localizedDescription)"
        }
    }
    /// The edit's current geometry as the crop editor's starting state.
    var cropInitialDraft: CropDraft {
        guard let photo = currentPhoto, photo.id == cropPhotoID, let source = cropSource else { return .fullFrame }
        let edit = cropScope == .filmGate ? photo.edit.gateFramingEdit : photo.edit
        let gateAspect = cropGateAspect(turns: edit.quarterTurns)
        var ratio = CropRatio.free
        var custom: Double?
        if let gateAspect {
            ratio = .custom
            custom = gateAspect
        } else if edit.cropAspect == "original" {
            ratio = .original
        } else if let value = MobileGeometry.aspect(edit.cropAspect) {
            if !edit.cropAspect.contains("/"), let match = CropRatio.allCases.first(where: { $0.value == value }) {
                ratio = match
            } else {
                ratio = .custom
                custom = value
            }
        }
        let geometry = CropGeometry(sourceWidth: source.width, sourceHeight: source.height,
                                    turns: edit.quarterTurns, angle: edit.rotationDegrees)
        let plan = MobileGeometry.plan(width: source.width, height: source.height,
            crop: CGRect(x: edit.cropX, y: edit.cropY, width: edit.cropWidth, height: edit.cropHeight),
            aspect: gateAspect ?? MobileGeometry.aspect(edit.cropAspect), rotationDegrees: geometry.angle,
            quarterTurns: geometry.turns, flipHorizontal: edit.flipHorizontal, flipVertical: edit.flipVertical)
        if ratio == .original, abs(plan.cropRect.width - plan.cropRect.height) > 0.000001 {
            // Older records could store a free rectangle under the original label.
            ratio = .free
        }
        return CropDraft(frame: plan.cropRect, ratio: ratio, customRatio: custom,
            angle: geometry.angle, turns: geometry.turns, flipH: edit.flipHorizontal, flipV: edit.flipVertical)
    }

    func cropGateAspect(turns: Int) -> Double? {
        guard cropScope == .filmGate, let source = cropSource, let photo = currentPhoto,
              photo.id == cropPhotoID else { return nil }
        let portrait = turns.isMultiple(of: 2) ? source.height > source.width : source.width > source.height
        return photo.edit.orientedGateAspect(turnedPortrait: portrait)
    }

    func beginCropEditing(scope: MobileCropScope = .finished) {
        guard !busy, !cropEditing, let photo = currentPhoto, scope != .filmGate || photo.edit.edgeEnabled else { return }
        cropEditing = true
        cropScope = scope
        cropPhotoID = photo.id
        endGesture()
        stopCompare()
        pauseThumbnailWork()
        loadCropSource(for: photo)
    }

    func retryCropSource() {
        guard !busy, cropEditing, cropSourceError != nil, let photo = currentPhoto, photo.id == cropPhotoID else { return }
        loadCropSource(for: photo)
    }

    private func loadCropSource(for photo: MobilePhoto) {
        var sourceEdit = photo.edit.withoutOutputGeometry
        if cropScope == .filmGate {
            sourceEdit.edgeEnabled = false
            sourceEdit.dateEnabled = false
        }
        cropSource = nil
        cropSourceError = nil
        cropSourceTask?.cancel()
        let token = MobileCancellation()
        cropSourceTask = Task { [renderer, catalog, sourceEdit] in
            do {
                let image = try await withTaskCancellationHandler {
                    try await renderer.cropSource(photo: photo, edit: sourceEdit, catalog: catalog, token: token)
                } onCancel: { token.cancel() }
                guard !Task.isCancelled, selection == photo.id, cropPhotoID == photo.id else { return }
                cropSourceTask = nil
                cropSource = image
            } catch {
                guard !Task.isCancelled, selection == photo.id, cropPhotoID == photo.id else { return }
                cropSourceTask = nil
                cropSourceError = error.localizedDescription
            }
        }
    }

    @discardableResult func commitCrop(_ draft: CropDraft) -> Bool {
        guard !busy, cropEditing, let photo = currentPhoto, photo.id == cropPhotoID, let source = cropSource,
              cropScope != .filmGate || photo.edit.edgeEnabled else { return false }
        if draft != cropInitialDraft {
            let geometry = CropGeometry(sourceWidth: source.width, sourceHeight: source.height,
                                        turns: draft.turns, angle: draft.angle)
            let crop = geometry.committedCrop(draft)
            updateEdit { edit in
                switch cropScope {
                case .finished:
                    edit.cropAspect = draft.ratio.stored(aspect: draft.customRatio)
                    edit.cropX = crop.minX; edit.cropY = crop.minY
                    edit.cropWidth = crop.width; edit.cropHeight = crop.height
                    edit.rotationDegrees = geometry.angle; edit.quarterTurns = geometry.turns
                    edit.flipHorizontal = draft.flipH; edit.flipVertical = draft.flipV
                case .filmGate:
                    edit.edgeCropX = crop.minX; edit.edgeCropY = crop.minY
                    edit.edgeCropWidth = crop.width; edit.edgeCropHeight = crop.height
                    edit.edgeRotationDegrees = geometry.angle; edit.edgeQuarterTurns = geometry.turns
                    edit.edgeFlipHorizontal = draft.flipH; edit.edgeFlipVertical = draft.flipV
                }
            }
        }
        cancelCropEditing()
        return true
    }

    func cancelCropEditing() {
        guard cropEditing else { return }
        cropSourceTask?.cancel(); cropSourceTask = nil
        cropPhotoID = nil
        cropEditing = false; cropSource = nil; cropSourceError = nil
        startThumbnailWork()
    }

    func select(_ id: UUID) {
        guard !busy, let photo = photos.first(where: { $0.id == id }) else { return }
        cancelCropEditing()
        endGesture(); selection = id; preview = nil; stopCompare()
        isPictureFrameBypassed = false
        previewResultKey = nil; previewBaseKey = nil
        loadPreviewSnapshot(for: photo)
        renderPreview()
    }
    /// Loads the snapshot belonging to exactly this photo's current edit and
    /// remembers that identity. The pixels may stay on screen while the next
    /// render runs, but they can never be accepted as another edit's result.
    private func loadPreviewSnapshot(for photo: MobilePhoto) {
        let timeZone = TimeZone.current
        let key = thumbnailKey(for: photo, timeZone: timeZone)
        // Reopening the same resting edit can reuse the already decoded pixels
        // instead of paying another JPEG decode; the key still proves identity.
        if previewSnapshotPhotoID == photo.id, previewSnapshotKey == key, previewSnapshot != nil { return }
        if let image = MobileEditorSnapshotStore.image(for: photo, timeZone: timeZone) {
            previewSnapshot = image
            previewSnapshotPhotoID = photo.id
            previewSnapshotKey = key
        } else {
            previewSnapshot = nil
            previewSnapshotPhotoID = nil
            previewSnapshotKey = nil
        }
    }
    /// A cached snapshot is an input only when it was published for the
    /// selected photo and for the exact key the preview is being requested for.
    private func matchingPreviewSnapshot(for photo: MobilePhoto, key: String) -> CGImage? {
        guard previewSnapshotPhotoID == photo.id, previewSnapshotKey == key else { return nil }
        return previewSnapshot
    }
    func setOpenOrder(_ ids: [UUID]) { openOrder = ids }

    /// Ordinary release restores the edited view while the source snapshot loads.
    func setComparing(_ comparing: Bool) { isComparing = comparing }

    /// Editor dismissal must cancel compare work even when the finger already
    /// released and the request was allowed to keep running.
    func endCompare() {
        comparing = false
        cancelCompareOriginal()
        startThumbnailWork()
    }

    private func stopCompare() {
        comparing = false
        cancelCompareOriginal()
    }

    private func cancelCompareOriginal() {
        compareOriginalTask?.cancel()
        compareOriginalTask = nil
        compareOriginalToken.cancel()
    }

    /// Bind the loaded source to the displayed frame and selection.
    private func startCompareOriginalIfNeeded() {
        guard !busy, sceneLifecycle.phase == .active, isComparing,
              let live = preview, live.original == nil,
              let photo = currentPhoto, previewPhotoID == photo.id,
              previewEdit == photo.edit, let key = previewPhotoKey,
              key == thumbnailKey(for: photo) else { return }
        guard compareOriginalTask == nil else { return }
        cancelCompareOriginal()
        let token = MobileCancellation()
        compareOriginalToken = token
        let requestedGeneration = generation
        let photoID = photo.id
        let edit = photo.edit
        let textureID = ObjectIdentifier(live.texture)
        // A thumbnail render would otherwise occupy the serial renderer before
        // the compare original. Resuming happens on release.
        pauseThumbnailWork()
        compareOriginalTask = Task { [renderer] in
            defer {
                if compareOriginalToken === token {
                    compareOriginalTask = nil
                    compareOriginalToken = MobileCancellation()
                }
                if !isComparing { startThumbnailWork() }
            }
            do {
                let original = try await withTaskCancellationHandler {
                    try await renderer.originalPreview(photo: photo, token: token)
                } onCancel: { token.cancel() }
                guard !Task.isCancelled, generation == requestedGeneration,
                      selection == photoID,
                      let displayed = preview,
                      displayed.original == nil,
                      ObjectIdentifier(displayed.texture) == textureID,
                      previewPhotoID == photoID, previewPhotoKey == key, previewEdit == edit,
                      let newest = currentPhoto, newest.id == photoID,
                      thumbnailKey(for: newest) == key else { return }
                preview = MobilePreview(texture: displayed.texture, baseTexture: displayed.baseTexture,
                    original: original,
                    sourceWidth: displayed.sourceWidth, sourceHeight: displayed.sourceHeight,
                    origin: displayed.origin,
                    signatureUnavailable: displayed.signatureUnavailable)
            } catch is CancellationError {
                // Releasing compare or changing the frame keeps the edited
                // display; no partial source is ever published.
            } catch {
                // The edited frame is still valid. A later hold retries.
            }
        }
    }

    /// Whether a neighbouring photo exists in the order the library showed.
    func canOpenAdjacent(_ offset: Int) -> Bool {
        guard let id = selection else { return false }
        let order = openOrder.isEmpty ? photos.map(\.id) : openOrder
        guard let index = order.firstIndex(of: id) else { return false }
        return order.indices.contains(index + offset) && order[index + offset] != id
    }

    /// The neighbour's last picture, for the pager's follow effect: the saved
    /// editor snapshot when it has one, otherwise its gallery thumbnail.
    func neighborImage(_ offset: Int) -> CGImage? {
        guard let id = selection else { return nil }
        let order = openOrder.isEmpty ? photos.map(\.id) : openOrder
        guard let index = order.firstIndex(of: id), order.indices.contains(index + offset),
              let photo = photos.first(where: { $0.id == order[index + offset] }) else { return nil }
        let timeZone = TimeZone.current
        let key = thumbnailKey(for: photo, timeZone: timeZone)
        if let cached = neighborImageCache[photo.id], cached.key == key { return cached.image }
        if let image = MobileEditorSnapshotStore.image(for: photo, timeZone: timeZone) {
            neighborImageCache[photo.id] = (key, image)
            return image
        }
        guard let source = CGImageSourceCreateWithURL(thumbnailURL(for: photo) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Left/right editor swipe. The library's visible order is kept so a
    /// favourite or RAW filter is respected while browsing.
    func openAdjacent(_ offset: Int) {
        guard !busy, !isSelecting, !isDeletingPhotos, !isComparing,
              offset != 0, let id = selection else { return }
        let order = openOrder.isEmpty ? photos.map(\.id) : openOrder
        guard let index = order.firstIndex(of: id) else { return }
        let target = index + offset
        guard order.indices.contains(target) else { return }
        let next = order[target]
        guard photos.contains(where: { $0.id == next }), next != id else { return }
        select(next)
    }
    func togglePick(_ id: UUID) { if !picked.insert(id).inserted { picked.remove(id) } }
    func selectAll() { picked = Set(photos.map(\.id)) }
    func beginSelection() { isSelecting = true; picked = [] }
    func endSelection() { isSelecting = false; picked = [] }
    func toggleFavorite(_ id: UUID) {
        guard !busy, let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i].isFavorite.toggle(); persist()
    }
    func thumbnailKey(for photo: MobilePhoto, timeZone: TimeZone = .current) -> String {
        (try? MobileThumbnailStore.key(for: photo, timeZone: timeZone)) ?? photo.id.uuidString
    }
    /// Pixel identity of the developed photo with the mount removed. Mount and
    /// personal-signature changes deliberately leave it untouched, so a frame
    /// change can reuse the developed pixels instead of developing again.
    private func frameBaseKey(for photo: MobilePhoto, timeZone: TimeZone) -> String {
        var copy = photo
        copy.edit.pictureFrame = nil
        return (try? MobileThumbnailStore.key(for: copy, timeZone: timeZone)) ?? photo.id.uuidString
    }

    /// Pixel identity of the finished display. An unknown preset identity is
    /// never substituted: the base pixels are shown and the editor explains
    /// that this build cannot draw the stored frame.
    private func frameResultKey(for photo: MobilePhoto, timeZone: TimeZone) -> String {
        let base = frameBaseKey(for: photo, timeZone: timeZone)
        guard !isPictureFrameBypassed, photo.edit.pictureFrame?.enabled == true,
              MobileFramePlanBuilder.isKnownPreset(photo.edit.pictureFrame) else { return base }
        return thumbnailKey(for: photo, timeZone: timeZone)
    }

    func thumbnailURL(for photo: MobilePhoto) -> URL {
        let expected = try? MobileThumbnailStore.url(for: photo)
        if let expected, thumbnailURLs[photo.id] == expected,
           FileManager.default.fileExists(atPath: expected.path) {
            return expected
        }
        // A new revision (an edit, or a date stamp's time-zone change) is still
        // being produced. Keep the last developed picture for this photo
        // instead of dropping back to the ungraded import preview for it.
        if let previous = thumbnailURLs[photo.id],
           FileManager.default.fileExists(atPath: previous.path) {
            return previous
        }
        return photo.thumbnailURL
    }
    private func queueThumbnailPackages(for photos: [MobilePhoto]) {
        for photo in photos { thumbnailRequests[photo.id] = photo }
    }

    /// Visible cells move ahead of the launch audit, which also checks photos
    /// outside the visible grid. Both share the same cancellable worker.
    func prepareThumbnail(id: UUID) async {
        guard libraryReady, let photo = photos.first(where: { $0.id == id }),
              let current = try? MobileThumbnailStore.url(for: photo) else { return }
        visibleThumbnails.insert(id)
        if thumbnailURLs[id] != current || !FileManager.default.fileExists(atPath: current.path) {
            thumbnailRequests[id] = photo
        }
        thumbnailWorkSuspended = false
        startThumbnailWork()
        await thumbnailTask?.value
    }
    func cancelThumbnailRequest(id: UUID) {
        visibleThumbnails.remove(id)
    }
    private func invalidateThumbnailContext() {
        let stale = photos.compactMap { photo -> UUID? in
            guard let cached = thumbnailURLs[photo.id] else { return nil }
            let expected = try? MobileThumbnailStore.url(for: photo)
            return cached != expected || !FileManager.default.fileExists(atPath: cached.path) ? photo.id : nil
        }
        for id in stale { thumbnailURLs.removeValue(forKey: id) }
    }
    func timeZoneChanged() {
        invalidateThumbnailContext()
        queueThumbnailPackages(for: photos.filter { $0.edit.dateEnabled })
        if sceneLifecycle.phase == .active { renderPreview() }
    }
    private func pauseThumbnailWork() {
        thumbnailToken?.cancel(); thumbnailTask?.cancel()
    }
    private func startThumbnailWork() {
        guard thumbnailTask == nil, !thumbnailRequests.isEmpty, !busy, !cropEditing, !thumbnailWorkSuspended,
              !previewRendering, !isComparing, compareOriginalTask == nil,
              gestureStart == nil, sceneLifecycle.phase == .active else { return }
        thumbnailTask = Task(priority: .utility) { [self] in
            defer {
                thumbnailTask = nil; thumbnailToken = nil
                if thumbnailRequests.isEmpty, !thumbnailFailures.isEmpty, error == nil {
                    let sample = thumbnailFailures.values.sorted().prefix(3).joined(separator: "\n")
                    error = "有 \(thumbnailFailures.count) 张照片未通过缓存完整性检查。\n\(sample)"
                    thumbnailFailures.removeAll()
                }
                startThumbnailWork()
            }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            while !Task.isCancelled, !busy, !cropEditing, !previewRendering, !thumbnailWorkSuspended,
                  !isComparing, compareOriginalTask == nil,
                  gestureStart == nil, sceneLifecycle.phase == .active,
                  let photo = nextThumbnailRequest() {
                let timeZone = TimeZone.current
                let key = thumbnailKey(for: photo, timeZone: timeZone)
                let token = MobileCancellation()
                thumbnailToken = token
                let reusable = !isPictureFrameBypassed && previewPhotoID == photo.id
                    && previewPhotoKey == key && previewEdit == photo.edit
                    && previewResultKey == frameResultKey(for: photo, timeZone: timeZone) ? preview : nil
                do {
                    let result = try await withTaskCancellationHandler {
                        try await self.renderer.prepareThumbnailPackage(photo: photo, catalog: self.catalog,
                                                                        preview: reusable, timeZone: timeZone, token: token)
                    } onCancel: { token.cancel() }
                    guard !Task.isCancelled else { return }
                    finishThumbnailRequest(photo, key: key, gallery: result.gallery, failures: result.failures)
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled else { return }
                    finishThumbnailRequest(photo, key: key, gallery: nil, failures: [error.localizedDescription])
                }
                thumbnailToken = nil
            }
        }
    }

    private func nextThumbnailRequest() -> MobilePhoto? {
        if let selection, let selected = thumbnailRequests[selection] { return selected }
        for id in visibleThumbnails {
            if let visible = thumbnailRequests[id] { return visible }
        }
        return thumbnailRequests.values.first
    }

    private func finishThumbnailRequest(_ photo: MobilePhoto, key: String, gallery: URL?, failures: [String]) {
        guard let current = thumbnailRequests[photo.id], thumbnailKey(for: current) == key else { return }
        thumbnailRequests.removeValue(forKey: photo.id)
        if let gallery { thumbnailURLs[photo.id] = gallery }
        thumbnailFailures[photo.id] = failures.isEmpty ? nil : "\(photo.filename)：\(failures.joined(separator: "；"))"
    }

    func importURLs(_ urls: [URL]) async {
        guard !busy, !urls.isEmpty else { return }
        pauseThumbnailWork()
        saveTask?.cancel()
        importProgress = 0
        var failures: [String] = []
        for (i, url) in urls.enumerated() {
            do {
                let photo = try await renderer.importFile(url)
                photos.append(photo)
                thumbnailRequests[photo.id] = photo
            }
            catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            importProgress = Double(i+1)/Double(urls.count)
        }
        do { try await renderer.persist(photos) }
        catch { failures.append("照片库保存失败：\(error.localizedDescription)") }
        importProgress = nil
        startThumbnailWork()
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }
    /// Only a durable record can be handed to the editor. The camera retains
    /// its staged original if this fails, so retry never needs another exposure.
    func acceptCapture(_ capture: MobileStagedCapture) async throws -> UUID {
        guard !busy else { throw MobileFailure.message("正在处理照片，请稍后保存拍摄原片。") }
        pauseThumbnailWork()
        endGesture()
        isCommittingCapture = true
        defer { isCommittingCapture = false; startThumbnailWork() }
        let pending = saveTask
        pending?.cancel(); saveTask = nil
        await pending?.value
        let photo = try await renderer.commitCapture(capture, photos: photos)
        if !photos.contains(where: { $0.id == photo.id }) { photos.append(photo) }
        thumbnailRequests[photo.id] = photo
        // A failure to refresh an optional Photos receipt cannot turn a
        // completed local commit into a failed capture or require a retake.
        do { capturePhotoSaves = try await renderer.capturePhotoSaves() }
        catch {
            captureSaveNoticeID = photo.id
            captureSaveNotice = "原片已保存到 FilmSim；相册保存状态暂时无法读取。"
        }
        return photo.id
    }

    func capturePhotoSave(for id: UUID) -> MobileCapturePhotoSave? {
        capturePhotoSaves.first { $0.id == id }
    }

    func resumeCaptureSaves() {
        guard libraryReady, captureSaveTask == nil, !isDeletingPhotos,
              sceneLifecycle.phase == .active else { return }
        captureSaveTask = Task { [self] in
            defer { captureSaveTask = nil; savingCaptureID = nil }
            do {
                var attempted: Set<UUID> = []
                while sceneLifecycle.phase == .active, !isDeletingPhotos {
                    capturePhotoSaves = try await renderer.capturePhotoSaves()
                    guard let job = capturePhotoSaves.first(where: { receipt in
                        receipt.status == .pending && !attempted.contains(receipt.id) &&
                        photos.contains(where: { $0.id == receipt.id })
                    }) else { break }
                    attempted.insert(job.id)
                    await saveCapturedOriginal(job.id, allowUnknownRetry: false)
                }
            } catch { captureSaveNotice = "原片已保存到 FilmSim；无法读取相册保存任务：\(error.localizedDescription)" }
        }
    }

    func retryCapturedOriginal(_ id: UUID, allowUnknownRetry: Bool = false) {
        guard libraryReady, !busy, captureSaveTask == nil,
              photos.contains(where: { $0.id == id }),
              let receipt = capturePhotoSave(for: id),
              receipt.status == .failed || receipt.status == .pending || receipt.status == .notRequested ||
                (receipt.status == .unknown && allowUnknownRetry) else { return }
        captureSaveTask = Task { [self] in
            await saveCapturedOriginal(id, allowUnknownRetry: allowUnknownRetry)
            captureSaveTask = nil; savingCaptureID = nil
        }
    }

    private func saveCapturedOriginal(_ id: UUID, allowUnknownRetry: Bool) async {
        savingCaptureID = id
        captureSaveNoticeID = id
        captureSaveNotice = nil
        let wasUnknown = capturePhotoSave(for: id)?.status == .unknown
        do {
            // Permissions are independent of local capture and rendering. Ask
            // before marking the durable record as a submitted Photos request.
            try await photoLibrary.authorize()
            let file = try await renderer.beginCapturePhotoSave(id, allowUnknownRetry: allowUnknownRetry)
            let receipt = try await photoLibrary.save(file)
            do { try await renderer.finishCapturePhotoSave(id, receipt: receipt) }
            catch {
                // The native save succeeded. Keep the journal submitting (and
                // thus unknown after restart), never retry a known saved file.
                captureSaveNotice = "原片已保存到系统相册，但保存回执写入失败；请勿重复另存。"
                try? await renderer.markCapturePhotoSaveUnknown(id)
            }
        } catch {
            // A returned native failure is definitive. A thrown journal error
            // before submission also cannot have created a Photos asset.
            do {
                if wasUnknown { try await renderer.markCapturePhotoSaveUnknown(id) }
                else { try await renderer.failCapturePhotoSave(id, message: error.localizedDescription) }
            }
            catch { captureSaveNotice = "原片已保存到 FilmSim；保存状态更新失败。" }
            if captureSaveNotice == nil {
                captureSaveNotice = wasUnknown
                    ? "本次另存未完成，此前系统相册保存结果仍未知：\(error.localizedDescription)"
                    : "原片已保存到 FilmSim，未保存到系统相册：\(error.localizedDescription)"
            }
        }
        do { capturePhotoSaves = try await renderer.capturePhotoSaves() }
        catch { if captureSaveNotice == nil { captureSaveNotice = "原片已保存到 FilmSim；相册保存状态暂时无法读取。" } }
        savingCaptureID = nil
    }
    func beginGesture() {
        guard gestureStart == nil, let currentPhoto else { return }
        gestureStart = (currentPhoto.id, currentPhoto.edit)
    }
    func endGesture() {
        guard let (id, before) = gestureStart else { return }
        gestureStart = nil
        if let after = photos.first(where: { $0.id == id })?.edit, after != before { remember(id, before) }
        persist()
        startThumbnailWork()
    }
    private func remember(_ id: UUID, _ edit: MobileEdit) {
        histories[id, default: []].append(edit)
        if histories[id]!.count > 30 { histories[id]!.removeFirst() }
    }
    func updateEdit(_ change: (inout MobileEdit) -> Void) {
        guard !busy, let index = photos.firstIndex(where: { $0.id == selection }) else { return }
        let before = photos[index].edit
        var after = before; change(&after)
        if after.filmStock != before.filmStock, let stock = catalog.first(where: { $0.id == after.filmStock }), let paper = stock.targetPrint {
            after.printStock = paper
        }
        if let film = catalog.first(where: { $0.id == after.filmStock }),
           let paper = catalog.first(where: { $0.id == after.printStock }), film.isMonochrome != paper.isMonochrome {
            after.printStock = film.targetPrint ?? before.printStock
        }
        guard after != before else { return }
        if gestureStart == nil { remember(photos[index].id, before) }
        photos[index].edit = after
        thumbnailRequests[photos[index].id] = photos[index]
        renderPreview()
        persist()
    }
    func undo() {
        endGesture()
        guard !busy, let id = selection, let i = photos.firstIndex(where: { $0.id == id }), let previous = histories[id]?.popLast() else { return }
        photos[i].edit = previous
        thumbnailRequests[id] = photos[i]
        renderPreview(); persist()
    }
    func resetCurrentEdit() { updateEdit { $0 = MobileEdit() } }
    func setFilmEdgeEnabled(_ enabled: Bool) {
        guard let photo = currentPhoto else { return }
        updateEdit { edit in
            if enabled {
                edit = MobileGeometry.enablingFilmEdge(edit: edit, sourceWidth: photo.width, sourceHeight: photo.height)
            } else { edit.edgeEnabled = false }
        }
    }
    func copySettings(selection: MobileCopySelection) {
        let source = isSelecting && picked.count == 1 ? photos.first { picked.contains($0.id) } : currentPhoto
        guard let source else { return }; clipboard = (source.edit, selection)
    }
    func copySettings(groups: Set<EditGroup>) {
        copySettings(selection: MobileCopySelection(groups: groups))
    }
    func pasteSettings() {
        guard !busy, let clipboard else { return }
        endGesture()
        let ids = isSelecting ? picked : Set(selection.map { [$0] } ?? [])
        var savedBehindClosedFrame = false
        for i in photos.indices where ids.contains(photos[i].id) {
            let before = photos[i].edit
            var after = before
            after.paste(clipboard.edit, selection: clipboard.selection)
            if let film = catalog.first(where: { $0.id == after.filmStock }),
               let paper = catalog.first(where: { $0.id == after.printStock }), film.isMonochrome != paper.isMonochrome {
                after.printStock = film.targetPrint ?? after.printStock
            }
            if after != before {
                remember(photos[i].id, before)
                photos[i].edit = after
                thumbnailRequests[photos[i].id] = photos[i]
                let pastedMountContent = clipboard.selection.frameText || clipboard.selection.signature
                if pastedMountContent, after.pictureFrame?.enabled != true { savedBehindClosedFrame = true }
            }
        }
        if savedBehindClosedFrame { frameNotice = "已保存，开启画框后可见" }
        renderPreview(); persist()
    }
    private func persist() {
        guard persistsEdits, libraryReady, !isDeletingPhotos, !isCommittingCapture else { return }
        saveTask?.cancel()
        let snapshot = photos
        saveTask = Task {
            do { try await Task.sleep(for: .milliseconds(250)); try await renderer.persist(snapshot) }
            catch is CancellationError { }
            catch { self.error = "照片库保存失败：\(error.localizedDescription)" }
        }
    }
    func deletePhotos(_ requestedIDs: Set<UUID>) async {
        guard !busy else { return }
        let ids = requestedIDs.intersection(Set(photos.map(\.id)))
        guard !ids.isEmpty else { return }
        endGesture()
        isDeletingPhotos = true
        pauseThumbnailWork()
        defer {
            isDeletingPhotos = false
            startThumbnailWork()
            if sceneLifecycle.phase == .active, let photo = currentPhoto,
               FileManager.default.fileExists(atPath: photo.sourceURL.path) {
                renderPreview()
            }
        }
        let pendingSave = saveTask
        pendingSave?.cancel(); saveTask = nil
        await pendingSave?.value
        // A submitted PhotoKit request owns a read lease on its source file.
        // Editing can continue during that request; deletion waits for it.
        await captureSaveTask?.value
        // Stop stale preview callbacks and await the same actor before moving
        // source files. A completed frame of an unaffected photo can remain.
        let deletesCurrent = selection.map { ids.contains($0) } ?? false
        // Keep the display until commit; a rolled-back delete must not blank
        // the editor. These textures do not retain the source file handles.
        releasePreview(keepingDisplay: true)
        await renderer.releaseIdleResources()
        do {
            let remaining = try await renderer.deletePhotos(photos, ids: ids)
            // The on-disk metadata commit is authoritative even if the caller
            // was cancelled after it completed. Never resurrect a saved delete.
            photos = remaining
            for id in ids {
                thumbnailRequests.removeValue(forKey: id)
                thumbnailURLs.removeValue(forKey: id)
                visibleThumbnails.remove(id)
                thumbnailFailures.removeValue(forKey: id)
                neighborImageCache.removeValue(forKey: id)
            }
            picked.subtract(ids)
            for id in ids { histories.removeValue(forKey: id) }
            if deletesCurrent {
                selection = nil; preview = nil; previewEdit = nil; previewPhotoID = nil
                stopCompare()
            }
            if photos.isEmpty { endSelection() }
        } catch {
            self.error = "删除照片失败：\(error.localizedDescription)"
        }
    }
    func renderPreview() {
        thumbnailWorkSuspended = false
        #if DEBUG
        debugRenderRequests += 1
        #endif
        previewTask?.cancel(); previewToken.cancel()
        pauseThumbnailWork()
        // A new request invalidates any compare source that was decoded for the
        // previous frame. The snapshot-seeding path below is unchanged.
        cancelCompareOriginal()
        generation += 1
        guard !busy, let photo = currentPhoto else { previewRendering = false; startThumbnailWork(); return }
        let displayedEdit = photo.edit
        // A momentary no-frame comparison develops and paints exactly as if the
        // photo had no mount at all; nothing is written to the edit.
        let renderEdit = isPictureFrameBypassed ? displayedEdit.withoutPictureFrame : displayedEdit
        let timeZone = TimeZone.current
        let baseKey = frameBaseKey(for: photo, timeZone: timeZone)
        let resultKey = frameResultKey(for: photo, timeZone: timeZone)
        if preview != nil, previewPhotoID == photo.id, previewResultKey == resultKey {
            previewRendering = false
            if isComparing { startCompareOriginalIfNeeded() } else { startThumbnailWork() }
            return
        }
        let currentGeneration = generation, token = MobileCancellation()
        previewToken = token; previewRendering = true
        // A mount-only change repaints from the developed base preview. The
        // base identity covers every non-mount edit, so the physical develop is
        // skipped and nothing but decoration can differ.
        let reusableBase: MTLTexture? = {
            guard let preview, previewPhotoID == photo.id, previewBaseKey == baseKey,
                  previewEdit?.withoutPictureFrame == displayedEdit.withoutPictureFrame else { return nil }
            return preview.baseTexture
        }()
        // Seed only from a snapshot carrying this photo and this exact result
        // key. An older snapshot may remain visible as the transient last good
        // picture, but stamping it as the current edit would let export expose
        // stale pixels and let a thumbnail job publish them.
        let snapshot = matchingPreviewSnapshot(for: photo, key: resultKey)
        previewTask = Task {
            do {
                if let base = reusableBase, let previous = preview {
                    let repainted = try await withTaskCancellationHandler {
                        try await renderer.framePreview(baseTexture: base, edit: renderEdit,
                                                        defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt),
                                                        token: token)
                    } onCancel: { token.cancel() }
                    guard !Task.isCancelled, generation == currentGeneration, selection == photo.id else { return }
                    guard let current = currentPhoto,
                          frameResultKey(for: current, timeZone: timeZone) == resultKey else { renderPreview(); return }
                    preview = MobilePreview(texture: repainted.texture, baseTexture: base,
                                            original: previous.original,
                                            sourceWidth: previous.sourceWidth,
                                            sourceHeight: previous.sourceHeight,
                                            signatureUnavailable: repainted.signatureUnavailable)
                    frameSignatureUnavailable = repainted.signatureUnavailable
                    previewEdit = displayedEdit; previewPhotoID = photo.id
                    previewPhotoKey = thumbnailKey(for: photo, timeZone: timeZone)
                    previewResultKey = resultKey; previewBaseKey = baseKey
                    previewRendering = false
                    thumbnailRequests[photo.id] = current
                    startCompareOriginalIfNeeded()
                    startThumbnailWork()
                    return
                }
                // A cold start displays the finished snapshot immediately, but
                // holds the developed base too when it is available: the
                // histogram needs it, and a frame change can repaint from it.
                if preview == nil, let snapshot,
                   let seeded = await renderer.preview(fromSnapshot: snapshot, photo: photo) {
                    guard !Task.isCancelled, generation == currentGeneration, selection == photo.id else { return }
                    guard let current = currentPhoto,
                          frameResultKey(for: current, timeZone: timeZone) == resultKey else { renderPreview(); return }
                    var baseTexture: MTLTexture?
                    if resultKey == baseKey {
                        // An un-mounted .edited snapshot is itself the base.
                        baseTexture = seeded.texture
                    } else if let baseImage = MobileEditorSnapshotStore.image(
                        for: photo, kind: .frameBase, timeZone: timeZone) {
                        baseTexture = await renderer.cachedBaseTexture(from: baseImage)
                    }
                    preview = MobilePreview(texture: seeded.texture, baseTexture: baseTexture,
                                            original: nil, sourceWidth: seeded.sourceWidth,
                                            sourceHeight: seeded.sourceHeight, origin: .snapshot)
                    previewEdit = displayedEdit; previewPhotoID = photo.id
                    previewPhotoKey = thumbnailKey(for: photo, timeZone: timeZone)
                    previewResultKey = resultKey
                    previewBaseKey = baseTexture == nil ? nil : baseKey
                    previewRendering = false
                    startCompareOriginalIfNeeded()
                    startThumbnailWork()
                    return
                }
                // No base in memory and no finished snapshot: the developed
                // base cached for a mounted photo is the next cheapest input.
                if reusableBase == nil,
                   let baseImage = MobileEditorSnapshotStore.image(
                    for: photo, kind: .frameBase, timeZone: timeZone),
                   let seededBase = await renderer.preview(fromBaseSnapshot: baseImage, photo: photo) {
                    let baseTexture = seededBase.texture
                    let display: MobilePreview
                    if resultKey != baseKey {
                        let repainted = try await withTaskCancellationHandler {
                            try await renderer.framePreview(baseTexture: baseTexture, edit: renderEdit,
                                                            defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt),
                                                            token: token)
                        } onCancel: { token.cancel() }
                        display = MobilePreview(texture: repainted.texture, baseTexture: baseTexture,
                                                original: nil, sourceWidth: seededBase.sourceWidth,
                                                sourceHeight: seededBase.sourceHeight,
                                                signatureUnavailable: repainted.signatureUnavailable)
                    } else {
                        display = seededBase
                    }
                    guard !Task.isCancelled, generation == currentGeneration, selection == photo.id else { return }
                    guard let current = currentPhoto,
                          frameResultKey(for: current, timeZone: timeZone) == resultKey else { renderPreview(); return }
                    preview = MobilePreview(texture: display.texture, baseTexture: baseTexture,
                                            original: preview?.original, sourceWidth: display.sourceWidth,
                                            sourceHeight: display.sourceHeight, origin: .snapshot,
                                            signatureUnavailable: display.signatureUnavailable)
                    frameSignatureUnavailable = display.signatureUnavailable
                    previewEdit = displayedEdit; previewPhotoID = photo.id
                    previewPhotoKey = thumbnailKey(for: photo, timeZone: timeZone)
                    previewResultKey = resultKey; previewBaseKey = baseKey
                    previewRendering = false
                    thumbnailRequests[photo.id] = current
                    startCompareOriginalIfNeeded()
                    startThumbnailWork()
                    return
                }
                try await Task.sleep(for: .milliseconds(90))
                #if DEBUG
                debugRenderStarts += 1
                #endif
                let result = try await withTaskCancellationHandler {
                    try await renderer.preview(photo: photo, edit: renderEdit, catalog: catalog, token: token, timeZone: timeZone)
                } onCancel: { token.cancel() }
                guard !Task.isCancelled, generation == currentGeneration, selection == photo.id else { return }
                guard let current = currentPhoto,
                      frameResultKey(for: current, timeZone: timeZone) == resultKey else { renderPreview(); return }
                let original = previewPhotoID == photo.id ? preview?.original : nil
                preview = MobilePreview(texture: result.texture, baseTexture: result.baseTexture,
                                        original: original,
                                        sourceWidth: result.sourceWidth, sourceHeight: result.sourceHeight,
                                        signatureUnavailable: result.signatureUnavailable)
                frameSignatureUnavailable = result.signatureUnavailable
                previewEdit = displayedEdit; previewPhotoID = photo.id; previewRendering = false
                previewPhotoKey = thumbnailKey(for: photo, timeZone: timeZone)
                previewResultKey = resultKey; previewBaseKey = baseKey
                thumbnailRequests[photo.id] = current
                startCompareOriginalIfNeeded()
                startThumbnailWork()
            } catch is CancellationError {
                if generation == currentGeneration { previewRendering = false }
            } catch {
                guard generation == currentGeneration else { return }
                self.error = error.localizedDescription; previewRendering = false
                startThumbnailWork()
            }
        }
    }
    /// The photos the export sheet and both export paths act on: the picked
    /// selection, or the open photo.
    var exportSelection: [MobilePhoto] {
        let ids = isSelecting ? picked : Set(selection.map { [$0] } ?? [])
        return photos.filter { ids.contains($0.id) }
    }
    /// Formats are named, not assumed: an original export keeps whatever the
    /// camera or importer stored rather than the sheet's render format.
    var exportOriginalLabel: String {
        let files = exportSelection
        guard !files.isEmpty else { return "" }
        let formats = Set(files.map { ($0.filename as NSString).pathExtension.uppercased() })
            .filter { !$0.isEmpty }.sorted()
        let list = formats.joined(separator: " / ")
        if files.count == 1 { return list.isEmpty ? "原片" : "\(list) 原片" }
        return list.isEmpty ? "\(files.count) 个原片" : "\(files.count) 个原片（\(list)）"
    }
    func export(_ options: MobileExportOptions) async {
        // A paused export owns the page and the batch. Starting a second one
        // would overwrite the run it is meant to resume.
        guard !busy, pausedExport == nil else { return }
        endGesture()
        let snapshots = exportSelection
        guard !snapshots.isEmpty else { return }
        // Return to the developed preview and release compare work before export.
        stopCompare()
        pauseThumbnailWork()
        // Keep the last displayed preview independent of the export. The
        // renderer still releases its engine scratch; the retained texture is
        // the same bounded (long edge <= 1536) display frame, so a completed
        // edit stays visible and a pending one is rendered after the export.
        previewTask?.cancel(); previewToken.cancel()
        let token = MobileCancellation(); exportToken = token
        exportProgress = 0; exportResults = []; exportSavedFiles = []
        exportBatch = MobileExportBatchState(totalCount: snapshots.count)
        exportPhase = "正在请求相册权限"
        exportStatus = "共 \(snapshots.count) 张照片"
        exportPage = .exporting(isOriginal: false)
        error = nil; needsPhotoSettings = false
        exportPauseRequested = false
        exportRetryLongEdge = nil; lastExportSize = nil; exportFallbackUsed = false
        let runID = exportBatch!.runID
        exportTask = Task { [self] in
            var folder: URL?
            do {
                try token.check()
                // The folder comes before the permission prompt: a scene pause
                // while that prompt is up must have somewhere to resume into,
                // and an empty folder is cheaper than a state that cannot be
                // continued. A denied permission is still reported as its own
                // error before any render starts.
                try MobileLibrary.prepare()
                let runFolder = MobileLibrary.folder.appendingPathComponent("Exports/\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true)
                folder = runFolder
                // Ask before rendering: a denied add-only permission must not
                // spend minutes producing files the requested destination rejects.
                try await photoLibrary.authorize()
                try token.check()
                let fallbacks = try await runExportItems(snapshots: snapshots, options: options,
                    folder: runFolder, files: [:], startIndex: 0, runID: runID, batchToken: token)
                if fallbacks > 0 { exportFallbackUsed = true }
                exportPhase = "已完成"
                exportStatus = completedExportStatus(fallbackCount: fallbacks)
            } catch is CancellationError {
                if exportPauseRequested {
                    // A pause that landed inside the album handoff but before
                    // PhotoKit accepted it leaves an uncommitted item; return
                    // it to the resumable state instead of reporting a
                    // cancelled page for a batch that never failed.
                    makeBatchResumableAfterPause()
                }
                if exportPauseRequested, let folder, exportBatch?.canResume == true {
                    publishInterruptedExport(cause: .background, message: nil, options: options,
                                             snapshots: snapshots, folder: folder)
                } else if exportBatch?.isComplete == true {
                    exportPhase = "已完成"
                    exportStatus = completedExportStatus(fallbackCount: 0)
                } else {
                    exportStatus = "已取消，已存到相册 \(exportSavedFiles.count) 张"
                }
            } catch {
                if let folder, MobileExportFallback.isGPUCommandBufferFailure(error.localizedDescription),
                   exportBatch?.canResume == true {
                    // A foreground GPU failure is not retried automatically:
                    // the page keeps the batch and offers the user a target
                    // size, which is what the incident report asks for. A
                    // driver rejection while the scene is closed is a pause
                    // instead: the incident report says to wait for the
                    // foreground and resume at the same size, not to downgrade
                    // a photo because the app was temporarily inactive.
                    let cause: MobileExportInterruption.Cause =
                        renderer.gpuGate.isForeground ? .gpuFailure : .background
                    publishInterruptedExport(cause: cause,
                                             message: cause == .gpuFailure ? error.localizedDescription : nil,
                                             options: options, snapshots: snapshots, folder: folder)
                } else {
                    failedExportItem(error)
                }
            }
            exportProgress = nil; exportTask = nil
            publishExportPageResult(isOriginal: false)
            renderPreview()
        }
        await exportTask?.value
    }
    /// Renders one developed export. A full-resolution attempt has a one-minute
    /// deadline and a retry at 4096 px when the engine either exceeds it or
    /// reports that a file-backed plane could not be mapped. The retry keeps the
    /// same batch item and monotonic visible progress; the success status names
    /// the fallback so a lower-resolution file is never reported as full size.
    private func exportOne(photo: MobilePhoto, options: MobileExportOptions, catalog: [MobileStock],
                           to destination: URL, runID: UUID, batchToken: MobileCancellation,
                           itemID: UUID) async throws -> (url: URL, fellBack: Bool) {
        let fullResolution = MobileExportFallback.isFullResolution(options.longEdge)
        let limitFullResolutionDuration = MobileExportPreferences().limitsFullResolutionDuration
        let photoToken = MobileCancellation()
        var timeout: Task<Void, Never>?
        if fullResolution, limitFullResolutionDuration {
            timeout = Task { [photoToken] in
                try? await Task.sleep(nanoseconds: UInt64(MobileExportFallback.fullResolutionDeadline * 1_000_000_000))
                if !Task.isCancelled { photoToken.cancel(reason: MobileExportFallback.timeoutMessage) }
            }
        }
        defer { timeout?.cancel() }
        do {
            let url = try await renderExportAttempt(photo: photo, options: options, catalog: catalog,
                to: destination, token: photoToken, runID: runID, batchToken: batchToken, itemID: itemID)
            return (url, false)
        } catch {
            guard MobileExportFallback.shouldFallback(longEdge: options.longEdge,
                                                      message: error.localizedDescription) else {
                if let message = MobileExportFallback.userMessage(for: error) {
                    throw MobileFailure.message(message)
                }
                throw error
            }
            exportBatch?.restartCurrentItem(itemID: itemID)
            exportPhase = "全幅超时/内存不足，正在用 4096 长边重试"
            var fallback = options
            fallback.longEdge = MobileExportFallback.fallbackLongEdge
            let fallbackURL = MobileExportFallback.fallbackName(for: destination)
            let retryToken = MobileCancellation()
            do {
                let url = try await renderExportAttempt(photo: photo, options: fallback, catalog: catalog,
                    to: fallbackURL, token: retryToken, runID: runID, batchToken: batchToken, itemID: itemID)
                exportStatus = "全幅超时/内存不足，已用 4096 长边导出"
                return (url, true)
            } catch {
                if let message = MobileExportFallback.userMessage(for: error) {
                    throw MobileFailure.message(message)
                }
                throw error
            }
        }
    }

    /// One renderer attempt and the diagnostics task that names it. The scene
    /// phase and interruption notes reach the diagnostics object from the main
    /// actor while the renderer holds it on its own actor; the object's lock
    /// is what makes that safe without an actor hop (which would arrive after
    /// the render it is meant to describe).
    private func renderExportAttempt(photo: MobilePhoto, options: MobileExportOptions,
                                     catalog: [MobileStock], to destination: URL,
                                     token: MobileCancellation, runID: UUID,
                                     batchToken: MobileCancellation, itemID: UUID) async throws -> URL {
        let diagnostics = makeExportDiagnostics(photo: photo, options: options)
        activeExportDiagnostics = diagnostics
        defer { activeExportDiagnostics = nil }
        let url = try await withTaskCancellationHandler {
            try await renderer.export(photo: photo, options: options, catalog: catalog,
                to: destination, token: token, diagnostics: diagnostics,
                status: { [weak self = self] event in
                    Task { @MainActor in
                        self?.receiveExportProgress(event, runID: runID, itemID: itemID, token: batchToken)
                    }
                })
        } onCancel: { token.cancel() }
        if let size = await renderer.lastExportPixelSize {
            lastExportSize = MobileExportPixelSize(width: size.width, height: size.height)
        }
        return url
    }

    /// Serial batch work, resumable from `startIndex`. A paused run passes the
    /// files it already committed, so its current item only pays for the album
    /// handoff and a later item never reuses a stale destination. Returns how
    /// many items used the automatic 4096 fallback.
    private func runExportItems(snapshots: [MobilePhoto], options: MobileExportOptions,
                                folder: URL, files: [Int: URL], startIndex: Int,
                                runID: UUID, batchToken: MobileCancellation) async throws -> Int {
        var fallbacks = 0
        for index in startIndex..<snapshots.count {
            try batchToken.check()
            let photo = snapshots[index]
            if exportBatch?.currentIndex == index {
                // Mid-render when the pause landed: the recorded stage and
                // fraction describe work the engine no longer holds.
                _ = exportBatch?.restartCurrentItem(itemID: photo.id)
            } else {
                guard exportBatch?.beginItem(index: index, id: photo.id) == true else { throw CancellationError() }
            }
            exportPhase = "正在准备照片"
            exportStatus = "\(index+1) / \(snapshots.count) · \(photo.filename)"
            let ext = options.format == .jpeg ? "jpg" : options.format == .heif ? "heic" : options.format.rawValue
            let name = "\(index+1)_\((photo.filename as NSString).deletingPathExtension).\(ext)"
            let destination = folder.appendingPathComponent(name)
            let outcome: (url: URL, fellBack: Bool)
            if let committed = files[index] {
                // Rendered before the pause but not yet handed to PhotoKit.
                outcome = (committed, false)
            } else {
                outcome = try await exportOne(photo: photo, options: options, catalog: catalog,
                    to: destination, runID: runID, batchToken: batchToken, itemID: photo.id)
                if outcome.fellBack { fallbacks += 1 }
                exportResults.append(outcome.url)
            }
            try batchToken.check()
            guard exportBatch?.beginSaving(itemID: photo.id) == true else { throw CancellationError() }
            exportPhase = "正在保存到相册"
            // PhotoKit cannot cancel a committed change request. Wait for its
            // real result and record success before stopping.
            _ = try await photoLibrary.save(outcome.url)
            if exportBatch?.markSaved(id: photo.id) == true { exportSavedFiles.insert(outcome.url) }
            exportProgress = exportBatch?.overallFraction ?? 0
        }
        return fallbacks
    }

    /// The diagnostics task for one attempt: build identity, OS, device, the
    /// requested option and the source frame. The scene phase is the one the
    /// app is in now; later transitions are appended by `scenePhaseChanged`.
    private func makeExportDiagnostics(photo: MobilePhoto, options: MobileExportOptions) -> MobileExportDiagnostics {
        let dimensions: (width: Int, height: Int)
        if photo.isRAW, let size = try? MobileLibrary.rawPixelSize(photo.sourceURL) {
            dimensions = size
        } else {
            dimensions = (photo.width, photo.height)
        }
        let context = MobileExportDiagnosticContext.make(
            taskID: UUID().uuidString,
            engineBuild: String(cString: spk_build_info()),
            longEdge: options.longEdge,
            format: options.format.rawValue,
            quality: options.quality,
            colorSpace: options.colorSpace.rawValue,
            sourceWidth: dimensions.width, sourceHeight: dimensions.height,
            isRAW: photo.isRAW, photoID: photo.id.uuidString, filename: photo.filename,
            scenePhase: sceneLifecycle.phase.rawValue)
        return MobileExportDiagnostics(context: context)
    }

    /// The success line. The normal case is exactly the sentence the export
    /// page has always shown; a fallback or a manual retry names what actually
    /// produced the file, and a single-photo result also carries its real
    /// pixel size on the page (the report file always does).
    private func completedExportStatus(fallbackCount: Int) -> String {
        var notes: [String] = []
        if fallbackCount > 0 {
            notes.append("\(fallbackCount) 张全幅超时/内存不足，已用 \(MobileExportFallback.fallbackLongEdge) 长边导出")
        }
        if let retried = exportRetryLongEdge {
            notes.append("按 \(retried) 长边重试导出")
        }
        let base = "已存到相册 \(exportSavedFiles.count) 张照片"
        return notes.isEmpty ? base : base + "（" + notes.joined(separator: "；") + "）"
    }

    /// Turns a stopped batch into the page's resume/retry entry. The photo,
    /// its edit and the export options are not copied out of the library: the
    /// record keeps the batch and the folder, and the photos come from
    /// `snapshots`, so nothing the user changed in the editor is reverted.
    private func publishInterruptedExport(cause: MobileExportInterruption.Cause, message: String?,
                                          options: MobileExportOptions, snapshots: [MobilePhoto],
                                          folder: URL) {
        guard let batch = exportBatch, batch.canResume else { return }
        var files: [Int: URL] = [:]
        for (index, url) in exportResults.enumerated() where index < snapshots.count {
            files[index] = url
        }
        pausedExport = MobilePausedExport(options: options, snapshots: snapshots, folder: folder, files: files)
        // The pause has become a page state; a later scene transition must not
        // try to pause a task that is already gone.
        exportPauseRequested = false
        let saved = exportSavedFiles.count, total = snapshots.count
        let detail: String
        let retrySizes: [Int]
        switch cause {
        case .background:
            detail = "进入后台后已停止 GPU 提交。回到前台可继续导出；已保存的 \(saved) 张不会重复保存。"
            retrySizes = []
        case .gpuFailure:
            retrySizes = MobileExportFallback.manualRetryLongEdges(below: options.longEdge).first.map { [$0] } ?? []
            let raw = message.map { text -> String in
                let compact = text.split(separator: "\n").joined(separator: " ")
                return compact.count > 180 ? String(compact.prefix(180)) + "…" : compact
            }
            detail = "GPU 命令提交失败，导出已暂停（已存到相册 \(saved) 张，共 \(total) 张）。可继续，或改用较小长边重试。"
                + (raw.map { "\n\($0)" } ?? "")
        }
        exportPage = .interrupted(MobileExportInterruption(cause: cause, detail: detail,
            savedCount: saved, totalCount: total, retryLongEdges: retrySizes))
        exportStatus = detail
    }

    /// The single failure surface for an export that cannot be paused: the
    /// existing alert, with the item recorded as failed so the batch cannot be
    /// resumed into it by accident.
    private func failedExportItem(_ error: Error) {
        if let id = exportBatch?.currentItemID { _ = exportBatch?.markFailed(id: id) }
        self.error = error.localizedDescription
        needsPhotoSettings = (error as? MobilePhotoLibrarySaveError) == .accessDenied
        exportStatus = "导出未完成，已存到相册 \(exportSavedFiles.count) 张"
    }

    /// Continues a paused batch from its first unfinished item. `longEdge`
    /// carries the page's manual retry target; nil keeps the requested option.
    /// Already-rendered files are re-used and confirmed album saves are never
    /// repeated, so a resume cannot add a photo to the album twice.
    func resumeInterruptedExport(longEdge: Int? = nil) {
        guard let paused = pausedExport, exportTask == nil,
              sceneLifecycle.phase == .active, let batch = exportBatch, batch.canResume,
              !busy, !isDeletingPhotos else { return }
        var options = paused.options
        if let longEdge {
            options.longEdge = longEdge
            exportRetryLongEdge = longEdge
        }
        pausedExport = nil
        exportPauseRequested = false
        error = nil
        exportProgress = 0
        exportPhase = longEdge.map { "正在按 \($0) 长边重试" } ?? "正在继续导出"
        exportStatus = "已存到相册 \(exportSavedFiles.count) 张，继续导出"
        exportPage = .exporting(isOriginal: false)
        let token = MobileCancellation(); exportToken = token
        let runID = batch.runID
        let startIndex = batch.savedCount
        exportTask = Task { [self] in
            do {
                try token.check()
                try MobileLibrary.prepare()
                let fallbacks = try await runExportItems(snapshots: paused.snapshots, options: options,
                    folder: paused.folder, files: paused.files, startIndex: startIndex,
                    runID: runID, batchToken: token)
                if fallbacks > 0 { exportFallbackUsed = true }
                exportPhase = "已完成"
                exportStatus = completedExportStatus(fallbackCount: fallbacks)
            } catch is CancellationError {
                if exportPauseRequested { makeBatchResumableAfterPause() }
                if exportPauseRequested, exportBatch?.canResume == true {
                    publishInterruptedExport(cause: .background, message: nil, options: options,
                                             snapshots: paused.snapshots, folder: paused.folder)
                } else if exportBatch?.isComplete == true {
                    exportPhase = "已完成"
                    exportStatus = completedExportStatus(fallbackCount: 0)
                } else {
                    exportStatus = "已取消，已存到相册 \(exportSavedFiles.count) 张"
                }
            } catch {
                if MobileExportFallback.isGPUCommandBufferFailure(error.localizedDescription),
                   exportBatch?.canResume == true {
                    let cause: MobileExportInterruption.Cause =
                        renderer.gpuGate.isForeground ? .gpuFailure : .background
                    publishInterruptedExport(cause: cause,
                                             message: cause == .gpuFailure ? error.localizedDescription : nil,
                                             options: options, snapshots: paused.snapshots,
                                             folder: paused.folder)
                } else {
                    failedExportItem(error)
                }
            }
            exportProgress = nil; exportTask = nil
            publishExportPageResult(isOriginal: false)
            renderPreview()
        }
    }

    /// Copies the stored originals instead of a developed render. Photos accepts
    /// DNG/ProRAW and ordinary still formats; a container it rejects stays in
    /// the app's exports with its original name, so nothing is converted or
    /// lost and the rest of the batch still finishes.
    func exportOriginals(ids: Set<UUID>? = nil) async {
        guard !busy else { return }
        endGesture()
        let wanted = ids ?? Set(exportSelection.map(\.id))
        let snapshots = photos.filter { wanted.contains($0.id) }
        guard !snapshots.isEmpty else { return }
        let token = MobileCancellation(); exportToken = token
        // A rendered export's retry state must not colour an original copy.
        exportRetryLongEdge = nil; lastExportSize = nil; exportFallbackUsed = false
        exportProgress = 0; exportResults = []; exportSavedFiles = []
        exportBatch = MobileExportBatchState(totalCount: snapshots.count)
        exportPhase = "正在复制原片"
        exportStatus = "共 \(snapshots.count) 个原片"
        exportPage = .exporting(isOriginal: true)
        error = nil; needsPhotoSettings = false
        exportTask = Task { [self] in
            var rejected: [String] = []
            var authorizationFailure: Error?
            do {
                try MobileLibrary.prepare()
                let folder = MobileLibrary.folder.appendingPathComponent("Exports/\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Ask only when a file could actually reach Photos. An ARW-only
                // export is a copy into the app and must not demand permission.
                if snapshots.contains(where: { MobilePhotoLibrarySaver.supportsPhotoLibrary($0.sourceURL) }) {
                    do { try await photoLibrary.authorize() }
                    catch { authorizationFailure = error }
                }
                try token.check()
                for (index, photo) in snapshots.enumerated() {
                    try token.check()
                    exportPhase = "正在复制原片"
                    exportStatus = "\(index + 1) / \(snapshots.count) · \(photo.filename)"
                    let result = try MobileOriginalExport.copy(
                        source: photo.sourceURL,
                        filename: MobileOriginalExport.filename(for: photo),
                        into: folder)
                    exportResults.append(result)
                    exportProgress = (Double(index) + 0.5) / Double(snapshots.count)
                    if authorizationFailure == nil,
                       MobilePhotoLibrarySaver.supportsPhotoLibrary(result) {
                        try token.check()
                        exportPhase = "正在保存到相册"
                        do {
                            _ = try await photoLibrary.save(result)
                            exportSavedFiles.insert(result)
                        } catch let failure as MobilePhotoLibrarySaveError {
                            switch failure {
                            case .accessDenied, .accessRestricted, .authorizationUnavailable:
                                authorizationFailure = failure
                            default:
                                // Photos rejects this container; the copy stays.
                                rejected.append(result.lastPathComponent)
                            }
                        }
                    } else if authorizationFailure == nil {
                        rejected.append(result.lastPathComponent)
                    }
                    exportProgress = (Double(index) + 1) / Double(snapshots.count)
                }
                try token.check()
                if let authorizationFailure {
                    needsPhotoSettings = (authorizationFailure as? MobilePhotoLibrarySaveError) == .accessDenied
                    self.error = "原片已导出到 FilmSim 内，但无法存入相册：\(authorizationFailure.localizedDescription)"
                } else {
                    exportPhase = "已完成"
                    if rejected.isEmpty {
                        exportStatus = "已导出 \(snapshots.count) 个原片并存到相册"
                    } else {
                        exportStatus = "已导出 \(snapshots.count) 个原片，\(exportSavedFiles.count) 个已存到相册；\(rejected.count) 个格式无法存入相册"
                    }
                }
            } catch is CancellationError {
                exportStatus = "已取消，已导出 \(exportResults.count) 个原片"
            } catch {
                self.error = error.localizedDescription
                exportStatus = "原片导出未完成，已导出 \(exportResults.count) 个"
            }
            exportProgress = nil; exportTask = nil
            publishExportPageResult(isOriginal: true)
            startThumbnailWork()
        }
        await exportTask?.value
    }
    /// A failed export keeps the existing error alert as its single failure
    /// surface; the page would duplicate the message and cannot offer the
    /// permission/settings recovery the alert owns. A cancelled or completed
    /// batch stays on the page until the user dismisses it.
    private func publishExportPageResult(isOriginal: Bool, replacingInterruption: Bool = false) {
        guard error == nil else { exportPage = nil; return }
        // A paused batch keeps its resume entry until the user settles it; the
        // task that published it is gone, so this must not replace the page.
        if !replacingInterruption, case .interrupted = exportPage { return }
        exportPage = .completed(MobileExportReport(
            isOriginal: isOriginal,
            cancelled: exportBatch?.cancelRequested == true,
            savedCount: exportSavedFiles.count,
            fileCount: exportResults.count,
            totalCount: exportBatch?.totalCount ?? 0,
            status: exportStatus,
            // An original copy renders nothing, so it has no output geometry.
            outputSize: isOriginal || exportResults.isEmpty ? nil : lastExportSize,
            retryLongEdge: isOriginal ? nil : exportRetryLongEdge,
            fellBack: isOriginal ? false : exportFallbackUsed))
    }
    func dismissExportPage() {
        guard case .completed = exportPage else { return }
        exportPage = nil
    }
    private func receiveExportProgress(_ event: MobileExportProgress, runID: UUID,
                                       itemID: UUID, token: MobileCancellation) {
        guard exportProgress != nil, exportToken === token,
              exportBatch?.accept(runID: runID, itemID: itemID, stage: event.stage.order,
                                  fraction: event.fraction) == true else { return }
        exportPhase = event.detail ?? event.stage.displayName
    }
    func cancelExport() {
        if case .interrupted = exportPage {
            // Nothing is rendering; settling the batch is enough. The partial
            // file (if any) was never published, and confirmed saves stay.
            exportBatch?.requestCancel()
            pausedExport = nil
            exportPauseRequested = false
            exportRetryLongEdge = nil
            exportPhase = ""
            exportStatus = "已取消，已存到相册 \(exportSavedFiles.count) 张"
            publishExportPageResult(isOriginal: false, replacingInterruption: true)
            return
        }
        exportBatch?.requestCancel()
        if exportBatch?.isSaving == true { exportPhase = "正在完成相册保存" }
        exportToken.cancel(); exportTask?.cancel()
    }
    func scenePhaseChanged(_ phase: MobileSceneLifecycle.Phase) {
        // Foreground admission changes before anything else. From here on the
        // engine and the post-processor refuse to commit a new submission,
        // which is the only part of Apple's rule the app can enforce from
        // inside a synchronous render.
        renderer.gpuGate.update(foreground: phase == .active)
        // The attempt's own timeline. Written through the object's lock because
        // the renderer holds it on its actor and a scene transition must not
        // wait for that actor to be free.
        activeExportDiagnostics?.noteScenePhase(phase.rawValue)
        if phase != .active {
            pauseExportForBackground()
            // The momentary no-frame comparison ends with focus; the active
            // phase repaints from the base texture without a physical develop.
            isPictureFrameBypassed = false
        }
        if phase == .active {
            invalidateThumbnailContext()
            if recheckThumbnailsOnActivation {
                recheckThumbnailsOnActivation = false
                queueThumbnailPackages(for: photos)
            }
        }
        if phase == .inactive {
            // System gestures may cancel a slider/compare touch without its
            // normal ended callback. Seal history without invalidating pixels.
            endGesture()
        }
        if phase == .inactive || phase == .background {
            // No foreground editor remains to publish a compare source into.
            stopCompare()
        }
        #if DEBUG
        debugScenePhase = phase.rawValue
        if phase == .inactive { debugInactiveCount += 1 }
        if phase == .background { debugBackgroundCount += 1 }
        #endif
        let matchesCurrentEdit = currentPhoto.map { photo in
            preview != nil && previewPhotoID == photo.id
                && previewPhotoKey == thumbnailKey(for: photo)
                && previewEdit == photo.edit
                && previewResultKey == frameResultKey(for: photo, timeZone: .current)
        } ?? false
        let needsPreview = !matchesCurrentEdit && !previewRendering && currentPhoto != nil && !busy
        for action in sceneLifecycle.transition(to: phase, needsPreview: needsPreview) {
            switch action {
            case .flushEdits: Task { await flushEdits() }
            case .releasePreview: releasePreview(keepingDisplay: true)
            case .restorePreview: renderPreview()
            }
        }
        if phase == .background {
            recheckThumbnailsOnActivation = libraryReady
            pauseThumbnailWork()
        }
        if phase == .active {
            thumbnailWorkSuspended = false
            resumeCaptureSaves(); startThumbnailWork()
        }
    }
    /// The saver checks cancellation before it hands the file to PhotoKit and
    /// never after it, so a paused save that threw was never committed. Return
    /// that item to the batch's resumable state; without this a pause during
    /// the permission/validation part of a save would strand the batch as
    /// "saving" and the page could only offer a cancellation.
    private func makeBatchResumableAfterPause() {
        guard exportBatch?.isSaving == true, let id = exportBatch?.currentItemID else { return }
        _ = exportBatch?.retreatSaving(itemID: id)
    }

    /// Stops the running rendered export at its next submission. The task is
    /// cancelled rather than failed: the renderer turns the closed gate into a
    /// cancellation, an in-flight album transaction is still awaited and
    /// recorded, and the batch keeps its current item so a resume continues it.
    /// An original-file copy keeps running; it submits no GPU work.
    private func pauseExportForBackground() {
        guard let task = exportTask, !exportPauseRequested, pausedExport == nil,
              case .exporting(isOriginal: false) = exportPage else { return }
        exportPauseRequested = true
        exportPhase = "已暂停"
        exportToken.cancel()
        task.cancel()
    }
    func handleMemoryWarning() {
        // Do not discard a displayed frame or cancel the latest requested edit.
        // The renderer actor trims after any current preview finishes; its
        // completed display textures have independent Metal ownership.
        #if DEBUG
        debugReleases += 1
        #endif
        thumbnailWorkSuspended = true
        pauseThumbnailWork()
        Task { await renderer.releaseIdleResources() }
    }
    func releasePreview(keepingDisplay: Bool = false) {
        #if DEBUG
        debugReleases += 1
        #endif
        generation += 1
        previewTask?.cancel(); previewTask = nil; previewToken.cancel()
        cancelCompareOriginal()
        if !keepingDisplay { preview = nil }
        previewRendering = false
        Task { await renderer.releaseIdleResources() }
    }
    /// Signature assets are content-addressed and immutable, so an old photo
    /// keeps its bytes even after the library entry is renamed or removed. Only
    /// unreferenced assets older than the store's grace period are reclaimed,
    /// and only when the full reference set (library, undo history, clipboard
    /// and any paused export) is reliable.
    private func signatureReferences() -> Set<String> {
        var references = Set<String>()
        func add(_ edit: MobileEdit) {
            if let sha = edit.pictureFrame?.signature.png?.sha256 { references.insert(sha) }
        }
        for photo in photos { add(photo.edit) }
        for history in histories.values { for edit in history { add(edit) } }
        if let clipboard { add(clipboard.edit) }
        if let paused = pausedExport { for photo in paused.snapshots { add(photo.edit) } }
        return references
    }

    private func cleanupSignatureAssetsIfSafe() async {
        guard !signatureCleanupDone, libraryReady, !isDeletingPhotos,
              pausedExport == nil, error == nil else { return }
        signatureCleanupDone = true
        let references = signatureReferences()
        _ = try? await signatureStore.cleanupUnreferencedAssets(isReferenced: { references.contains($0) })
    }

    func flushEdits() async {
        // A background transition can arrive before initial loading returns.
        // Never enqueue the initial empty array over the existing library.
        guard persistsEdits, libraryReady, !isDeletingPhotos, !isCommittingCapture else { return }
        endGesture(); saveTask?.cancel()
        let snapshot = photos
        let task = Task {
            do { try await renderer.persist(snapshot) }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
        saveTask = task
        await task.value
    }
}

/// What a stopped export needs in order to continue without duplicating work.
/// The photos themselves come from the library (with their current edits), so
/// preserving this record preserves the original image, the edit and the
/// requested export settings the incident report asks a resume to keep.
private struct MobilePausedExport {
    let options: MobileExportOptions
    let snapshots: [MobilePhoto]
    let folder: URL
    /// Files already committed for this batch, by batch index. A resumed item
    /// with a file only needs its album handoff, never a second render.
    let files: [Int: URL]
}

private extension MobileExportStage {
    var order: Int {
        switch self {
        case .preparing: 10
        case .decoding: 20
        case .opening: 30
        case .developing: 40
        case .scanning: 50
        case .processing: 55
        case .encoding: 60
        case .writing: 70
        case .completed: 80
        }
    }
    var displayName: String {
        switch self {
        case .preparing: "正在准备照片"
        case .decoding: "正在读取照片"
        case .opening: "正在准备显影"
        case .developing: "正在显影"
        case .scanning: "正在读取显影结果"
        case .processing: "正在处理照片"
        case .encoding: "正在编码照片"
        case .writing, .completed: "正在写入文件"
        }
    }
}
