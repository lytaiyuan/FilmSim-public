#if DEBUG
import SwiftUI
import Observation
import Foundation
import CryptoKit
import CoreImage
import UniformTypeIdentifiers
@preconcurrency import Photos

/// Injects an already-completed RAW capture into the production handoff. This
/// proves staging, library commit and editor routing, never camera hardware.
@Observable @MainActor
final class MobileCameraWorkflowHarness {
    var pendingCapture: MobileStagedCapture?
    var handoffRequestID: UUID?
    var handoffError: String?
    private(set) var acceptedPhotoID: UUID?
    private(set) var session: MobileSession?
    private(set) var ready = false
    private(set) var isStaging = false
    private(set) var isAuditing = false
    private(set) var auditVersion = 0
    private(set) var auditResult: CameraWorkflowAudit?
    private(set) var status = "正在准备隔离捕获交接回归"
    private var configuration: CameraWorkflowConfiguration?
    private var started = false

    func open() async {
        #if targetEnvironment(simulator)
        guard !started else { return }
        started = true
        do {
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "--filmsim-capture-experiment"), flag + 1 < arguments.count else {
                throw CameraWorkflowError("缺少捕获交接回归目录")
            }
            let name = arguments[flag + 1]
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"), name.hasPrefix("FilmSimCaptureExperiment-"),
                  name.count > "FilmSimCaptureExperiment-".count, !name.contains("/"), !name.contains("..") else {
                throw CameraWorkflowError("捕获交接回归只能使用模拟器隔离目录")
            }
            let root = documents.appendingPathComponent(name, isDirectory: true)
            let library = root.appendingPathComponent("Library", isDirectory: true)
            guard MobileLibrary.folder.standardizedFileURL == library.standardizedFileURL else {
                throw CameraWorkflowError("生产照片库没有切换到本次隔离目录，未创建 Session")
            }
            let normalLibrary = documents.appendingPathComponent("FilmSim", isDirectory: true)
            let savesToPhotos = arguments.contains("--capture-save-original-to-photos")
            let expectsPhotosDenied = arguments.contains("--capture-expect-photos-denied")
            guard !expectsPhotosDenied || savesToPhotos else {
                throw CameraWorkflowError("相册拒绝回归必须显式启用原片另存")
            }
            let configuration = try await Task.detached(priority: .utility) {
                try CameraWorkflowDisk.prepare(root: root, library: library, protectedLibrary: normalLibrary,
                    saveToPhotos: savesToPhotos, expectsPhotosDenied: expectsPhotosDenied)
            }.value
            self.configuration = configuration
            let model = MobileSession()
            session = model
            for _ in 0..<1000 {
                if model.libraryReady { break }
                if let error = model.error { throw CameraWorkflowError(error) }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.libraryReady else { throw CameraWorkflowError("隔离照片库读取超时") }
            if model.photos.contains(where: { $0.id == configuration.id }) {
                acceptedPhotoID = configuration.id
                status = "已读取上次捕获的 DNG，可打开并核验"
            } else { status = "就绪，等待注入已完成捕获的 DNG" }
            ready = true
        } catch { handoffError = error.localizedDescription; status = "准备失败" }
        #else
        handoffError = "捕获交接回归仅限模拟器"
        #endif
    }

    func stageAndRequestHandoff() async {
        guard ready, !isStaging, let configuration, session?.busy == false else { return }
        handoffError = nil; isStaging = true
        defer { isStaging = false }
        do {
            let staged: MobileStagedCapture
            if let pendingCapture { staged = pendingCapture }
            else {
                staged = try await Task.detached(priority: .utility) {
                    let bytes = try Data(contentsOf: configuration.fixture, options: .mappedIfSafe)
                    return try MobileCaptureStore.stage(data: bytes, id: configuration.id,
                        capturedAt: configuration.capturedAt,
                        metadata: MobileCaptureMetadata(mode: "workflow-fixture", lensID: "simulator-fixture",
                            lensName: "已完成捕获交接测试源"), saveToPhotos: configuration.saveToPhotos, root: configuration.library)
                }.value
            }
            pendingCapture = staged
            handoffRequestID = UUID()
            status = "正在通过生产捕获入口保存并进入编辑"
        } catch { handoffError = error.localizedDescription; status = "原片交接失败，文件保留" }
    }

    func didAccept(_ photoID: UUID) {
        acceptedPhotoID = photoID
        pendingCapture = nil
        status = "已通过生产入口保存到内置相册"
    }

    func audit() async {
        guard ready, !isAuditing, let configuration, let session, !session.busy else { return }
        isAuditing = true; handoffError = nil
        defer { isAuditing = false; auditVersion += 1 }
        await session.flushEdits()
        let previewReady = session.currentPhoto?.id == configuration.id && session.preview != nil && !session.previewRendering
        do {
            let nativeIdentifier = session.capturePhotoSave(for: configuration.id)?.assetLocalIdentifier
            let nativeMatches: Bool?
            if configuration.saveToPhotos && !configuration.expectsPhotosDenied {
                guard session.capturePhotoSave(for: configuration.id)?.status == .saved, let nativeIdentifier else {
                    throw CameraWorkflowError("系统相册尚未确认保存，不能核验成功")
                }
                nativeMatches = try await CameraWorkflowDisk.verifyNativeOriginal(configuration, identifier: nativeIdentifier)
            } else { nativeMatches = nil }
            let result = try await Task.detached(priority: .utility) {
                try CameraWorkflowDisk.audit(configuration, previewReady: previewReady,
                    nativeMatches: nativeMatches, nativeIdentifier: nativeIdentifier)
            }.value
            auditResult = result
            status = result.passed ? "原片、图库记录及保护目录核验通过" : "核验失败"
        } catch { handoffError = error.localizedDescription; status = "核验失败" }
    }

    func snapshot() -> String {
        struct State: Encodable {
            let ready: Bool
            let captureID: String?
            let acceptedPhotoID: String?
            let pending: Bool
            let photoIDs: [String]
            let selectedID: String?
            let previewReady: Bool
            let filmStock: String?
            let photoSaveStatus: String?
            let auditVersion: Int
            let audit: CameraWorkflowAudit?
            let error: String?
        }
        let state = State(ready: ready, captureID: configuration?.id.uuidString,
            acceptedPhotoID: acceptedPhotoID?.uuidString, pending: pendingCapture != nil,
            photoIDs: session?.photos.map { $0.id.uuidString }.sorted() ?? [],
            selectedID: session?.selection?.uuidString,
            previewReady: session?.preview != nil && session?.previewRendering == false,
            filmStock: session?.currentPhoto?.edit.filmStock,
            photoSaveStatus: configuration.flatMap { session?.capturePhotoSave(for: $0.id)?.status.rawValue }, auditVersion: auditVersion,
            audit: auditResult, error: handoffError ?? session?.error)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

@MainActor
struct CameraWorkflowExperimentView: View {
    @State private var workflow = MobileCameraWorkflowHarness()

    var body: some View {
        #if targetEnvironment(simulator)
        VStack(spacing: 0) {
            if let session = workflow.session {
                MobileRootView(session: session, captureWorkflow: workflow).mobileSceneLifecycle(session: session)
                VStack(spacing: 5) {
                    HStack {
                        Button(workflow.pendingCapture == nil ? "完成捕获交接" : "重试捕获交接") {
                            Task { await workflow.stageAndRequestHandoff() }
                        }
                        .disabled(!workflow.ready || workflow.isStaging || session.busy || workflow.acceptedPhotoID != nil)
                        .accessibilityIdentifier("capture-workflow-handoff")
                        Spacer()
                        Button("验证原片与图库") { Task { await workflow.audit() } }
                            .disabled(!workflow.ready || workflow.isAuditing || session.busy)
                            .accessibilityIdentifier("capture-workflow-audit")
                    }
                    Text(workflow.handoffError ?? workflow.status).font(.system(size: 9)).lineLimit(2)
                    Text("模拟器捕获交接回归，不验证相机硬件")
                        .font(.system(size: 9)).foregroundStyle(MobileTheme.secondary)
                }
                .font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 7)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(workflow.handoffError ?? workflow.status).font(.system(size: 13))
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(MobileTheme.background).foregroundStyle(MobileTheme.text)
        .tint(MobileTheme.accent).preferredColorScheme(.dark)
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("捕获交接回归状态")
                .accessibilityValue(workflow.snapshot())
                .accessibilityIdentifier("capture-workflow-state")
                .allowsHitTesting(false)
        }
        .task { await workflow.open() }
        #else
        Text("捕获交接回归仅限模拟器")
        #endif
    }
}

private struct CameraWorkflowConfiguration: Sendable {
    let root: URL
    let library: URL
    let fixture: URL
    let protectedLibrary: URL
    let id: UUID
    let capturedAt: Date
    let fixtureSHA256: String
    let protectedFingerprint: String
    let saveToPhotos: Bool
    let expectsPhotosDenied: Bool
}

struct CameraWorkflowAudit: Codable, Sendable {
    let captureID: String
    let photoIDs: [String]
    let fixtureIntact: Bool
    let internalOriginalMatches: Bool
    let thumbnailExists: Bool
    let nativeDimensionsMatch: Bool
    let isRAW: Bool
    let width: Int
    let height: Int
    let filmStock: String?
    let photoSaveStatus: String?
    let protectedLibraryIntact: Bool
    let nativePhotosOriginalMatches: Bool?
    let nativePhotosAssetID: String?
    let previewReady: Bool
    let passed: Bool
}

private struct CameraWorkflowError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private enum CameraWorkflowDisk {
    private struct Manifest: Codable {
        let id: UUID
        let capturedAt: Date
        let fixtureSHA256: String
        let protectedFingerprint: String
        let saveToPhotos: Bool?
        let expectsPhotosDenied: Bool?
    }

    static func prepare(root: URL, library: URL, protectedLibrary: URL,
                        saveToPhotos: Bool, expectsPhotosDenied: Bool) throws -> CameraWorkflowConfiguration {
        let fixture = root.appendingPathComponent("Fixtures/capture.dng")
        let resources = try fixture.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard resources.isRegularFile == true, resources.isSymbolicLink != true else {
            throw CameraWorkflowError("捕获交接回归缺少独立的 Fixtures/capture.dng")
        }
        let results = root.appendingPathComponent("Results", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let manifestURL = results.appendingPathComponent("manifest.json")
        let currentDigest = try hash(fixture)
        let protected = try fingerprint(protectedLibrary)
        let manifest: Manifest
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            guard manifest.fixtureSHA256 == currentDigest, manifest.protectedFingerprint == protected else {
                throw CameraWorkflowError("测试源或受保护目录已发生变化，请使用新的隔离回归目录")
            }
            guard (manifest.saveToPhotos ?? false) == saveToPhotos,
                  (manifest.expectsPhotosDenied ?? false) == expectsPhotosDenied else {
                throw CameraWorkflowError("回归原片另存策略发生变化，请使用新的隔离回归目录")
            }
        } else {
            manifest = Manifest(id: UUID(), capturedAt: Date(), fixtureSHA256: currentDigest,
                protectedFingerprint: protected, saveToPhotos: saveToPhotos, expectsPhotosDenied: expectsPhotosDenied)
            try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        }
        return CameraWorkflowConfiguration(root: root, library: library, fixture: fixture, protectedLibrary: protectedLibrary,
            id: manifest.id, capturedAt: manifest.capturedAt, fixtureSHA256: manifest.fixtureSHA256,
            protectedFingerprint: manifest.protectedFingerprint, saveToPhotos: saveToPhotos,
            expectsPhotosDenied: expectsPhotosDenied)
    }

    static func audit(_ configuration: CameraWorkflowConfiguration, previewReady: Bool,
                      nativeMatches: Bool?, nativeIdentifier: String?) throws -> CameraWorkflowAudit {
        let photos = try JSONDecoder().decode([MobilePhoto].self,
            from: Data(contentsOf: configuration.library.appendingPathComponent("library.json")))
        let photo = photos.first { $0.id == configuration.id }
        let source = configuration.library.appendingPathComponent("Originals/\(configuration.id.uuidString).dng")
        let thumbnail = configuration.library.appendingPathComponent("Thumbnails/\(configuration.id.uuidString).jpg")
        let intact = try hash(configuration.fixture) == configuration.fixtureSHA256
        let matches = (try? hash(source)) == configuration.fixtureSHA256
        let dimensions = try MobileLibrary.rawPixelSize(configuration.fixture)
        let native = photo?.width == dimensions.width && photo?.height == dimensions.height
        let protected = try fingerprint(configuration.protectedLibrary) == configuration.protectedFingerprint
        let status = try MobileCaptureStore.allPhotoSaves(root: configuration.library).first { $0.id == configuration.id }?.status.rawValue
        let thumbnailExists = FileManager.default.fileExists(atPath: thumbnail.path)
        let saveMatches: Bool
        if !configuration.saveToPhotos { saveMatches = status == "notRequested" }
        else if configuration.expectsPhotosDenied { saveMatches = status == "failed" && nativeIdentifier == nil }
        else { saveMatches = status == "saved" && nativeMatches == true }
        let passed = photos.count == 1 && photo?.isRAW == true && intact && matches && native && protected && thumbnailExists && saveMatches
        let result = CameraWorkflowAudit(captureID: configuration.id.uuidString, photoIDs: photos.map { $0.id.uuidString },
            fixtureIntact: intact, internalOriginalMatches: matches, thumbnailExists: thumbnailExists,
            nativeDimensionsMatch: native, isRAW: photo?.isRAW == true, width: photo?.width ?? 0, height: photo?.height ?? 0,
            filmStock: photo?.edit.filmStock, photoSaveStatus: status, protectedLibraryIntact: protected,
            nativePhotosOriginalMatches: nativeMatches, nativePhotosAssetID: nativeIdentifier,
            previewReady: previewReady, passed: passed)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: configuration.root.appendingPathComponent("Results/audit.json"), options: .atomic)
        return result
    }

    /// This readback is available only to this explicitly launched diagnostic.
    /// The production saver continues to require add-only permission.
    static func verifyNativeOriginal(_ configuration: CameraWorkflowConfiguration, identifier: String) async throws -> Bool {
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else {
            throw CameraWorkflowError("原片回读核验需要预先授予本次模拟器测试读取相册的权限")
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            throw CameraWorkflowError("无法读取本次 PhotoKit 回执对应的照片")
        }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: {
            ($0.type == .photo || $0.type == .alternatePhoto) &&
                (UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true ||
                 ($0.originalFilename as NSString).pathExtension.lowercased() == "dng")
        }) else { throw CameraWorkflowError("系统相册资产没有 DNG 原始资源") }
        let output = configuration.root.appendingPathComponent("Results/PhotosOriginal-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: output) }
        let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: output, options: options) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        return try hash(output) == configuration.fixtureSHA256
    }

    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var value = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { value.update(data: data) }
        return value.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Only filesystem metadata is inspected in the ordinary Simulator library.
    static func fingerprint(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "absent" }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
            throw CameraWorkflowError("无法检查受保护的普通图库")
        }
        var rows: [String] = []
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true {
                rows.append(String(file.path.dropFirst(url.path.count)) + "|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)")
            }
        }
        return SHA256.hash(data: Data(rows.sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
