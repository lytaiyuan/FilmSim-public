#if DEBUG
import SwiftUI
import Foundation
import Metal
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

private struct ThumbnailExperimentManifest: Codable, Sendable {
    let photoID: UUID
    let sourceSHA256: String
    let protectedFingerprint: String
    let baseline: MobileEdit
    var lastStage: String? = nil
    var lastKey: String? = nil
    var lastJPEGHash: String? = nil
    var lastModification: Date? = nil
    var fixedOriginal: ThumbnailCachedImage? = nil
}

private struct ThumbnailCachedImage: Codable, Equatable, Sendable {
    let path: String
    let sha256: String
    let modification: Date?
    let width: Int
    let height: Int
}

private struct ThumbnailEditorCacheAudit: Codable, Sendable {
    let original: ThumbnailCachedImage
    let edited: ThumbnailCachedImage
}

private struct ThumbnailPixelAudit: Codable, Sendable {
    let stage: String
    let key: String
    let displayURL: String
    let expectedURL: String
    let referenceURL: String
    let jpegSHA256: String
    let referenceRGBSHA256: String
    let jpegModification: Date?
    let width: Int
    let height: Int
    let canvasWidth: Int
    let canvasHeight: Int
    let aspectMatches: Bool
    let rgbMeanAbsoluteError: Double
    let rgb95thError: Double
    let channelDifference: Double
    let baselineRGBMeanError: Double?
    let sourceIntact: Bool
    let protectedLibraryIntact: Bool
    let passed: Bool
}

private struct ThumbnailExperimentFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Actual gallery cells and an independent reference from the completed canvas
/// are visible together. Only this named Simulator library can be modified.
@MainActor
struct ThumbnailExperimentView: View {
    @State private var session: MobileSession?
    @State private var manifest: ThumbnailExperimentManifest?
    @State private var root: URL?
    @State private var protectedLibrary: URL?
    @State private var filter: MobileLibraryFilter = .all
    @State private var stage = "opening"
    @State private var started = false
    @State private var ready = false
    @State private var working = false
    @State private var errorMessage: String?
    @State private var audit: ThumbnailPixelAudit?
    @State private var rapidKeys: [String] = []
    @State private var reusedDiskBeforeSelect = false
    /// The session already published the edited thumbnail on disk before the
    /// first cell asked for one: a relaunch must not show the import preview.
    @State private var publishedBeforePrepare = false
    @State private var diskRendersBeforeSelect = 0
    @State private var diskHitsBeforeSelect = 0
    @State private var initialRendersBeforeSelect = 0
    @State private var repairedBeforeGalleryOrSelection = false
    @State private var editorCaches: ThumbnailEditorCacheAudit?
    @State private var baselineReference: URL?

    private var testsColdStartRepair: Bool {
        ProcessInfo.processInfo.arguments.contains("--thumbnail-cold-start-repair")
    }

    var body: some View {
        #if targetEnvironment(simulator)
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if let session {
                    PhotoLibraryView(session: session, filter: $filter,
                        onImport: {}, onCapture: {}, onOpen: { _ in }, onCopy: {}, onExport: {}, onExportOriginal: { _ in }, onSettings: {}, onDelete: { _ in })
                    HStack(alignment: .center, spacing: 16) {
                        referenceTile(width: max(60, (geometry.size.width - 6) / 3))
                        VStack(spacing: 10) {
                            HStack {
                                Button("黑白裁切旋转") { change("edited") { applyEdited() } }
                                    .accessibilityIdentifier("thumbnail-apply-edited")
                                Button("撤销") { change("undo") { session.undo() } }
                                    .disabled(!session.canUndo).accessibilityIdentifier("thumbnail-undo")
                            }
                            HStack {
                                Button("快速连续调整") { Task { await rapidEdits() } }
                                    .accessibilityIdentifier("thumbnail-rapid-edits")
                                Button("重置") { change("reset") {
                                    session.resetCurrentEdit()
                                    session.updateEdit { $0.grainActive = false; $0.glareActive = false }
                                } }
                                .accessibilityIdentifier("thumbnail-reset")
                            }
                            Text(errorMessage ?? (working ? "正在生成并核验缩略图" : "实际图库缩略图与画面参考"))
                                .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 11)).frame(maxWidth: .infinity)
                        .disabled(!ready || working)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 10)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(errorMessage ?? "正在准备隔离缩略图回归").font(.system(size: 13))
                    }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(MobileTheme.background)
        }
        .foregroundStyle(MobileTheme.text).tint(MobileTheme.accent).preferredColorScheme(.dark)
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("编辑缩略图回归状态")
                .accessibilityValue(snapshot())
                .accessibilityIdentifier("thumbnail-experiment-state")
                .allowsHitTesting(false)
        }
        .task { await open() }
        #else
        Text("缩略图回归仅限模拟器")
        #endif
    }

    private func referenceTile(width: CGFloat) -> some View {
        VStack(spacing: 5) {
            Color.clear.aspectRatio(0.86, contentMode: .fit)
                .overlay {
                    if let audit { PhotoThumbnail(url: URL(fileURLWithPath: audit.referenceURL)) }
                    else { MobileTheme.raised }
                }
                .frame(width: width, height: width / 0.86).clipped()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("实际编辑画面参考")
                .accessibilityIdentifier("thumbnail-reference-tile")
            Text("实际画面参考").font(.system(size: 10)).foregroundStyle(MobileTheme.secondary)
        }
    }

    private func open() async {
        #if targetEnvironment(simulator)
        guard !started else { return }; started = true; working = true
        defer { working = false }
        do {
            let args = ProcessInfo.processInfo.arguments
            guard let flag = args.firstIndex(of: "--filmsim-thumbnail-experiment"), flag + 1 < args.count else {
                throw ThumbnailExperimentFailure("缺少隔离缩略图目录")
            }
            let name = args[flag + 1], prefix = "FilmSimThumbnailExperiment-"
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"), name.hasPrefix(prefix),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  !name.contains("/"), !name.contains("..") else {
                throw ThumbnailExperimentFailure("缩略图回归只能使用模拟器隔离目录")
            }
            let root = documents.appendingPathComponent(name, isDirectory: true)
            guard MobileLibrary.folder.standardizedFileURL == root.appendingPathComponent("Library", isDirectory: true).standardizedFileURL else {
                throw ThumbnailExperimentFailure("生产图库没有切换到隔离缩略图目录")
            }
            self.root = root
            let normal = documents.appendingPathComponent("FilmSim", isDirectory: true)
            protectedLibrary = normal
            let testRepair = testsColdStartRepair
            let fixtureSource: URL?
            if testRepair, let index = args.firstIndex(of: "--thumbnail-cold-start-fixture") {
                guard index + 1 < args.count,
                      UUID(uuidString: args[index + 1]) != nil else {
                    throw ThumbnailExperimentFailure("冷启动回归原片目录标识无效")
                }
                let fixtureFolder = documents.appendingPathComponent(prefix + args[index + 1], isDirectory: true)
                fixtureSource = fixtureFolder.appendingPathComponent("Fixtures/source.dng")
            } else { fixtureSource = nil }
            let existing = try await Task.detached(priority: .utility) { () throws -> ThumbnailExperimentManifest? in
                if let fixtureSource { try ThumbnailExperimentDisk.copyFixture(fixtureSource, root: root) }
                let existing = try ThumbnailExperimentDisk.prepare(root: root, normal: normal)
                if existing == nil, testRepair {
                    return try ThumbnailExperimentDisk.seedDamagedCaches(root: root, normal: normal)
                }
                return existing
            }.value
            let waitForRepair = testRepair && existing?.lastStage == nil
            let model = MobileSession()
            // Keep the grid unmounted until the cold-start worker repairs the
            // files. No cell can accidentally request the seeded photo.
            if !waitForRepair { session = model }
            for _ in 0..<2000 {
                if model.libraryReady { break }
                if let message = model.error { throw ThumbnailExperimentFailure(message) }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.libraryReady else { throw ThumbnailExperimentFailure("隔离图库读取超时") }
            if waitForRepair, var existing {
                guard let photo = model.photos.first(where: { $0.id == existing.photoID }) else {
                    throw ThumbnailExperimentFailure("冷启动修复照片未从隔离图库载入")
                }
                let expected = try MobileThumbnailStore.url(for: photo)
                let caches = try await waitForEditorCaches(photo) { model.thumbnailURL(for: photo) == expected }
                let originalAspect = Double(caches.original.width) / Double(caches.original.height)
                let sourceAspect = Double(photo.width) / Double(photo.height)
                guard model.selection == nil, model.preview == nil, abs(originalAspect - sourceAspect) < 0.015 else {
                    throw ThumbnailExperimentFailure("冷启动应在没有图库和编辑页请求时修复三类缓存，并保留原片比例")
                }
                repairedBeforeGalleryOrSelection = true
                existing.fixedOriginal = caches.original
                manifest = existing
                session = model
                stage = "baseline"
            } else if let existing {
                guard let photo = model.photos.first(where: { $0.id == existing.photoID }) else {
                    throw ThumbnailExperimentFailure("持久化照片记录缺失")
                }
                manifest = existing
                publishedBeforePrepare = (try? MobileThumbnailStore.url(for: photo)) == model.thumbnailURL(for: photo)
                // A cache hit is established before selecting or asking for a
                // canvas render. The later pixel reference is a separate check.
                await model.prepareThumbnail(id: photo.id)
                diskRendersBeforeSelect = await model.renderer.debugThumbnailRenders
                diskHitsBeforeSelect = await model.renderer.debugThumbnailCacheHits
                if let url = try MobileThumbnailStore.existing(for: photo),
                   model.thumbnailURL(for: photo) == url {
                    let hash = try ThumbnailExperimentDisk.hash(url)
                    let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    reusedDiskBeforeSelect = existing.lastKey == model.thumbnailKey(for: photo) &&
                        existing.lastJPEGHash == hash && existing.lastModification == modified
                }
                stage = "reloaded"
            } else {
                guard model.photos.isEmpty else { throw ThumbnailExperimentFailure("新回归目录含未知照片") }
                let source = root.appendingPathComponent("Fixtures/source.dng")
                await model.importURLs([source])
                if let message = model.error { throw ThumbnailExperimentFailure(message) }
                guard model.photos.count == 1 else { throw ThumbnailExperimentFailure("回归原片导入失败") }
                var baseline = MobileEdit(); baseline.grainActive = false; baseline.glareActive = false
                model.photos[0].edit = baseline
                try await model.renderer.persist(model.photos)
                let importedID = model.photos[0].id
                let initialEdit = baseline
                let value = try await Task.detached(priority: .utility) {
                    ThumbnailExperimentManifest(photoID: importedID,
                        sourceSHA256: try ThumbnailExperimentDisk.hash(source),
                        protectedFingerprint: try ThumbnailExperimentDisk.fingerprint(normal), baseline: initialEdit)
                }.value
                manifest = value
                stage = "baseline"
                // The gallery must work before a photo has ever been opened
                // in the editor. This deliberately exercises the renderer's
                // dedicated thumbnail path with no accepted preview to reuse.
                await model.prepareThumbnail(id: importedID)
                let photo = model.photos[0]
                let expected = try MobileThumbnailStore.url(for: photo)
                guard model.thumbnailURL(for: photo) == expected,
                      try MobileThumbnailStore.existing(for: photo) != nil else {
                    throw ThumbnailExperimentFailure("尚未打开编辑时，图库无法生成当前缩略图")
                }
                initialRendersBeforeSelect = await model.renderer.debugThumbnailRenders
            }
            guard let id = manifest?.photoID else { throw ThumbnailExperimentFailure("回归照片标识缺失") }
            model.select(id)
            try await settleAndAudit()
            ready = true
        } catch { errorMessage = error.localizedDescription }
        #endif
    }

    private func applyEdited() {
        guard let session, let manifest else { return }
        var edit = manifest.baseline
        edit.filmStock = "ilford_hp5_plus_400"
        edit.printStock = session.catalog.first { $0.id == edit.filmStock }?.targetPrint ?? edit.printStock
        edit.cropX = 0.08; edit.cropY = 0.16; edit.cropWidth = 0.82; edit.cropHeight = 0.40
        edit.quarterTurns = 1; edit.flipHorizontal = true
        edit.postExposure = -0.45; edit.contrast = 0.5; edit.vignette = 0.7
        edit.curves = .soft
        if testsColdStartRepair {
            edit.cameraAsShot = false; edit.cameraTemperature = 3800; edit.cameraTint = 20
        }
        session.updateEdit { $0 = edit }
    }

    private func change(_ next: String, action: @escaping @MainActor () -> Void) {
        guard ready, !working else { return }
        working = true; errorMessage = nil; audit = nil; stage = next
        action()
        Task {
            defer { working = false }
            do { try await settleAndAudit() }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func rapidEdits() async {
        guard ready, !working, let session, let manifest else { return }
        working = true; errorMessage = nil; audit = nil; rapidKeys = []; stage = "rapid"
        defer { working = false }
        do {
            applyEdited()
            session.updateEdit { $0.filmExposure = 0.35 }
            if let photo = session.currentPhoto { rapidKeys.append(session.thumbnailKey(for: photo)) }
            let obsolete = Task { await session.prepareThumbnail(id: manifest.photoID) }
            await Task.yield()
            for index in 0..<6 {
                var edit = manifest.baseline
                edit.quarterTurns = 3; edit.cropX = 0.1; edit.cropY = 0.12
                edit.cropWidth = 0.72; edit.cropHeight = 0.80
                edit.postExposure = 0.25 + Double(index) * 0.1
                edit.saturation = 0.55; edit.temperature = 0.25
                session.updateEdit { $0 = edit }
                if let photo = session.currentPhoto { rapidKeys.append(session.thumbnailKey(for: photo)) }
                try await Task.sleep(for: .milliseconds(20))
            }
            await obsolete.value
            try await settleAndAudit()
        } catch { errorMessage = error.localizedDescription }
    }

    private func settleAndAudit() async throws {
        guard let session, let root, let normal = protectedLibrary, var manifest else {
            throw ThumbnailExperimentFailure("回归上下文缺失")
        }
        for _ in 0..<2000 {
            if let message = session.error { throw ThumbnailExperimentFailure(message) }
            if !session.previewRendering, session.preview != nil, session.currentPhoto?.id == manifest.photoID { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !session.previewRendering, let preview = session.preview, let photo = session.currentPhoto else {
            throw ThumbnailExperimentFailure("实际编辑画面未完成")
        }
        await session.prepareThumbnail(id: photo.id)
        let target = try MobileThumbnailStore.url(for: photo)
        for _ in 0..<300 {
            if session.thumbnailURL(for: photo) == target, try MobileThumbnailStore.existing(for: photo) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let displayed = session.thumbnailURL(for: photo)
        guard displayed == target, try MobileThumbnailStore.existing(for: photo) != nil else {
            throw ThumbnailExperimentFailure("图库没有切换到当前编辑版本的缩略图")
        }
        if ProcessInfo.processInfo.arguments.contains("--thumbnail-original-mutant") {
            let original = try Data(contentsOf: photo.thumbnailURL)
            _ = try MobileThumbnailStore.publish(original, for: photo)
        }
        let currentStage = stage
        let frozenManifest = manifest
        let baselineReference = self.baselineReference
        let value = try await Task.detached(priority: .utility) {
            try ThumbnailExperimentDisk.audit(photo: photo, preview: preview, displayed: displayed,
                stage: currentStage, manifest: frozenManifest, root: root, normal: normal,
                baseline: baselineReference)
        }.value
        if currentStage == "baseline" { self.baselineReference = URL(fileURLWithPath: value.referenceURL) }
        audit = value
        guard value.passed else { throw ThumbnailExperimentFailure("缩略图像素或取景与实际编辑画面不一致") }
        if testsColdStartRepair {
            let caches = try await waitForEditorCaches(photo)
            guard caches.original == manifest.fixedOriginal,
                  caches.edited.width == value.canvasWidth, caches.edited.height == value.canvasHeight else {
                throw ThumbnailExperimentFailure("原图缓存发生变化，或成片快照没有跟随画布取景")
            }
            editorCaches = caches
        }
        await session.flushEdits()
        manifest.lastStage = stage; manifest.lastKey = value.key
        manifest.lastJPEGHash = value.jpegSHA256; manifest.lastModification = value.jpegModification
        let updated = manifest
        try await Task.detached(priority: .utility) { try ThumbnailExperimentDisk.save(updated, root: root) }.value
        self.manifest = manifest
    }

    private func waitForEditorCaches(_ photo: MobilePhoto, when ready: () -> Bool = { true }) async throws -> ThumbnailEditorCacheAudit {
        for _ in 0..<400 {
            let caches = await Task.detached(priority: .utility) {
                try? ThumbnailExperimentDisk.editorCacheAudit(photo)
            }.value
            if let caches, ready() { return caches }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ThumbnailExperimentFailure("图库、原图或成片缓存修复超时")
    }

    private func snapshot() -> String {
        struct State: Encodable {
            let ready: Bool
            let working: Bool
            let stage: String
            let photoID: String?
            let filmStock: String?
            let currentKey: String?
            let previousKey: String?
            let reusedDiskBeforeSelect: Bool
            let publishedBeforePrepare: Bool
            let diskRendersBeforeSelect: Int
            let diskHitsBeforeSelect: Int
            let initialRendersBeforeSelect: Int
            let rapidKeys: [String]
            let audit: ThumbnailPixelAudit?
            let repairedBeforeGalleryOrSelection: Bool
            let editorCaches: ThumbnailEditorCacheAudit?
            let error: String?
        }
        let photo = session?.currentPhoto
        let value = State(ready: ready, working: working, stage: stage, photoID: manifest?.photoID.uuidString,
            filmStock: photo?.edit.filmStock, currentKey: photo.flatMap { session?.thumbnailKey(for: $0) },
            previousKey: manifest?.lastKey, reusedDiskBeforeSelect: reusedDiskBeforeSelect,
            publishedBeforePrepare: publishedBeforePrepare,
            diskRendersBeforeSelect: diskRendersBeforeSelect, diskHitsBeforeSelect: diskHitsBeforeSelect,
            initialRendersBeforeSelect: initialRendersBeforeSelect,
            rapidKeys: rapidKeys, audit: audit, repairedBeforeGalleryOrSelection: repairedBeforeGalleryOrSelection,
            editorCaches: editorCaches, error: errorMessage ?? session?.error)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

private enum ThumbnailExperimentDisk {
    static func copyFixture(_ source: URL, root: URL) throws {
        let target = root.appendingPathComponent("Fixtures/source.dng")
        guard !FileManager.default.fileExists(atPath: target.path) else { return }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ThumbnailExperimentFailure("冷启动回归缺少实际的隔离 DNG 原片")
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
    }

    static func prepare(root: URL, normal: URL) throws -> ThumbnailExperimentManifest? {
        let source = root.appendingPathComponent("Fixtures/source.dng")
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ThumbnailExperimentFailure("缺少独立的 Fixtures/source.dng")
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Results"), withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Results/manifest.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let manifest = try JSONDecoder().decode(ThumbnailExperimentManifest.self, from: Data(contentsOf: file))
        guard manifest.sourceSHA256 == (try hash(source)), manifest.protectedFingerprint == (try fingerprint(normal)) else {
            throw ThumbnailExperimentFailure("回归原片或受保护图库已变化，请使用新的回归目录")
        }
        return manifest
    }

    static func save(_ value: ThumbnailExperimentManifest, root: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: root.appendingPathComponent("Results/manifest.json"), options: .atomic)
    }

    static func seedDamagedCaches(root: URL, normal: URL) throws -> ThumbnailExperimentManifest {
        guard try MobileLibrary.load().isEmpty else {
            throw ThumbnailExperimentFailure("冷启动修复需要新的隔离图库目录")
        }
        let source = root.appendingPathComponent("Fixtures/source.dng")
        var photo = try MobileLibrary.importFile(source)
        photo.edit.grainActive = false
        photo.edit.glareActive = false
        try MobileLibrary.save([photo])
        let gallery = try MobileThumbnailStore.url(for: photo)
        let original = try MobileEditorSnapshotStore.url(for: photo, kind: .original)
        for item in [gallery, original] {
            try FileManager.default.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("deliberately corrupt JPEG".utf8).write(to: item, options: .atomic)
        }
        let edited = try MobileEditorSnapshotStore.url(for: photo)
        guard !FileManager.default.fileExists(atPath: edited.path) else {
            throw ThumbnailExperimentFailure("冷启动修复需要缺失的成片快照")
        }
        return ThumbnailExperimentManifest(photoID: photo.id, sourceSHA256: try hash(source),
            protectedFingerprint: try fingerprint(normal), baseline: photo.edit)
    }

    static func editorCacheAudit(_ photo: MobilePhoto) throws -> ThumbnailEditorCacheAudit? {
        guard try MobileThumbnailStore.existing(for: photo) != nil,
              let editedImage = MobileEditorSnapshotStore.image(for: photo),
              let originalImage = MobileEditorSnapshotStore.image(for: photo, kind: .original) else { return nil }
        let original = try MobileEditorSnapshotStore.url(for: photo, kind: .original)
        let edited = try MobileEditorSnapshotStore.url(for: photo)
        return ThumbnailEditorCacheAudit(original: try cachedImage(original, image: originalImage),
            edited: try cachedImage(edited, image: editedImage))
    }

    private static func cachedImage(_ url: URL, image: CGImage) throws -> ThumbnailCachedImage {
        ThumbnailCachedImage(path: url.path, sha256: try hash(url),
            modification: try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
            width: image.width, height: image.height)
    }

    static func audit(photo: MobilePhoto, preview: MobilePreview, displayed: URL, stage: String,
                      manifest: ThumbnailExperimentManifest, root: URL, normal: URL, baseline: URL?) throws -> ThumbnailPixelAudit {
        let texture = preview.texture
        guard texture.pixelFormat == .rgba8Unorm, texture.storageMode == .shared,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw ThumbnailExperimentFailure("实际画面不是可核验的 sRGB 预览纹理")
        }
        let width = texture.width, height = texture.height
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let canvas = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let source = CGImageSourceCreateWithURL(displayed as CFURL, nil),
              let cached = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ThumbnailExperimentFailure("无法读取实际画面或缩略图 JPEG")
        }
        let reference = try raster(canvas, width: cached.width, height: cached.height, space: space)
        let decoded = try raster(cached, width: cached.width, height: cached.height, space: space)
        var baselineRGBMeanError: Double?
        if stage == "undo" || stage == "reset", let baseline {
            guard let source = CGImageSourceCreateWithURL(baseline as CFURL, nil),
                  let baselineImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  baselineImage.width == cached.width, baselineImage.height == cached.height else {
                throw ThumbnailExperimentFailure("撤销或重置未恢复初始取景")
            }
            let initial = try raster(baselineImage, width: cached.width, height: cached.height, space: space)
            var difference = 0
            for offset in reference.bytes.indices where offset % 4 != 3 {
                difference += abs(Int(reference.bytes[offset]) - Int(initial.bytes[offset]))
            }
            baselineRGBMeanError = Double(difference) / Double(cached.width * cached.height * 3 * 255)
        }
        var errors: [Int] = [], rgb = Data()
        errors.reserveCapacity(cached.width * cached.height * 3)
        rgb.reserveCapacity(cached.width * cached.height * 3)
        var colorDifference = 0
        for offset in stride(from: 0, to: reference.bytes.count, by: 4) {
            for channel in 0..<3 {
                errors.append(abs(Int(reference.bytes[offset + channel]) - Int(decoded.bytes[offset + channel])))
                rgb.append(reference.bytes[offset + channel])
            }
            colorDifference += abs(Int(decoded.bytes[offset]) - Int(decoded.bytes[offset + 1]))
            colorDifference += abs(Int(decoded.bytes[offset + 1]) - Int(decoded.bytes[offset + 2]))
        }
        let mean = Double(errors.reduce(0, +)) / Double(max(1, errors.count)) / 255
        errors.sort()
        let p95 = Double(errors[min(errors.count - 1, Int(Double(errors.count) * 0.95))]) / 255
        let aspect = abs(Double(cached.width) / Double(cached.height) - Double(width) / Double(height)) < 0.015
        let originalIntact = try hash(photo.sourceURL) == manifest.sourceSHA256
        let protectedIntact = try fingerprint(normal) == manifest.protectedFingerprint
        let expected = try MobileThumbnailStore.url(for: photo)
        let referenceURL = root.appendingPathComponent("Results/reference-\(stage)-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(referenceURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ThumbnailExperimentFailure("无法保存独立画面参考")
        }
        CGImageDestinationAddImage(destination, reference.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ThumbnailExperimentFailure("无法发布画面参考") }
        let modified = try displayed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let value = ThumbnailPixelAudit(stage: stage, key: try MobileThumbnailStore.key(for: photo),
            displayURL: displayed.path, expectedURL: expected.path, referenceURL: referenceURL.path,
            jpegSHA256: try hash(displayed), referenceRGBSHA256: digest(rgb), jpegModification: modified,
            width: cached.width, height: cached.height, canvasWidth: width, canvasHeight: height,
            aspectMatches: aspect, rgbMeanAbsoluteError: mean, rgb95thError: p95,
            channelDifference: Double(colorDifference) / Double(max(1, cached.width * cached.height * 2)) / 255,
            baselineRGBMeanError: baselineRGBMeanError, sourceIntact: originalIntact, protectedLibraryIntact: protectedIntact,
            // A tightly cropped frame is downscaled twice (preview and
            // thumbnail) with grain resampled differently, so a few percent of
            // pixels differ at noise level while the structure matches. A wrong
            // stock or exposure is an order of magnitude larger than these bars.
            passed: displayed == expected && aspect && mean < 0.035 && p95 < 0.12 && originalIntact && protectedIntact)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: root.appendingPathComponent("Results/audit-\(stage).json"), options: .atomic)
        return value
    }

    private static func raster(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) throws -> (bytes: [UInt8], image: CGImage) {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var output: CGImage?
        try bytes.withUnsafeMutableBytes {
            guard let context = CGContext(data: $0.baseAddress!, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw ThumbnailExperimentFailure("无法创建独立像素核验缓冲区")
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            output = context.makeImage()
        }
        guard let output else { throw ThumbnailExperimentFailure("独立像素核验失败") }
        return (bytes, output)
    }

    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func fingerprint(_ directory: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: directory.path) else { return "absent" }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else {
            throw ThumbnailExperimentFailure("无法检查受保护普通图库")
        }
        var rows: [String] = []
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true {
                rows.append(String(file.path.dropFirst(directory.path.count)) + "|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)")
            }
        }
        return digest(Data(rows.sorted().joined(separator: "\n").utf8))
    }
}
#endif
