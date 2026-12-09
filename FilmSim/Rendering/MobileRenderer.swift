import Foundation
import Metal
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct MobilePreview: @unchecked Sendable {
    /// A snapshot is the last completed display for this edit.
    enum Origin: Sendable, Equatable { case rendered, snapshot }
    let texture: MTLTexture
    /// Developed, post-processed pixels without mount decoration. A frame
    /// change repaints from this texture instead of repeating the physical
    /// develop, and the histogram measures these pixels only. Nil when the
    /// preview was seeded from a finished snapshot.
    let baseTexture: MTLTexture?
    let original: MTLTexture?
    let sourceWidth: Int
    let sourceHeight: Int
    let origin: Origin
    /// A PNG signature is referenced by this photo but its bytes could not be
    /// loaded. The editor must say so rather than silently print no mark.
    let signatureUnavailable: Bool

    init(texture: MTLTexture, baseTexture: MTLTexture? = nil, original: MTLTexture?,
         sourceWidth: Int, sourceHeight: Int, origin: Origin = .rendered,
         signatureUnavailable: Bool = false) {
        self.texture = texture
        self.baseTexture = baseTexture
        self.original = original
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.origin = origin
        self.signatureUnavailable = signatureUnavailable
    }
}

/// Bridges the engine's render-thread node callback to the export reporter.
/// The callback runs synchronously inside `spk_reprint_rows_progress` and must
/// not re-enter the engine; this class only takes a lock-protected reporter
/// call and returns.
private final class MobileDevelopProgressBridge {
    private let reporter: MobileExportProgressReporter
    init(reporter: MobileExportProgressReporter) { self.reporter = reporter }
    func fire(stage: String, pct: Double) {
        guard let update = MobileDevelopProgress.update(stage: stage, pct: pct) else { return }
        #if DEBUG
        print("FilmSim develop progress: stage=\(stage) pct=\(String(format: "%.2f", pct)) "
            + "mapped=\(String(format: "%.3f", update.fraction)) detail=\(update.detail)")
        #endif
        reporter.fraction(.developing, update.fraction, detail: update.detail)
    }
}

private let mobileDevelopProgressCallback: spk_progress_callback = { context, stage, pct in
    guard let context, let stage else { return }
    Unmanaged<MobileDevelopProgressBridge>.fromOpaque(context).takeUnretainedValue()
        .fire(stage: String(cString: stage), pct: pct)
}

/// Bridges the engine's synchronous GPU submission records to the diagnostics
/// of the export attempt that is running. One instance lives as long as the
/// renderer; the diagnostics reference changes per attempt and is read under
/// the lock, so a finished attempt can never receive a later attempt's records
/// (and a recycled engine's late callback finds nil rather than a stale sink).
private final class MobileGPUSubmitBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var diagnostics: MobileExportDiagnostics?

    func set(_ value: MobileExportDiagnostics?) {
        lock.lock(); diagnostics = value; lock.unlock()
    }

    func accept(_ submit: spk_gpu_submit) {
        lock.lock()
        let target = diagnostics
        lock.unlock()
        guard let target else { return }
        func text(_ pointer: UnsafePointer<CChar>?) -> String {
            guard let pointer else { return "" }
            return String(cString: pointer)
        }
        target.noteGPUSubmission(label: text(submit.label),
            dispatchThreads: submit.dispatch_threads, dispatchCount: submit.dispatch_count,
            commitUptimeNanoseconds: submit.commit_uptime_nanoseconds,
            waitMilliseconds: submit.wait_milliseconds,
            gpuStartSeconds: submit.gpu_start_seconds, gpuEndSeconds: submit.gpu_end_seconds,
            status: submit.status, errorDomain: text(submit.error_domain),
            errorCode: submit.error_code, errorMessage: text(submit.error_message),
            exportMemoryMode: submit.export_memory_mode != 0)
    }
}

private let mobileGPUSubmitCallback: spk_gpu_submit_callback = { context, submit in
    guard let context, let submit else { return }
    Unmanaged<MobileGPUSubmitBridge>.fromOpaque(context).takeUnretainedValue().accept(submit.pointee)
}

/// Published only after the GPU and CPU finish writing. Export readers hop
/// back to MobileRenderer; the mapping is immutable for the rest of its life.
private struct MobileScan: @unchecked Sendable {
    let raster: MappedRaster
    let width: Int
    let height: Int
}

private final class MobileRowsCollector {
    let device: MTLDevice
    let token: MobileCancellation
    let gpuVisible: Bool
    let gate: MobileGPUSubmissionGate
    let progress: @Sendable (Int, Int) -> Void
    var raster: MappedRaster?
    var width = 0, height = 0, nextY = 0
    var failure: Error?
    init(device: MTLDevice, token: MobileCancellation, gpuVisible: Bool, gate: MobileGPUSubmissionGate,
         progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) {
        self.device = device; self.token = token; self.gpuVisible = gpuVisible; self.gate = gate
        self.progress = progress
    }
    func accept(_ span: spk_row_span) -> Int32 {
        do {
            try token.check()
            // One band boundary per callback: the narrowest place the app can
            // stop a banded scan without touching the engine's geometry.
            try gate.requireForeground()
            let w = Int(span.width), h = Int(span.height), y = Int(span.y0), rows = Int(span.rows)
            guard w > 0, h > 0, rows > 0, y == nextY, y+rows <= h,
                  span.row_stride_px >= span.width, let pixels = span.rgba16 else {
                throw MobileFailure.message("引擎输出了无效的照片条带。")
            }
            if raster == nil {
                width = w; height = h
                raster = try MappedRaster(device: device, byteCount: w*h*8, gpuVisible: gpuVisible)
            }
            guard w == width, h == height, let raster else { throw MobileFailure.message("照片条带尺寸发生变化。") }
            let rowBytes = w*8
            let destination = raster.pointer.advanced(by: y*rowBytes)
            if span.row_stride_px == span.width {
                memcpy(destination, pixels, rows*rowBytes)
            } else {
                for row in 0..<rows {
                    memcpy(destination.advanced(by: row*rowBytes),
                           pixels.advanced(by: row*Int(span.row_stride_px)*4), rowBytes)
                }
            }
            nextY += rows
            progress(nextY, height)
            return 0
        } catch { failure = error; return 1 }
    }
    func finish() throws -> MobileScan {
        if let failure { throw failure }
        guard let raster, nextY == height else { throw MobileFailure.message("照片渲染未完成。") }
        try raster.syncAndEvict()
        return MobileScan(raster: raster, width: width, height: height)
    }
}

/// One engine, one serial actor. No simultaneous previews, sessions or exports
/// enter the shared Metal command encoder. UI only receives small textures.
actor MobileRenderer {
    nonisolated let device: MTLDevice?
    /// Foreground admission, shared with the scene modifier and the post
    /// processor. Nonisolated because a scene transition must reach it while
    /// this actor is blocked inside a synchronous render; see
    /// `MobileGPUSubmissionGate`.
    nonisolated let gpuGate = MobileGPUSubmissionGate { engine, allowed in
        _ = spk_set_gpu_submission_allowed(engine, allowed ? 1 : 0)
    }
    private let submitBridge = MobileGPUSubmitBridge()
    private(set) var lastExportPixelSize: (width: Int, height: Int)?
    private var engine: OpaquePointer?
    private var decoder: MobileImageDecoder?
    private var post: MobilePostProcessor?
    private var session: OpaquePointer?
    private var inputKey: String?
    private var physicalKey: String?
    private var scan: MobileScan?
    private var exporting = false
    private var exportMetrics: ExportMemoryMetrics?
    private var exportProgress: MobileExportProgressReporter?
    private let resourceDirectory: URL?
    private let postLibraryURL: URL?
    private let injectedPostLibrary: MTLLibrary?
    /// Local signature library used to decode personal PNG marks. The actor is
    /// serialized by design; the renderer keeps no bitmap of its own.
    private let signatureStore: MobileSignatureStore
    #if DEBUG
    private(set) var debugThumbnailRenders = 0
    private(set) var debugThumbnailCacheHits = 0
    #endif

    init(resourceDirectory: URL? = nil, postLibraryURL: URL? = nil, postLibrary: MTLLibrary? = nil,
         signatureStore: MobileSignatureStore = MobileSignatureStore()) {
        device = MTLCreateSystemDefaultDevice(); self.resourceDirectory = resourceDirectory
        self.postLibraryURL = postLibraryURL
        injectedPostLibrary = postLibrary
        self.signatureStore = signatureStore
    }
    deinit {
        gpuGate.adopt(nil)
        if let session { spk_session_release(session) }
        if let engine { spk_engine_destroy(engine) }
    }
    private func ready() throws {
        guard let device else { throw MobileFailure.message("此设备无法使用 Metal。") }
        if engine == nil {
            guard let resources = resourceDirectory ?? Bundle.main.resourceURL?.appendingPathComponent("SpektraResources/engine"),
                  FileManager.default.fileExists(atPath: resources.appendingPathComponent("spektrafilm.metallib").path) else {
                throw MobileFailure.message("App 缺少 iOS Metal 引擎资源，请重新完整构建。")
            }
            engine = spk_engine_create(resources.path, Unmanaged.passUnretained(device as AnyObject).toOpaque())
            guard let engine else { throw failure() }
            // The gate and the submission record hook are bound before the
            // first render: the math probe inside `spk_engine_create` has
            // already run, but every subsequent submission — including the
            // ones that fail — is recorded.
            gpuGate.adopt(engine)
            _ = spk_set_gpu_submit_callback(engine, mobileGPUSubmitCallback,
                                            Unmanaged.passUnretained(submitBridge).toOpaque())
            do {
                decoder = try MobileImageDecoder(device: device)
                let library = try injectedPostLibrary ?? postLibraryURL.map { try device.makeLibrary(URL: $0) }
                post = try MobilePostProcessor(device: device, engine: engine, library: library)
                post?.submissionGate = gpuGate
            } catch {
                post = nil; decoder = nil; spk_engine_destroy(engine); self.engine = nil
                gpuGate.adopt(nil)
                throw error
            }
        }
    }
    private func failure() -> MobileFailure {
        .message(String(cString: spk_last_error(engine)))
    }
    private func check(_ status: Int32) throws {
        if status == SPK_ERR_CANCELLED { throw CancellationError() }
        // While the gate is closed every GPU call is expected to fail, and the
        // cause is the scene rather than the GPU. Reporting the engine's
        // message would turn a deliberate pause into an error alert; the
        // submission record already kept the refused submission's label.
        if status != SPK_OK, !gpuGate.isForeground { throw CancellationError() }
        guard status == SPK_OK else { throw failure() }
    }
    private func admit(_ plan: MobileMemoryPlan, fullResolution: Bool = false) throws {
        #if DEBUG
        // Standalone regression processes have no iOS app memory budget.
        // Normal app launches always use the shipping admission policy.
        if Bundle.main.bundleIdentifier == nil,
           ProcessInfo.processInfo.environment["FILMSIM_EXPORT_MEASURE"] == "1" { return }
        #endif
        try MobileMemoryPolicy.require(plan, fullResolution: fullResolution)
    }
    private func availableMemory() -> UInt64 {
        #if targetEnvironment(simulator)
        // Simulator has no iOS jetsam budget; its API reports zero even for
        // bundled apps. Development uses a host estimate, never on real iOS.
        return ProcessInfo.processInfo.physicalMemory / 2
        #elseif os(iOS)
        return UInt64(os_proc_available_memory())
        #else
        // The iOS implementation is compiled on macOS only by the regression
        // harness. macOS has no process-budget API equivalent to the iOS one.
        return ProcessInfo.processInfo.physicalMemory / 2
        #endif
    }
    private func closeFrame() {
        scan = nil; inputKey = nil; physicalKey = nil
        if let session { spk_session_release(session) }; session = nil
        decoder?.context.clearCaches()
    }
    /// Rebuild the engine between exports. The low-memory export path maps
    /// full-frame planes as file-backed scratch; when a render is cancelled or
    /// fails, Metal can keep those mappings alive until its command buffers
    /// retire. Starting the next export on a fresh engine makes the release
    /// deterministic and prevents the cumulative `active_file_backed_bytes`
    /// failure measured on the 18 Pro Max after repeated 100 MP attempts.
    private func recycleEngine() {
        closeFrame()
        post = nil
        decoder = nil
        // Before the destroy: the gate may be written from the main actor at
        // any moment, and it must never hold a retired engine.
        gpuGate.adopt(nil)
        if let engine { spk_engine_destroy(engine) }
        engine = nil
    }
    func releaseIdleResources() {
        guard !exporting else { return }
        closeFrame(); post = nil; decoder = nil
        gpuGate.adopt(nil)
        if let engine { spk_engine_destroy(engine) }; engine = nil
    }
    func importFile(_ url: URL) throws -> MobilePhoto { try autoreleasepool { try MobileLibrary.importFile(url) } }
    func persist(_ photos: [MobilePhoto]) throws { try Task.checkCancellation(); try MobileLibrary.save(photos) }
    func loadLibrary() throws -> [MobilePhoto] { try MobileLibrary.load() }
    /// Edited thumbnails this library already has on disk. The gallery
    /// publishes valid current thumbnails before its first frame.
    func knownThumbnailURLs(for photos: [MobilePhoto]) -> [UUID: URL] {
        var known: [UUID: URL] = [:]
        for photo in photos {
            guard let url = try? autoreleasepool(invoking: { try MobileThumbnailStore.existing(for: photo) }) else { continue }
            known[photo.id] = url
        }
        return known
    }
    func commitCapture(_ capture: MobileStagedCapture, photos: [MobilePhoto]) throws -> MobilePhoto {
        let photo = try autoreleasepool { try MobileCaptureStore.commit(capture, photos: photos) }
        // A post-publication journal write can be deferred without failing the
        // handoff. Finalize it now so this session sees the Photos job and the
        // journal does not report an already-imported photo as unfinished.
        try? MobileCaptureStore.reconcileCommitted()
        return photo
    }
    func rebuildLibrary() throws -> [MobilePhoto] { try MobileLibrary.rebuildIndex() }
    func capturePhotoSaves() throws -> [MobileCapturePhotoSave] { try MobileCaptureStore.allPhotoSaves() }
    func beginCapturePhotoSave(_ id: UUID, allowUnknownRetry: Bool) throws -> URL {
        try MobileCaptureStore.beginPhotoSave(id: id, allowUnknownRetry: allowUnknownRetry)
    }
    func finishCapturePhotoSave(_ id: UUID, receipt: MobilePhotoLibrarySaveReceipt) throws {
        try MobileCaptureStore.finishPhotoSave(id: id, receipt: receipt)
    }
    func failCapturePhotoSave(_ id: UUID, message: String) throws {
        try MobileCaptureStore.failPhotoSave(id: id, message: message)
    }
    func markCapturePhotoSaveUnknown(_ id: UUID) throws { try MobileCaptureStore.markPhotoSaveUnknown(id: id) }
    func deletePhotos(_ photos: [MobilePhoto], ids: Set<UUID>) throws -> [MobilePhoto] {
        // This actor also serializes preview file reads and all metadata writes.
        try MobileCaptureStore.prepareForDeletion(ids: ids, photos: photos)
        return try MobileLibraryDeletion.delete(photos: photos, ids: ids)
    }

    private func frame(photo: MobilePhoto, edit: MobileEdit, catalog: [MobileStock], limit: Int?,
                       token: MobileCancellation, gpuVisibleScan: Bool, fileBackedExport: Bool = false,
                       timeZone: TimeZone = .current) throws -> MobileScan {
        // Before `ready()`: creating an engine runs a GPU math probe, which is
        // itself a submission, and a scene that has already left the foreground
        // must not start one.
        try gpuGate.requireForeground()
        try ready(); try token.check()
        guard let device, let decoder, let engine else {
            if !gpuGate.isForeground { throw CancellationError() }
            throw failure()
        }
        // Decode dependencies are independent of physical and post settings.
        let gateKey = edit.edgeEnabled
            ? "\(edit.edgeFormat):\(edit.edgeGateOrientation):\(edit.edgeCropX):\(edit.edgeCropY):\(edit.edgeCropWidth):\(edit.edgeCropHeight):\(edit.edgeRotationDegrees):\(edit.edgeQuarterTurns):\(edit.edgeFlipHorizontal):\(edit.edgeFlipVertical)"
            : "off"
        let key = "\(photo.id):\(limit ?? 0):\(gpuVisibleScan):\(edit.cameraAsShot):\(edit.cameraAsShot ? 0 : edit.cameraTemperature):\(edit.cameraAsShot ? 0 : edit.cameraTint):\(gateKey)"
        let wire = try edit.wire(capturedAt: photo.capturedAt, catalog: catalog, striped: limit == nil,
                                 timeZone: timeZone,
                                 filmExposureEV: MobileExposure.defaultEV(isRAW: photo.isRAW))
        var useLargerExportBands = false
        do {
            if inputKey != key || session == nil {
                closeFrame()
                try token.check()
                let dimensions = photo.isRAW ? try MobileLibrary.rawPixelSize(photo.sourceURL) : (width: photo.width, height: photo.height)
                let ratio = limit.map { min(1, Double($0)/Double(max(dimensions.width, dimensions.height))) } ?? 1
                let inputWidth = max(1, Int(Double(dimensions.width)*ratio))
                let inputHeight = max(1, Int(Double(dimensions.height)*ratio))
                // Refuse an input raster that cannot fit one GPU buffer before
                // decoding or reserving any disk scratch for it.
                if UInt64(inputWidth) * UInt64(inputHeight) * 16 > UInt64(device.maxBufferLength) {
                    throw MobileFailure.message("此照片的输入缓冲区超过当前 GPU 的单缓冲区上限。请选择较小尺寸。")
                }
                let admission = MobileMemoryPolicy.plan(width: inputWidth, height: inputHeight,
                    raw: photo.isRAW, edge: edit.edgeEnabled,
                    format: .tiff, available: availableMemory(),
                    originalWidth: dimensions.width, originalHeight: dimensions.height,
                    reducedDecode: ratio < 1, fileBackedExport: fileBackedExport)
                try admit(admission, fullResolution: !gpuVisibleScan && limit == nil)
                // Keep the existing admission reserve available to the engine.
                // Core Image can retain more than one wider RAW output band.
                useLargerExportBands = !gpuVisibleScan && admission.isAdmitted &&
                    admission.availableBytes-admission.requiredBytes >= 96*1024*1024
                exportMetrics?.beginPhase("raw_decode")
                let progress = exportProgress
                progress?.begin(.decoding)
                let input = try autoreleasepool {
                    let decoded = try decoder.image(photo, edit: edit, limit: limit)
                    let exportSource: MobileImageDecoder.ExportSource? = useLargerExportBands ? (photo.isRAW ? .raw : .encoded) : nil
                    return try decoder.raster(decoded, linear: true, token: token, exportSource: exportSource) { completed, total in
                        progress?.rows(.decoding, completed: completed, total: total)
                    }
                }
                decoder.context.clearCaches()
                exportMetrics?.endPhase("raw_decode")
                try token.check()
                if !gpuVisibleScan {
                    // The plan was admitted before the decode; compression and
                    // the decoded raster can consume most of that headroom by
                    // now. Re-check with the live budget before opening the
                    // engine, so a full-frame session is never started into a
                    // budget that can no longer hold it.
                    let current = availableMemory()
                    guard admission.requiredBytes <= current else {
                        throw MobileFailure.message(String(format: "设备内存不足，无法打开全幅渲染会话，请选择 4096/2048。当前约 %.1f GB。", Double(current)/1_073_741_824))
                    }
                }
                exportMetrics?.beginPhase("engine_open")
                progress?.begin(.opening)
                try gpuGate.requireForeground()
                let inputBuffer = try input.raster.gpuBuffer()
                var image = spk_device_image(buffer: Unmanaged.passUnretained(inputBuffer as AnyObject).toOpaque(),
                    width: UInt32(input.width), height: UInt32(input.height), channels: 4)
                var reply: UnsafeMutablePointer<CChar>?
                session = spk_open_device(engine, &image, wire, &reply)
                if let reply { spk_string_free(reply) }
                guard session != nil else { throw failure() }
                if let session, !gpuVisibleScan {
                    // Task-16 measured 512-row slabs on the 4 GB phone and on
                    // the 18 PM. The performance tier has headroom for 1024
                    // rows, which halves the number of pointwise band
                    // submissions; compact devices keep the measured 512.
                    let tier = MobileExportDurationPolicy.tier(
                        physicalMemory: ProcessInfo.processInfo.physicalMemory,
                        availableMemory: availableMemory())
                    // 1024 rows wins only on full-resolution exports; a
                    // capped export has fewer bands already and measured
                    // slightly worse at 1024 (4096: +1.4% total).
                    var slabRows: UInt32 = (tier == .performance && limit == nil) ? 1024 : 512
                    if let override = ProcessInfo.processInfo.environment["SPEKTRAFILM_EXPORT_SLAB_ROWS"],
                       let value = UInt32(override), value > 0 {
                        slabRows = value
                    }
                    let slabStatus = spk_set_export_slab_rows(session, slabRows)
                    if slabStatus != SPK_OK {
                        print("FilmSim export: slab override refused; using engine default")
                    }
                    #if DEBUG
                    print("FilmSim export: slab_rows=\(slabRows) tier=\(tier.rawValue)")
                    #endif
                }
                inputKey = key; physicalKey = wire
                exportMetrics?.endPhase("engine_open")
                // input mapping leaves scope before the spectral render.
            } else if physicalKey != wire {
                scan = nil
                var reply: UnsafeMutablePointer<CChar>?
                let previous = try JSONSerialization.jsonObject(with: Data((physicalKey ?? "{}").utf8)) as? [String: NSObject] ?? [:]
                let next = try JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: NSObject] ?? [:]
                let delta = next.filter { previous[$0.key] != $0.value }
                let deltaJSON = String(decoding: try JSONSerialization.data(withJSONObject: delta), as: UTF8.self)
                try gpuGate.requireForeground()
                let status = spk_set_params(session, deltaJSON, &reply)
                if let reply { spk_string_free(reply) }
                try check(status); physicalKey = wire
            }
            token.attach(session); defer { token.attach(nil) }
            try token.check()
            if scan == nil {
                exportMetrics?.beginPhase("physical_render_and_scan")
                let progress = exportProgress
                // The engine reports film/print node progress synchronously on
                // this render thread; the reporter serializes it and the
                // session forwards updates to the main actor. Preview and
                // thumbnails keep the plain row path so no extra callback runs.
                progress?.begin(.developing)
                let progressBridge = (!gpuVisibleScan && progress != nil)
                    ? MobileDevelopProgressBridge(reporter: progress!) : nil
                // Bounded previews/thumbnails feed the post shader directly.
                // Exports use CPU-only windowed scans at every export size.
                let sink = MobileRowsCollector(device: device, token: token, gpuVisible: gpuVisibleScan,
                                               gate: gpuGate) { completed, total in
                    progress?.rows(.scanning, completed: completed, total: total)
                }
                var metadata = spk_result()
                // Bound the two engine staging planes while issuing fewer GPU
                // conversions and waits on export. Preview retains short bands.
                let sourceEdge = min(limit ?? Int.max, max(1, photo.width, photo.height))
                let estimatedScanWidth = edit.edgeEnabled ? sourceEdge*2 : sourceEdge
                let rows = useLargerExportBands ? min(256, max(64, (16*1024*1024)/(estimatedScanWidth*20))) : 64
                try gpuGate.requireForeground()
                let status = autoreleasepool {
                    if let progressBridge {
                        let progressContext = Unmanaged.passUnretained(progressBridge).toOpaque()
                        return spk_reprint_rows_progress(session, "full", UInt32(rows), { context, rows in
                            guard let context, let rows else { return 1 }
                            return Unmanaged<MobileRowsCollector>.fromOpaque(context).takeUnretainedValue().accept(rows.pointee)
                        }, Unmanaged.passUnretained(sink).toOpaque(),
                           mobileDevelopProgressCallback, progressContext, &metadata)
                    }
                    return spk_reprint_rows(session, "full", UInt32(rows), { context, rows in
                        guard let context, let rows else { return 1 }
                        return Unmanaged<MobileRowsCollector>.fromOpaque(context).takeUnretainedValue().accept(rows.pointee)
                    }, Unmanaged.passUnretained(sink).toOpaque(), &metadata)
                }
                if let failure = sink.failure { throw failure }
                try check(status)
                scan = try sink.finish()
                exportMetrics?.endPhase("physical_render_and_scan")
            }
            try token.check()
            return scan!
        } catch {
            token.attach(nil)
            closeFrame() // never reuse a partially mutated failed engine session
            if error is CancellationError { try token.check() }
            throw error
        }
    }

    func preview(photo: MobilePhoto, edit: MobileEdit, catalog: [MobileStock], token: MobileCancellation,
                 timeZone: TimeZone = .current) async throws -> MobilePreview {
        guard !exporting else { throw CancellationError() }
        let scan = try frame(photo: photo, edit: edit, catalog: catalog, limit: 1536,
                             token: token, gpuVisibleScan: true, timeZone: timeZone)
        let base = try previewTexture(scan, edit: edit, token: token)
        // The mount is painted onto the developed preview. The physical develop
        // and the edit's output geometry are identical with or without a frame.
        let signature = await frameSignature(for: edit.pictureFrame, maximumPixelSize: 1024)
        if let framed = try composePreviewIfNeeded(base: base, edit: edit,
                                                   signatureImage: signature.image,
                                                   signatureAvailable: signature.available,
                                                   defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt),
                                                   token: token) {
            return MobilePreview(texture: framed, baseTexture: base, original: nil,
                                 sourceWidth: scan.width, sourceHeight: scan.height,
                                 signatureUnavailable: !signature.available)
        }
        return MobilePreview(texture: base, baseTexture: base, original: nil,
                             sourceWidth: scan.width, sourceHeight: scan.height,
                             signatureUnavailable: !signature.available)
    }

    /// Repaints the mount from an already developed preview texture, without a
    /// second physical develop. The display identity only changes for the mount.
    func framePreview(baseTexture: MTLTexture, edit: MobileEdit,
                      defaultYear: String? = nil,
                      token: MobileCancellation) async throws -> MobilePreview {
        guard !exporting else { throw CancellationError() }
        let signature = await frameSignature(for: edit.pictureFrame, maximumPixelSize: 1024)
        if let framed = try composePreviewIfNeeded(base: baseTexture, edit: edit,
                                                   signatureImage: signature.image,
                                                   signatureAvailable: signature.available,
                                                   defaultYear: defaultYear,
                                                   token: token) {
            return MobilePreview(texture: framed, baseTexture: baseTexture, original: nil,
                                 sourceWidth: baseTexture.width, sourceHeight: baseTexture.height,
                                 signatureUnavailable: !signature.available)
        }
        return MobilePreview(texture: baseTexture, baseTexture: baseTexture, original: nil,
                             sourceWidth: baseTexture.width, sourceHeight: baseTexture.height,
                             signatureUnavailable: !signature.available)
    }

    func originalPreview(photo: MobilePhoto, token: MobileCancellation) throws -> MTLTexture {
        guard !exporting else { throw CancellationError() }
        try token.check()
        if let image = MobileEditorSnapshotStore.image(for: photo, kind: .original),
           let texture = snapshotTexture(image) { return texture }
        try writeOriginalSnapshot(photo: photo, token: token)
        try token.check()
        guard let image = MobileEditorSnapshotStore.image(for: photo, kind: .original),
              let texture = snapshotTexture(image) else { throw MobileFailure.message("无法读取原图快照。") }
        return texture
    }

    /// Decode the full source frame at its embedded orientation and as-shot white balance.
    private func writeOriginalSnapshot(photo: MobilePhoto, token: MobileCancellation) throws {
        try token.check()
        guard let device, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw MobileFailure.message("无法创建原图快照。")
        }
        if photo.isRAW { closeFrame() }
        let limit = MobileEditorSnapshotStore.maximumPixelDimension
        let dimensions = photo.isRAW ? try MobileLibrary.rawPixelSize(photo.sourceURL)
            : (width: photo.width, height: photo.height)
        let ratio = min(1, Double(limit)/Double(max(1, max(dimensions.width, dimensions.height))))
        let plan = MobileMemoryPolicy.plan(
            width: max(1, Int(Double(dimensions.width)*ratio)),
            height: max(1, Int(Double(dimensions.height)*ratio)),
            raw: photo.isRAW, edge: false, format: .jpeg,
            available: availableMemory(),
            originalWidth: dimensions.width, originalHeight: dimensions.height,
            reducedDecode: ratio < 1)
        try admit(plan)
        let sourceDecoder = try decoder ?? MobileImageDecoder(device: device)
        defer { sourceDecoder.context.clearCaches() }
        try autoreleasepool {
            let source = try sourceDecoder.image(photo, edit: MobileEdit(), limit: limit, display: true)
            try token.check()
            guard let image = sourceDecoder.context.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: space) else {
                throw MobileFailure.message("无法生成原图快照。")
            }
            let data = try snapshotJPEG(image)
            try token.check()
            _ = try MobileEditorSnapshotStore.publish(data, for: photo, kind: .original)
        }
    }

    private func previewTexture(_ input: MobileScan, edit: MobileEdit,
                                token: MobileCancellation) throws -> MTLTexture {
        guard let post, let device else { throw failure() }
        let size = post.dimensions(width: input.width, height: input.height, edit: edit, longEdge: 1536)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size.width, height: size.height, mipmapped: false)
        d.usage = [.shaderRead]; d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw MobileFailure.message("无法创建预览纹理。") }
        for y in stride(from: 0, to: size.height, by: 64) {
            try token.check()
            try gpuGate.requireForeground()
            let rows = min(64, size.height-y)
            let strip = try post.render(source: input.raster.gpuBuffer(), width: input.width, height: input.height,
                rowStridePixels: input.width, edit: edit, colorSpace: .sRGB, format: .jpeg, y: y, rows: rows,
                longEdge: 1536)
            strip.data.withUnsafeBytes { bytes in
                texture.replace(region: MTLRegionMake2D(0, y, size.width, rows), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: strip.rowBytes)
            }
        }
        return texture
    }

    /// Repair each derivative independently so an unreadable cache directory
    /// cannot prevent the other images from being written.
    func prepareThumbnailPackage(photo: MobilePhoto, catalog: [MobileStock], preview: MobilePreview?,
                                 timeZone: TimeZone, token: MobileCancellation) async throws -> (gallery: URL?, failures: [String]) {
        guard !exporting else { throw CancellationError() }
        try token.check()
        let source = photo.sourceURL
        let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false, (values?.fileSize ?? 0) > 0,
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(imageSource) > 0 else {
            return (nil, ["原文件缺失或无法读取"])
        }

        var gallery: URL?
        var failures: [String] = []
        do {
            let edited = try await prepareEditedThumbnails(photo: photo, catalog: catalog, preview: preview,
                                                           timeZone: timeZone, token: token)
            gallery = edited.gallery
            failures = edited.failures
        } catch is CancellationError { throw CancellationError() }
        catch { failures.append("成片缩略图：\(error.localizedDescription)") }

        try token.check()
        do {
            if try MobileEditorSnapshotStore.existing(for: photo, kind: .original) == nil {
                try writeOriginalSnapshot(photo: photo, token: token)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { failures.append("原图快照：\(error.localizedDescription)") }
        return (gallery, failures)
    }

    private func prepareEditedThumbnails(photo: MobilePhoto, catalog: [MobileStock], preview: MobilePreview?,
                                         timeZone: TimeZone, token: MobileCancellation) async throws -> (gallery: URL?, failures: [String]) {
        let mountedSignature = await frameSignature(for: photo.edit.pictureFrame, maximumPixelSize: 1024)
        return try autoreleasepool {
            let requestedKey = try MobileThumbnailStore.key(for: photo, timeZone: timeZone)
            var gallery = try? MobileThumbnailStore.existing(for: photo, timeZone: timeZone)
            let snapshot = try? MobileEditorSnapshotStore.existing(for: photo, timeZone: timeZone)
            #if DEBUG
            if gallery != nil { debugThumbnailCacheHits += 1 }
            #endif
            if let gallery, snapshot != nil { return (gallery, []) }

            var mountedBase: MTLTexture?
            let texture: MTLTexture
            if let preview {
                texture = preview.texture
                if photo.edit.isFrameEnabled { mountedBase = preview.baseTexture }
            }
            else if snapshot != nil, let image = MobileEditorSnapshotStore.image(for: photo, timeZone: timeZone),
                    let cached = snapshotTexture(image) { texture = cached }
            else {
                #if DEBUG
                if gallery == nil { debugThumbnailRenders += 1 }
                #endif
                let scan = try frame(photo: photo, edit: photo.edit, catalog: catalog,
                                     limit: 1536, token: token, gpuVisibleScan: true, timeZone: timeZone)
                let base = try previewTexture(scan, edit: photo.edit, token: token)
                // The gallery and the editor snapshot carry the finished,
                // mounted result; they never publish a bare inner photo.
                if let framed = try composePreviewIfNeeded(base: base, edit: photo.edit,
                                                           signatureImage: mountedSignature.image,
                                                           signatureAvailable: mountedSignature.available,
                                                           defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt),
                                                           token: token) {
                    texture = framed
                    mountedBase = base
                } else {
                    texture = base
                }
            }
            try token.check()
            guard try MobileThumbnailStore.key(for: photo) == requestedKey else { throw CancellationError() }
            var failures: [String] = []
            if gallery == nil {
                do {
                    let data = try thumbnailJPEG(texture, token: token)
                    try token.check()
                    guard try MobileThumbnailStore.key(for: photo) == requestedKey else { throw CancellationError() }
                    gallery = try MobileThumbnailStore.publish(data, for: photo, timeZone: timeZone) { _ in try token.check() }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("图库缩略图：\(error.localizedDescription)") }
            }
            if snapshot == nil {
                do { try publishEditorSnapshot(photo: photo, texture: texture, timeZone: timeZone, key: requestedKey, token: token) }
                catch is CancellationError { throw CancellationError() }
                catch { failures.append("成片快照：\(error.localizedDescription)") }
            }
            // The developed, un-mounted base lets a cold-start frame change
            // repaint without repeating the physical develop.
            if photo.edit.isFrameEnabled, let base = mountedBase,
               (try? MobileEditorSnapshotStore.existing(for: photo, kind: .frameBase, timeZone: timeZone)) == nil {
                var basePhoto = photo
                basePhoto.edit.pictureFrame = nil
                if let baseKey = try? MobileThumbnailStore.key(for: basePhoto, timeZone: timeZone) {
                    do {
                        try publishEditorSnapshot(photo: photo, texture: base, kind: .frameBase,
                                                  timeZone: timeZone, key: baseKey, token: token)
                    } catch is CancellationError { throw CancellationError() }
                    catch { failures.append("基础图快照：\(error.localizedDescription)") }
                }
            }
            return (gallery, failures)
        }
    }

    /// Uploads a remembered snapshot as a preview so opening a photo does not
    /// re-render it. The picture already carries the edit's crop/edge geometry
    /// and sRGB encoding, so it is drawn exactly like a rendered preview.
    /// The untouched picture the crop editor transforms: the geometry-reset
    /// edit rendered once at preview resolution and read back as an sRGB
    /// CGImage. Confirming writes geometry, not pixels.
    func cropSource(photo: MobilePhoto, edit: MobileEdit, catalog: [MobileStock],
                    token: MobileCancellation) throws -> CGImage {
        guard !exporting else { throw CancellationError() }
        let scan = try frame(photo: photo, edit: edit, catalog: catalog, limit: 1536,
                             token: token, gpuVisibleScan: true)
        let texture = try previewTexture(scan, edit: edit, token: token)
        let width = texture.width, height = texture.height
        guard texture.pixelFormat == .rgba8Unorm, texture.storageMode == .shared,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw failure() }
        var pixels = Data(count: width*height*4)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width*4,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width*4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { throw failure() }
        return image
    }

    func preview(fromSnapshot image: CGImage, photo: MobilePhoto) -> MobilePreview? {
        guard let texture = snapshotTexture(image) else { return nil }
        return MobilePreview(texture: texture, original: nil,
                             sourceWidth: photo.width, sourceHeight: photo.height,
                             origin: .snapshot)
    }

    /// Uploads a cached un-mounted photo as both the display and the base
    /// preview. Used when a frame change finds the developed base on disk but
    /// the current display was seeded from a framed snapshot.
    func preview(fromBaseSnapshot image: CGImage, photo: MobilePhoto) -> MobilePreview? {
        guard let texture = snapshotTexture(image) else { return nil }
        return MobilePreview(texture: texture, baseTexture: texture, original: nil,
                             sourceWidth: photo.width, sourceHeight: photo.height,
                             origin: .snapshot)
    }

    func cachedBaseTexture(from image: CGImage) -> MTLTexture? {
        snapshotTexture(image)
    }

    private func snapshotTexture(_ image: CGImage) -> MTLTexture? {
        let width = image.width, height = image.height
        guard let device, width > 0, height > 0,
              max(width, height) <= MobileEditorSnapshotStore.maximumPixelDimension,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rowBytes = width*4
        var pixels = Data(count: rowBytes*height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            // A bitmap context's rows already match the top-down preview
            // textures, so the snapshot is drawn without a flip.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: base, bytesPerRow: rowBytes)
        }
        return texture
    }

    /// Keeps the completed preview as the editor's reopen snapshot. The texture
    /// is the same sRGB-encoded preview the canvas shows, so the saved picture
    /// matches what the user last saw (film edge, geometry and crop included).
    /// The frame-base kind stores the developed photo without the mount, keyed
    /// only by the non-mount edit, so a later frame change avoids a develop.
    private func publishEditorSnapshot(photo: MobilePhoto, texture: MTLTexture,
                                       kind: MobileEditorSnapshotStore.Kind = .edited,
                                       timeZone: TimeZone, key: String,
                                       token: MobileCancellation) throws {
        try token.check()
        let data = try editorSnapshotJPEG(texture, token: token)
        try token.check()
        var keyedPhoto = photo
        if kind == .frameBase { keyedPhoto.edit.pictureFrame = nil }
        guard try MobileThumbnailStore.key(for: keyedPhoto, timeZone: timeZone) == key else {
            throw CancellationError()
        }
        try MobileEditorSnapshotStore.publish(data, for: keyedPhoto, kind: kind, timeZone: timeZone)
    }

    private func editorSnapshotJPEG(_ texture: MTLTexture, token: MobileCancellation) throws -> Data {
        guard texture.pixelFormat == .rgba8Unorm, texture.width > 0, texture.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw MobileFailure.message("预览快照格式无效。")
        }
        let rowBytes = texture.width*4
        var pixels = Data(count: rowBytes*texture.height)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: rowBytes,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: texture.width, height: texture.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw MobileFailure.message("无法读取预览快照。")
        }
        let scale = min(1, Double(MobileEditorSnapshotStore.maximumPixelDimension) /
            Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width)*scale).rounded()))
        let height = max(1, Int((Double(image.height)*scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width*4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MobileFailure.message("无法创建预览快照。")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        try token.check()
        guard let sized = context.makeImage() else { throw MobileFailure.message("无法创建预览快照。") }
        return try snapshotJPEG(sized)
    }

    private func snapshotJPEG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MobileFailure.message("无法编码预览快照。")
        }
        CGImageDestinationAddImage(destination, image,
            [kCGImageDestinationLossyCompressionQuality: 0.9, kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message("预览快照编码失败。") }
        return data as Data
    }

    private func thumbnailJPEG(_ texture: MTLTexture, token: MobileCancellation) throws -> Data {
        // Preview bytes have already been encoded to sRGB. Tag them as sRGB;
        // applying a second transfer curve here would change the gallery look.
        guard texture.pixelFormat == .rgba8Unorm, texture.width > 0, texture.height > 0,
              max(texture.width, texture.height) <= 1536,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw MobileFailure.message("缩略图预览格式无效。")
        }
        let rowBytes = texture.width*4
        var pixels = Data(count: rowBytes*texture.height)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: rowBytes,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: texture.width, height: texture.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw MobileFailure.message("无法读取缩略图预览。")
        }
        let scale = min(1, 384/Double(max(image.width,image.height)))
        let width = max(1, Int((Double(image.width)*scale).rounded()))
        let height = max(1, Int((Double(image.height)*scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width*4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MobileFailure.message("无法创建缩略图。")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        try token.check()
        let data = NSMutableData()
        guard let small = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MobileFailure.message("无法编码缩略图。")
        }
        CGImageDestinationAddImage(destination, small,
            [kCGImageDestinationLossyCompressionQuality: 0.86, kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message("缩略图编码失败。") }
        return data as Data
    }

    func export(photo: MobilePhoto, options: MobileExportOptions, catalog: [MobileStock], to destination: URL,
                token: MobileCancellation,
                diagnostics: MobileExportDiagnostics? = nil,
                status: @escaping @Sendable (MobileExportProgress) -> Void = { _ in },
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard !exporting else { throw MobileFailure.message("已有一个导出任务正在处理。") }
        // A scene that has already left the foreground must not start an
        // export: its first submission would be refused, and the user would
        // see a GPU message instead of the foreground pause the session owns.
        try gpuGate.requireForeground()
        let report = diagnostics ?? MobileExportDiagnostics()
        lastExportPixelSize = nil
        exporting = true
        // Every export starts from a clean engine. This is cheap relative to a
        // multi-second render and makes the file-backed scratch lifetime
        // explicit rather than dependent on a previous session's teardown.
        recycleEngine()
        let reporter = MobileExportProgressReporter(status: status, legacy: progress)
        exportProgress = reporter
        reporter.begin(.preparing)
        #if os(iOS) && !targetEnvironment(simulator)
        let minimumAvailable: UInt64? = Bundle.main.bundleIdentifier == nil ? nil : 256*1024*1024
        #else
        let minimumAvailable: UInt64? = nil
        #endif
        // A failed attempt keeps its own record: a retry must not overwrite
        // the failure it is retrying. A successful one keeps the established
        // `<name>.memory.json` beside the export.
        let stem = destination.deletingPathExtension()
        let metrics = ExportMemoryMetrics(label: "export",
            reportURL: stem.appendingPathExtension("memory.json"),
            failureReportURL: stem.appendingPathExtension("failure-\(String(report.taskID.prefix(8))).memory.json"),
            minAvailableBytes: minimumAvailable, diagnostics: report, onLowMemory: {
                token.cancel(reason: "设备内存紧张，导出已停止。请稍后重试。")
            })
        exportMetrics = metrics
        submitBridge.set(report)
        var completed = false
        var failureMessage: String?
        defer {
            post?.releaseExportWindow()
            submitBridge.set(nil)
            recycleEngine()
            exporting = false; exportMetrics = nil; exportProgress = nil
            metrics.finish(success: completed, error: failureMessage ?? (completed ? nil : "Export did not complete"))
        }
        do {
            closeFrame()
            let dimensions = photo.isRAW ? try MobileLibrary.rawPixelSize(photo.sourceURL) : (width: photo.width, height: photo.height)
            let scan = try exportScan(photo: photo, dimensions: dimensions, options: options, catalog: catalog, token: token)
            // The developed frame the engine actually worked on, before the
            // output geometry is applied. A report without this cannot tell a
            // cropped export from a reduced-decode one.
            report.noteRenderSize(width: scan.width, height: scan.height)
            guard let post else { throw failure() }
            // The scan file is now independent. Release the full source/negative
            // session before output conversion or JPEG encoding starts.
            closeFrame()
            let format: NativeExportFormat = switch options.format { case .jpeg: .jpeg; case .heif: .heif; case .png: .png; case .tiff: .tiff16 }
            // A frame widens the finished canvas; the last-edge option caps the
            // framed result, so it is solved against the inner photo. Closed
            // frames keep the established unframed geometry untouched.
            let nativeInner = post.dimensions(width: scan.width, height: scan.height,
                                              edit: photo.edit, longEdge: nil)
            // An unknown stable preset identity must never silently export as
            // an unframed photo: keep the stored identity and tell the user.
            if photo.edit.pictureFrame?.enabled == true,
               !MobileFramePlanBuilder.isKnownPreset(photo.edit.pictureFrame) {
                throw MobileFailure.message("此画框需要更新版本或重新选择，无法导出。")
            }
            let signature = await frameSignature(for: photo.edit.pictureFrame, maximumPixelSize: 4096)
            // A referenced PNG mark that cannot be read must fail this item
            // instead of silently publishing an unsigned photo.
            if photo.edit.pictureFrame?.signature.kind == .png, !signature.available {
                throw MobileFailure.message("签名文件不可用，请重新选择或移除签名后再导出。")
            }
            var framedPlan: MobileFrameCompositionPlan?
            var framedSolution: MobileFrameLayoutSolver.Solution?
            let size: (width: Int, height: Int)
            if let plan = framePlan(for: photo.edit, photoPixelWidth: nativeInner.width,
                                    photoPixelHeight: nativeInner.height,
                                    signatureAvailable: signature.available,
                                    defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt)) {
                let nativeLongEdge = max(nativeInner.width, nativeInner.height)
                if let limit = options.longEdge.map({ max(1, $0) }) {
                    framedSolution = MobileFrameLayoutSolver.solve(
                        nativeLongEdge: nativeLongEdge, limit: limit, designLayout: plan.design) { candidate in
                            post.dimensions(width: scan.width, height: scan.height,
                                            edit: photo.edit, longEdge: candidate)
                        }
                    guard let solution = framedSolution else {
                        throw MobileFailure.message("所选长边放不下这个画框，请选择更大的尺寸或减少留白。")
                    }
                    size = (solution.pixelLayout.canvasWidth, solution.pixelLayout.canvasHeight)
                } else {
                    let layout = MobileFramePixelLayout(design: plan.design,
                                                        photoWidth: nativeInner.width,
                                                        photoHeight: nativeInner.height)
                    framedSolution = MobileFrameLayoutSolver.Solution(
                        requestedInnerLongEdge: nativeLongEdge,
                        innerWidth: nativeInner.width, innerHeight: nativeInner.height,
                        pixelLayout: layout)
                    size = (layout.canvasWidth, layout.canvasHeight)
                }
                framedPlan = plan
            } else {
                size = post.dimensions(width: scan.width, height: scan.height,
                                       edit: photo.edit, longEdge: options.longEdge)
            }
            lastExportPixelSize = size
            report.noteOutputSize(width: size.width, height: size.height)
            let descriptor = ExportRasterDescriptor(width: size.width, height: size.height,
                pixelLayout: format == .tiff16 ? .rgb16LittleEndian : .rgba8,
                iccProfile: try MobileColourTransform.iccProfile(for: options.colorSpace))
            metrics.beginPhase("gpu_output_and_encoding")
            let reportStatus: @Sendable (ExportWriter.Update) -> Void = { update in
                switch update.stage {
                case .preparingPixels:
                    if let done = update.completedRows, let total = update.totalRows {
                        reporter.rows(.processing, completed: done, total: total)
                    } else { reporter.begin(.processing) }
                case .encoding:
                    if let done = update.completedRows, let total = update.totalRows {
                        reporter.rows(.encoding, completed: done, total: total)
                    } else { reporter.begin(.encoding) }
                case .finalizing:
                    reporter.begin(format == .heif || format == .png ? .encoding : .writing)
                case .committing:
                    reporter.begin(.writing)
                }
            }
            let result: URL
            if let plan = framedPlan, let solution = framedSolution {
                result = try await ExportWriter.write(descriptor: descriptor, to: destination,
                    format: format, quality: options.quality,
                    checkCancellation: { try token.check() },
                    readRows: { [self] y, rows in
                        try await self.outputFramedStrip(scan: scan, photo: photo, options: options,
                                                         plan: plan, solution: solution,
                                                         signatureImage: signature.image,
                                                         y: y, rows: rows, token: token)
                    }, status: reportStatus)
            } else {
                result = try await ExportWriter.write(descriptor: descriptor, to: destination,
                    format: format, quality: options.quality,
                    checkCancellation: { try token.check() },
                    readRows: { [self] y, rows in
                        try await self.outputStrip(scan: scan, photo: photo, options: options, y: y, rows: rows, token: token)
                    }, status: reportStatus)
            }
            metrics.endPhase("gpu_output_and_encoding")
            completed = true
            // This is file publication only. PhotoKit completion belongs to the
            // session, which may still need permission and a successful save.
            reporter.complete()
            return result
        } catch {
            failureMessage = error.localizedDescription
            if error is CancellationError {
                // The pause is a scene decision, not a failure; the report
                // records it separately so a support read does not mistake it
                // for a driver rejection.
                if !gpuGate.isForeground {
                    report.noteInterruption(cause: "background",
                        detail: "GPU admission closed during export (token=\(token.isCancelled ? "cancelled" : "live"))")
                }
            } else {
                report.noteFailure(error)
            }
            throw error
        }
    }

    /// The size option caps the finished crop. Develop enough source pixels
    /// to reach that cap, still allowing smaller working rasters for exports.
    private func exportScan(photo: MobilePhoto, dimensions: (width: Int, height: Int),
                            options: MobileExportOptions, catalog: [MobileStock],
                            token: MobileCancellation) throws -> MobileScan {
        let framed = exportFrameSize(dimensions, edit: photo.edit)
        // RAW applies its scale factor before gate framing. Raster images
        // are scaled after it, so the gate's long edge is the right basis.
        let native = photo.isRAW ? dimensions : framed
        let decodeLongEdge = max(1, max(native.width, native.height))
        if let outputLimit = options.longEdge.map({ max(1, $0) }),
           let decodeLimit = exportDecodeLimit(framed: framed, decodeLongEdge: decodeLongEdge,
                                               edit: photo.edit, outputLimit: outputLimit) {
            let reduced = try renderExportScan(photo: photo, dimensions: dimensions, framed: framed,
                                               decodeLongEdge: decodeLongEdge, options: options,
                                               catalog: catalog, decodeLimit: decodeLimit, token: token)
            let cropped = MobileGeometry.plan(width: reduced.width, height: reduced.height,
                                              edit: photo.edit, longEdge: nil)
            if max(cropped.width, cropped.height) >= outputLimit { return reduced }
            // RAW scaling and the film border can round differently from the
            // estimate. Release the trial scan before admitting the native one.
            closeFrame()
        }
        return try renderExportScan(photo: photo, dimensions: dimensions, framed: framed,
                                    decodeLongEdge: decodeLongEdge, options: options, catalog: catalog,
                                    decodeLimit: nil, token: token)
    }

    private func exportFrameSize(_ dimensions: (width: Int, height: Int), edit: MobileEdit) -> (width: Int, height: Int) {
        guard edit.edgeEnabled else { return dimensions }
        let framing = MobileGeometry.plan(width: dimensions.width, height: dimensions.height,
                                         edit: edit.gateFramingEdit, longEdge: nil)
        let gate = edit.orientedGateAspect(turnedPortrait: framing.canvasHeight > framing.canvasWidth)
        let fitted = MobileGeometry.plan(width: framing.width, height: framing.height, aspect: gate)
        // The exact border dimensions come from the engine and are checked
        // on the returned scan. This size estimates the developed frame.
        return (fitted.width, fitted.height)
    }

    private func exportDecodeLimit(framed: (width: Int, height: Int), decodeLongEdge: Int,
                                   edit: MobileEdit, outputLimit: Int) -> Int? {
        guard outputLimit < decodeLongEdge else { return nil }
        let crop = MobileGeometry.plan(width: framed.width, height: framed.height, edit: edit, longEdge: nil)
        let cropLongEdge = max(crop.canvasWidth * crop.cropRect.width, crop.canvasHeight * crop.cropRect.height)
        // Allow for integer rounding of the scaled decoder extent.
        let minimumDecodableEdge = Double(decodeLongEdge) / Double(max(1, min(framed.width, framed.height)))
        let needed = max(Double(outputLimit) * Double(decodeLongEdge) / max(1, cropLongEdge),
                         minimumDecodableEdge).rounded(.up) + 2
        return needed < Double(decodeLongEdge) ? Int(needed) : nil
    }

    private func renderExportScan(photo: MobilePhoto, dimensions: (width: Int, height: Int),
                                  framed: (width: Int, height: Int), decodeLongEdge: Int,
                                  options: MobileExportOptions, catalog: [MobileStock], decodeLimit: Int?,
                                  token: MobileCancellation) throws -> MobileScan {
        try token.check()
        let scale = decodeLimit.map { Double($0) / Double(decodeLongEdge) } ?? 1
        // Core Image takes the integral gate rectangle before reduction.
        let gateAllowance = photo.edit.edgeEnabled ? 2 : 0
        let width = max(1, Int((Double(framed.width) * scale).rounded(.up))) + gateAllowance
        let height = max(1, Int((Double(framed.height) * scale).rounded(.up))) + gateAllowance
        let plan = MobileMemoryPolicy.plan(width: width, height: height, raw: photo.isRAW, edge: photo.edit.edgeEnabled,
                                           format: options.format, available: availableMemory(),
                                           originalWidth: dimensions.width, originalHeight: dimensions.height,
                                           reducedDecode: decodeLimit != nil, fileBackedExport: true)
        try admit(plan, fullResolution: decodeLimit == nil)
        let capacity = try MobileLibrary.scratch.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard capacity > 0, UInt64(capacity) > plan.diskBytes else { throw MobileFailure.message("磁盘空间不足，无法安全暂存此照片的导出。") }
        return try frame(photo: photo, edit: photo.edit, catalog: catalog, limit: decodeLimit,
                         token: token, gpuVisibleScan: false, fileBackedExport: true)
    }

    private func outputStrip(scan: MobileScan, photo: MobilePhoto, options: MobileExportOptions, y: Int, rows: Int, token: MobileCancellation) throws -> ExportStrip {
        try token.check()
        try gpuGate.requireForeground()
        guard let post else { throw failure() }
        return try post.renderWindow(source: scan.raster, width: scan.width, height: scan.height,
            edit: photo.edit, colorSpace: options.colorSpace,
            format: options.format, y: y, rows: rows, longEdge: options.longEdge)
    }
}

// MARK: - Picture-frame composition

extension MobileRenderer {
    /// Decodes the photo's personal PNG signature once per render. Returns a
    /// nil image when the mount has no PNG mark; available == false only when a
    /// referenced asset exists but cannot be read.
    private func frameSignature(for settings: MobileFrameSettings?,
                                maximumPixelSize: Int) async -> (image: CGImage?, available: Bool) {
        guard let signature = settings?.signature, signature.kind == .png,
              let asset = signature.png else { return (nil, true) }
        do {
            let decoded = try await signatureStore.decodedImage(for: asset,
                                                                maximumPixelSize: maximumPixelSize)
            return (decoded.image, true)
        } catch {
            return (nil, false)
        }
    }

    private func framePlan(for edit: MobileEdit, photoPixelWidth: Int, photoPixelHeight: Int,
                           signatureAvailable: Bool,
                           defaultYear: String? = nil) -> MobileFrameCompositionPlan? {
        MobileFramePlanBuilder.plan(settings: edit.pictureFrame,
                                    photoPixelWidth: photoPixelWidth,
                                    photoPixelHeight: photoPixelHeight,
                                    signatureAvailable: signatureAvailable,
                                    defaultYear: defaultYear)
    }

    /// Reads a completed sRGB preview texture back as a CGImage. The shared
    /// storage mode is what makes the readback legal without a command buffer.
    private func textureImage(_ texture: MTLTexture) -> CGImage? {
        guard texture.pixelFormat == .rgba8Unorm, texture.storageMode == .shared,
              texture.width > 0, texture.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = texture.width, height = texture.height
        let rowBytes = width * 4
        guard rowBytes <= Int.max / max(1, height) else { return nil }
        var pixels = Data(count: rowBytes * height)
        pixels.withUnsafeMutableBytes {
            guard let base = $0.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: rowBytes,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    private func uploadTexture(_ image: CGImage, token: MobileCancellation) throws -> MTLTexture {
        guard let device, image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw MobileFailure.message("无法创建画框预览纹理。")
        }
        let width = image.width, height = image.height
        let rowBytes = width * 4
        guard rowBytes <= Int.max / height else { throw MobileFailure.message("画框预览尺寸无效。") }
        var pixels = Data(count: rowBytes * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw MobileFailure.message("无法生成画框预览。") }
        try token.check()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MobileFailure.message("无法创建画框预览纹理。")
        }
        pixels.withUnsafeBytes {
            guard let base = $0.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: base, bytesPerRow: rowBytes)
        }
        return texture
    }

    /// Paints the mount over the developed base texture. Returns nil when the
    /// photo has no active mount, so the caller keeps the base pixels untouched.
    private func composePreviewIfNeeded(base: MTLTexture, edit: MobileEdit,
                                        signatureImage: CGImage?, signatureAvailable: Bool,
                                        defaultYear: String? = nil,
                                        token: MobileCancellation) throws -> MTLTexture? {
        guard let plan = framePlan(for: edit, photoPixelWidth: base.width,
                                   photoPixelHeight: base.height,
                                   signatureAvailable: signatureAvailable,
                                   defaultYear: defaultYear) else { return nil }
        let inner = MobileFrameLayoutSolver.previewInnerSize(designLayout: plan.design, limit: 1536,
                                                             nativePhotoWidth: base.width,
                                                             nativePhotoHeight: base.height)
        guard inner.width > 0, inner.height > 0, inner.width <= base.width,
              inner.height <= base.height else { return nil }
        try token.check()
        let pixel = MobileFramePixelLayout(design: plan.design, photoWidth: inner.width,
                                           photoHeight: inner.height)
        guard let context = MobileFrameCompositor.makeContext(width: pixel.canvasWidth,
                                                              height: pixel.canvasHeight,
                                                              sixteenBit: false),
              let baseImage = textureImage(base) else {
            throw MobileFailure.message("无法创建画框预览。")
        }
        MobileFrameCompositor.drawDecorations(plan: plan, pixel: pixel,
                                              signatureImage: signatureImage,
                                              in: context, rowRange: 0..<pixel.canvasHeight)
        MobileFrameCompositor.drawInnerImage(image: baseImage, plan: plan, pixel: pixel, in: context)
        try token.check()
        guard let image = context.makeImage() else {
            throw MobileFailure.message("无法生成画框预览。")
        }
        return try uploadTexture(image, token: token)
    }

    /// One finished export strip: mount decorations for the requested rows
    /// followed by the exact inner photo rows the post-processor renders for
    /// that range. No full-canvas bitmap is ever allocated.
    private func outputFramedStrip(scan: MobileScan, photo: MobilePhoto,
                                   options: MobileExportOptions,
                                   plan: MobileFrameCompositionPlan,
                                   solution: MobileFrameLayoutSolver.Solution,
                                   signatureImage: CGImage?, y: Int, rows: Int,
                                   token: MobileCancellation) throws -> ExportStrip {
        try token.check()
        try gpuGate.requireForeground()
        guard let post else { throw failure() }
        let pixel = solution.pixelLayout
        guard y >= 0, rows > 0, rows <= 64, y < pixel.canvasHeight,
              rows <= pixel.canvasHeight - y else {
            throw MobileFailure.message("画框导出条带越界。")
        }
        let layout: ExportPixelLayout = options.format == .tiff ? .rgb16LittleEndian : .rgba8
        let bytesPerPixel = layout.bytesPerPixel
        // TIFF16 keeps decorations above 8 bits too when the platform can make
        // a 16-bit sRGB context. drawDecorations requires a makeContext buffer;
        // drawing that image into the target colour space is a separate step.
        let highPrecisionDecorations = layout == .rgb16LittleEndian
            && MobileFrameCompositor.supportsSixteenBitBitmapContext
        guard let decorContext = MobileFrameCompositor.makeContext(width: pixel.canvasWidth,
                                                                   height: rows,
                                                                   sixteenBit: highPrecisionDecorations) else {
            throw MobileFailure.message("无法创建画框导出条带。")
        }
        MobileFrameCompositor.drawDecorations(plan: plan, pixel: pixel,
                                              signatureImage: signatureImage,
                                              in: decorContext, rowRange: y..<(y + rows))
        guard let decorImage = decorContext.makeImage() else {
            throw MobileFailure.message("无法生成画框导出条带。")
        }
        let space = try MobileColourTransform.colorSpace(for: options.colorSpace)
        let first = max(y, pixel.photoY)
        let end = min(y + rows, pixel.photoY + pixel.photoHeight)
        let overlapRows = max(0, end - first)
        let innerStrip: ExportStrip?
        if overlapRows > 0 {
            try token.check()
            let innerY = first - pixel.photoY
            let innerLongEdge = options.longEdge == nil ? nil : solution.requestedInnerLongEdge
            let strip = try post.renderWindow(source: scan.raster, width: scan.width,
                                              height: scan.height, edit: photo.edit,
                                              colorSpace: options.colorSpace,
                                              format: options.format, y: innerY,
                                              rows: overlapRows, longEdge: innerLongEdge)
            guard strip.y == innerY, strip.rows == overlapRows,
                  strip.rowBytes >= pixel.photoWidth * bytesPerPixel,
                  strip.data.count >= strip.rowBytes * overlapRows else {
                throw MobileFailure.message("画框导出内图条带不完整。")
            }
            innerStrip = strip
        } else {
            innerStrip = nil
        }
        let rowOffset = first - y
        let data: Data?
        if layout == .rgb16LittleEndian, let sixteen = makeFramedContext(
            width: pixel.canvasWidth, height: rows, sixteenBit: true, space: space) {
            draw(decorImage, into: sixteen, width: pixel.canvasWidth, height: rows)
            if let strip = innerStrip, let innerY = innerStripY(strip: strip, pixel: pixel) {
                try token.check()
                copySixteenBit(strip: strip, into: sixteen, pixel: pixel,
                               rowOffset: rowOffset, innerRow: innerY)
            }
            data = MobileFrameCompositor.packedRows(from: sixteen, width: pixel.canvasWidth,
                                                    rows: rows, layout: layout)
        } else if let eight = makeFramedContext(width: pixel.canvasWidth, height: rows,
                                                sixteenBit: false, space: space) {
            draw(decorImage, into: eight, width: pixel.canvasWidth, height: rows)
            if layout == .rgba8 {
                if let strip = innerStrip, let innerY = innerStripY(strip: strip, pixel: pixel) {
                    try token.check()
                    copyEightBit(strip: strip, into: eight, pixel: pixel,
                                 rowOffset: rowOffset, innerRow: innerY)
                }
                data = MobileFrameCompositor.packedRows(from: eight, width: pixel.canvasWidth,
                                                        rows: rows, layout: layout)
            } else {
                // 16-bit context unavailable: decorations open at 8 bits and
                // widen here; the photograph keeps its own 16-bit samples when
                // the inner strip is merged below.
                guard var widened = MobileFrameCompositor.packedRows(from: eight,
                                                                     width: pixel.canvasWidth,
                                                                     rows: rows, layout: layout) else {
                    throw MobileFailure.message("无法打包画框导出条带。")
                }
                if let strip = innerStrip, let innerY = innerStripY(strip: strip, pixel: pixel) {
                    try token.check()
                    mergeSixteenBit(strip: strip, into: &widened, pixel: pixel,
                                    rowOffset: rowOffset, innerRow: innerY)
                }
                data = widened
            }
        } else {
            throw MobileFailure.message("无法创建画框导出条带。")
        }
        try token.check()
        guard let data, data.count == pixel.canvasWidth * rows * bytesPerPixel else {
            throw MobileFailure.message("画框导出条带长度不符。")
        }
        return ExportStrip(y: y, rows: rows, rowBytes: pixel.canvasWidth * bytesPerPixel, data: data)
    }

    private func innerStripY(strip: ExportStrip, pixel: MobileFramePixelLayout) -> Int? {
        _ = pixel
        return strip.y
    }

    /// A bitmap context for one strip in the requested output colour space.
    /// The CTM is flipped once so callers draw in top-left pixel coordinates.
    private func makeFramedContext(width: Int, height: Int, sixteenBit: Bool,
                                   space: CGColorSpace) -> CGContext? {
        guard width > 0, height > 0, width <= 65535, height <= 65535,
              !width.multipliedReportingOverflow(by: height).overflow else { return nil }
        let bits = sixteenBit ? 16 : 8
        let bytesPerPixel = bits / 8 * 4
        let rowBytes = width * bytesPerPixel
        let info: CGBitmapInfo
        if sixteenBit {
            info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue)
        } else {
            info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: bits, bytesPerRow: rowBytes,
                                      space: space, bitmapInfo: info.rawValue) else { return nil }
        context.setShouldAntialias(true)
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        return context
    }

    private func draw(_ image: CGImage, into context: CGContext, width: Int, height: Int) {
        guard image.width > 0, image.height > 0, width > 0, height > 0 else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / CGFloat(image.width),
                        y: -CGFloat(height) / CGFloat(image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.restoreGState()
    }

    private func copyEightBit(strip: ExportStrip, into context: CGContext,
                              pixel: MobileFramePixelLayout, rowOffset: Int, innerRow: Int) {
        guard let base = context.data, innerRow >= 0, innerRow + strip.rows <= pixel.photoHeight,
              rowOffset >= 0, rowOffset + strip.rows <= context.height else { return }
        let destinationRowBytes = context.bytesPerRow
        strip.data.withUnsafeBytes { raw in
            guard let source = raw.baseAddress else { return }
            for row in 0..<strip.rows {
                let target = base.advanced(by: (rowOffset + row) * destinationRowBytes
                    + pixel.photoX * 4)
                let origin = source.advanced(by: row * strip.rowBytes)
                target.copyMemory(from: origin, byteCount: pixel.photoWidth * 4)
            }
        }
    }

    /// Converts an RGB16 inner strip into the RGBA16 context buffer (alpha is
    /// fully opaque; the photograph keeps all sixteen bits per component).
    private func copySixteenBit(strip: ExportStrip, into context: CGContext,
                                pixel: MobileFramePixelLayout, rowOffset: Int, innerRow: Int) {
        guard let base = context.data, innerRow >= 0, innerRow + strip.rows <= pixel.photoHeight,
              rowOffset >= 0, rowOffset + strip.rows <= context.height else { return }
        let destinationRowBytes = context.bytesPerRow
        strip.data.withUnsafeBytes { raw in
            guard let source = raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  let targetBase = base.assumingMemoryBound(to: UInt8.self) as UnsafeMutablePointer<UInt8>? else { return }
            for row in 0..<strip.rows {
                let sourceRow = source.advanced(by: row * strip.rowBytes)
                let targetRow = targetBase.advanced(by: (rowOffset + row) * destinationRowBytes)
                for column in 0..<pixel.photoWidth {
                    let target = targetRow.advanced(by: (pixel.photoX + column) * 8)
                    let origin = sourceRow.advanced(by: column * 6)
                    target[0] = origin[0]; target[1] = origin[1]
                    target[2] = origin[2]; target[3] = origin[3]
                    target[4] = origin[4]; target[5] = origin[5]
                    target[6] = 0xFF; target[7] = 0xFF
                }
            }
        }
    }

    /// Merges an RGB16 inner strip into an already packed RGB16 strip. Used only
    /// when this platform refuses a 16-bit bitmap context.
    private func mergeSixteenBit(strip: ExportStrip, into data: inout Data,
                                 pixel: MobileFramePixelLayout, rowOffset: Int, innerRow: Int) {
        guard innerRow >= 0, innerRow + strip.rows <= pixel.photoHeight,
              rowOffset >= 0, rowOffset + strip.rows <= pixel.canvasHeight else { return }
        let destinationRowBytes = pixel.canvasWidth * 6
        data.withUnsafeMutableBytes { raw in
            guard let destination = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            strip.data.withUnsafeBytes { sourceRaw in
                guard let source = sourceRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for row in 0..<strip.rows {
                    let targetRow = destination.advanced(by: (rowOffset + row) * destinationRowBytes)
                    let sourceRow = source.advanced(by: row * strip.rowBytes)
                    targetRow.advanced(by: pixel.photoX * 6).update(from: sourceRow,
                                                                  count: pixel.photoWidth * 6)
                }
            }
        }
    }
}

