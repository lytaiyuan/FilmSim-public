#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import UIKit
import Observation
import Foundation
import ImageIO
import CryptoKit

private struct CameraReviewFixtureError: LocalizedError {
    let errorDescription: String?
    init(_ value: String) { errorDescription = value }
}

/// A reachable Photos boundary without PhotoKit. saveToPhotos remains true on
/// the staged RAW, so a premature commit would be observable before confirmation.
private actor CameraReviewPhotoProbe: MobilePhotoLibrarySaving {
    struct Counts: Sendable { let authorizations: Int; let saves: Int }
    private let root: URL
    private var authorizations = 0
    private var saves = 0
    init(root: URL) { self.root = root }
    func authorize() async throws { authorizations += 1 }
    func save(_ fileURL: URL) async throws -> MobilePhotoLibrarySaveReceipt {
        let expected = root.appendingPathComponent("Originals", isDirectory: true).standardizedFileURL
        let file = fileURL.standardizedFileURL
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard file.deletingLastPathComponent() == expected, file.pathExtension.lowercased() == "dng",
              UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw CameraReviewFixtureError("相册计数探针拒绝隔离图库外的文件")
        }
        saves += 1
        return .init(sourceURL: fileURL, assetLocalIdentifier: "camera-review-probe-" + file.deletingPathExtension().lastPathComponent)
    }
    func counts() -> Counts { Counts(authorizations: authorizations, saves: saves) }
}

private struct CameraReviewFixtureConfiguration: Sendable {
    let root: URL
    let library: URL
    let fixture: URL
    let fixtureSHA256: String
    let capturedAt: Date
    let metadata: MobileCaptureMetadata
}

@Observable @MainActor
private final class CameraReviewHarness {
    struct CameraLifecycle: Encodable {
        let event: String
        let state: String
        let applicationState: Int
    }
    @ObservationIgnored let handoff = MobileCameraWorkflowHarness()
    private(set) var session: MobileSession?
    private(set) var controller: MobileCameraController?
    private(set) var ready = false
    private(set) var working = false
    var showsCamera = false
    private(set) var pendingCapture: MobileStagedCapture?
    private(set) var lastCaptureID: UUID?
    private(set) var history: [UUID] = []
    private(set) var libraryIDs: [UUID] = []
    private(set) var originalsCount = 0
    private(set) var awaitingIDs: [UUID] = []
    private(set) var stagedFileExists = false
    private(set) var photoAuthorizations = 0
    private(set) var photoSaves = 0
    private(set) var handoffRequests = 0
    private(set) var auditVersion = 0
    private(set) var fixtureIntact = false
    private(set) var retainedRawMatches: Bool?
    private(set) var committedRawMatches: Bool?
    private(set) var cameraLifecycle: [CameraLifecycle] = []
    private(set) var status = "正在准备隔离拍摄确认回归"
    private(set) var error: String?
    @ObservationIgnored private var configuration: CameraReviewFixtureConfiguration?
    @ObservationIgnored private var photoProbe: CameraReviewPhotoProbe?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var started = false

    func open() async {
        guard !started else { return }; started = true
        do {
            let args = ProcessInfo.processInfo.arguments
            guard let flag = args.firstIndex(of: "--filmsim-capture-review-experiment"), flag+1 < args.count else {
                throw CameraReviewFixtureError("缺少隔离确认回归目录")
            }
            let name = args[flag+1], prefix = "FilmSimCameraReviewExperiment-"
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"), name.hasPrefix(prefix), !name.contains("/"), !name.contains(".."),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else {
                throw CameraReviewFixtureError("确认回归只能使用模拟器独立 UUID 目录")
            }
            let root = documents.appendingPathComponent(name, isDirectory: true)
            let library = root.appendingPathComponent("Library", isDirectory: true)
            guard MobileLibrary.folder.standardizedFileURL == library.standardizedFileURL else {
                throw CameraReviewFixtureError("生产图库没有切换到隔离目录，未创建 Session")
            }
            let framingRegression = args.contains("--filmsim-review-framing-crop")
            let config = try await Task.detached(priority: .utility) {
                try CameraReviewFixtureDisk.configure(root: root, library: library, framingRegression: framingRegression)
            }.value
            configuration = config
            let probe = CameraReviewPhotoProbe(root: library); photoProbe = probe
            let suiteName = "FilmSim.camera-review-regression." + String(name.dropFirst(prefix.count))
            guard let preferences = UserDefaults(suiteName: suiteName) else { throw CameraReviewFixtureError("无法创建隔离设置") }
            preferences.removePersistentDomain(forName: suiteName)
            let discardDelay: UInt64 = args.contains("--filmsim-review-retake-busy") ? 2_500_000_000 : 0
            let controls = MobileCameraController.controlsRegression(preferences: preferences,
                reviewDiscardDelayNanoseconds: discardDelay)
            // A completed production capture has already stopped its session.
            // Seed the injected review at that same lifecycle boundary.
            controls.stop()
            controller = controls
            let model = MobileSession(photoLibrary: probe)
            session = model
            for _ in 0..<1_000 {
                if model.libraryReady { break }
                if let error = model.error { throw CameraReviewFixtureError(error) }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.libraryReady else { throw CameraReviewFixtureError("隔离图库读取超时") }
            ready = true; status = "就绪，可注入已完成捕获的真实 DNG"
            await refresh()
        } catch { self.error = error.localizedDescription; status = "准备失败" }
    }

    func stageAwaiting() async {
        guard ready, !working, !showsCamera, session?.busy == false, let config = configuration else { return }
        working = true; error = nil
        defer { working = false }
        do {
            let id = UUID()
            let capture = try await Task.detached(priority: .utility) {
                try MobileCaptureStore.stage(data: Data(contentsOf: config.fixture, options: .mappedIfSafe), id: id,
                    capturedAt: config.capturedAt, metadata: config.metadata, saveToPhotos: true,
                    reviewDisposition: .awaitingConfirmation, root: config.library)
            }.value
            pendingCapture = capture; lastCaptureID = id; history.append(id)
            showsCamera = true
            status = "DNG 已捕获并暂存，等待生产界面确认"
            await refresh()
        } catch { self.error = error.localizedDescription; status = "原片暂存失败" }
    }

    func acceptConfirmed(_ capture: MobileStagedCapture) async throws {
        handoffRequests += 1
        guard capture.reviewDisposition == .authorized else { throw CameraReviewFixtureError("生产界面没有先持久化确认状态") }
        handoff.handoffError = nil
        handoff.pendingCapture = capture
        handoff.handoffRequestID = UUID()
        // MobileRootView's existing production handoff owns the actual commit
        // and editor navigation; no direct Session shortcut is used here.
        for _ in 0..<2_000 {
            if handoff.acceptedPhotoID == capture.id {
                showsCamera = false; status = "确认后已进入真实编辑界面"
                await refresh(); return
            }
            if let error = handoff.handoffError { throw CameraReviewFixtureError(error) }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CameraReviewFixtureError("生产捕获交接超时，原片保留")
    }

    func refresh() async {
        guard ready, !refreshing, let config = configuration, let photoProbe else { return }
        refreshing = true; defer { refreshing = false }
        do {
            let disk = try await Task.detached(priority: .utility) {
                try CameraReviewFixtureDisk.observe(config)
            }.value
            let counts = await photoProbe.counts()
            libraryIDs = disk.ids; originalsCount = disk.originalsCount; awaitingIDs = disk.awaitingIDs
            if lastCaptureID == nil { lastCaptureID = disk.awaitingIDs.first ?? disk.ids.last }
            // The injected capture stays the cover's identity even after the UI
            // deletes its file; only the file check below reports the deletion.
            let stageURL = pendingCapture?.fileURL ?? disk.awaitingFiles.first
            stagedFileExists = stageURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            photoAuthorizations = counts.authorizations; photoSaves = counts.saves
        } catch { self.error = error.localizedDescription }
    }

    func audit() async {
        guard ready, !working, let config = configuration, let session else { return }
        working = true; defer { working = false; auditVersion += 1 }
        await session.flushEdits()
        do {
            let result = try await Task.detached(priority: .utility) {
                try CameraReviewFixtureDisk.audit(config)
            }.value
            fixtureIntact = result.fixtureIntact
            retainedRawMatches = result.retained
            committedRawMatches = result.committed
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func cameraDismissed() async {
        await refresh()
    }

    func recordCameraLifecycle(_ event: String) {
        cameraLifecycle.append(.init(event: event, state: controller?.state.rawValue ?? "none",
                                     applicationState: UIApplication.shared.applicationState.rawValue))
        if cameraLifecycle.count > 60 { cameraLifecycle.removeFirst(cameraLifecycle.count - 60) }
    }

    func snapshot() -> String {
        struct State: Encodable {
            let ready: Bool
            let showsCamera: Bool
            let lastCaptureID: String?
            let history: [String]
            let photoIDs: [String]
            let libraryIDs: [String]
            let originalsCount: Int
            let awaitingIDs: [String]
            let stagedFileExists: Bool
            let photoAuthorizations: Int
            let photoSaves: Int
            let handoffRequests: Int
            let selectedID: String?
            let previewReady: Bool
            let filmStock: String?
            let committedCrop: [Double]?
            let auditVersion: Int
            let fixtureIntact: Bool
            let retainedRawMatches: Bool?
            let committedRawMatches: Bool?
            let cameraControllerState: String?
            let cameraLifecycle: [CameraLifecycle]
            let discardInFlight: Bool
            let layoutOrientation: Int
            let error: String?
        }
        let cropPhoto = session?.currentPhoto ?? session?.photos.last
        let state = State(ready: ready, showsCamera: showsCamera, lastCaptureID: lastCaptureID?.uuidString,
            history: history.map(\.uuidString), photoIDs: session?.photos.map { $0.id.uuidString } ?? [],
            libraryIDs: libraryIDs.map(\.uuidString), originalsCount: originalsCount,
            awaitingIDs: awaitingIDs.map(\.uuidString), stagedFileExists: stagedFileExists,
            photoAuthorizations: photoAuthorizations, photoSaves: photoSaves, handoffRequests: handoffRequests,
            selectedID: session?.selection?.uuidString,
            previewReady: session?.currentPhoto != nil && session?.preview != nil && session?.previewRendering == false,
            filmStock: session?.currentPhoto?.edit.filmStock,
            committedCrop: cropPhoto.map { [$0.edit.cropX, $0.edit.cropY, $0.edit.cropWidth, $0.edit.cropHeight] },
            auditVersion: auditVersion,
            fixtureIntact: fixtureIntact, retainedRawMatches: retainedRawMatches, committedRawMatches: committedRawMatches,
            cameraControllerState: controller?.state.rawValue, cameraLifecycle: cameraLifecycle,
            discardInFlight: controller?.regressionDiscardInFlight ?? false,
            layoutOrientation: MobileCameraOrientation.shared.layoutOrientation.rawValue,
            error: error ?? session?.error ?? handoff.handoffError)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

@MainActor
struct CameraReviewExperimentView: View {
    @State private var model = CameraReviewHarness()
    var body: some View {
        VStack(spacing: 0) {
            if let session = model.session {
                MobileRootView(session: session, captureWorkflow: model.handoff).mobileSceneLifecycle(session: session)
                HStack {
                    Button("注入已完成 DNG") { Task { await model.stageAwaiting() } }
                        .disabled(!model.ready || model.working || model.showsCamera || session.busy)
                        .accessibilityIdentifier("camera-review-fixture-stage")
                    Spacer()
                    Button("核验原片与记录") { Task { await model.audit() } }
                        .disabled(!model.ready || model.working || session.busy)
                        .accessibilityIdentifier("camera-review-fixture-audit")
                }.font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 7)
                Text(model.error ?? model.status).font(.system(size: 9)).lineLimit(2).padding(.bottom, 3)
            } else {
                Text(model.error ?? model.status).font(.system(size: 13)).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(MobileTheme.background).foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark).tint(MobileTheme.accent)
        .fullScreenCover(isPresented: $model.showsCamera, onDismiss: { Task { await model.cameraDismissed() } }) {
            if let capture = model.pendingCapture, let controller = model.controller {
                MobileCameraView(onCancel: { model.showsCamera = false }, onCapture: { capture in
                    try await model.acceptConfirmed(capture)
                }, controller: controller, initialCapture: capture)
                .overlay(alignment: .topLeading) { stateMarker }
            }
        }
        .overlay(alignment: .topLeading) { stateMarker }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            model.recordCameraLifecycle("background")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.recordCameraLifecycle("active")
        }
        .onChange(of: model.controller?.state) { _, _ in model.recordCameraLifecycle("controller") }
        .task {
            await model.open()
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
    }
    private var stateMarker: some View {
        Color.clear.frame(width: 1, height: 1).accessibilityElement(children: .ignore)
            .accessibilityLabel("拍摄确认回归状态").accessibilityValue(model.snapshot())
            .accessibilityIdentifier("camera-review-fixture-state").allowsHitTesting(false)
    }
}

private enum CameraReviewFixtureDisk {
    struct Observation: Sendable {
        let ids: [UUID]
        let originalsCount: Int
        let awaitingIDs: [UUID]
        let awaitingFiles: [URL]
    }
    struct Audit: Sendable { let fixtureIntact: Bool; let retained: Bool?; let committed: Bool? }

    static func configure(root: URL, library: URL, framingRegression: Bool) throws -> CameraReviewFixtureConfiguration {
        let fixture = root.appendingPathComponent("Fixtures/capture.dng")
        let values = try fixture.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(fixture as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == "com.adobe.raw-image" else {
            throw CameraReviewFixtureError("缺少真实隔离 Fixtures/capture.dng")
        }
        let dimensions = try MobileLibrary.rawPixelSize(fixture)
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let capturedAt = (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(formatter.date(from:)) ?? Date()
        var metadata = MobileCaptureMetadata()
        metadata.mode = "review-fixture"; metadata.lensID = "isolated-existing-dng"; metadata.lensName = "已完成捕获的隔离原片"
        metadata.pixelWidth = dimensions.width; metadata.pixelHeight = dimensions.height
        metadata.actualAperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.floatValue
        metadata.actualShutterSeconds = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        metadata.actualISO = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.floatValue
        metadata.rawFormat = (tiff[kCGImagePropertyTIFFPhotometricInterpretation] as? NSNumber)?.intValue == 34892 && props[kCGImagePropertyMakerAppleDictionary] != nil ? "appleProRAW" : "bayer"
        if framingRegression {
            metadata.displayZoomFactor = 2; metadata.nativeZoomFactor = 1; metadata.framingZoomFactor = 2
        }
        return CameraReviewFixtureConfiguration(root: root, library: library, fixture: fixture,
            fixtureSHA256: try hash(fixture), capturedAt: capturedAt, metadata: metadata)
    }
    static func observe(_ config: CameraReviewFixtureConfiguration) throws -> Observation {
        let photos = try records(config)
        let originals = config.library.appendingPathComponent("Originals")
        let count = FileManager.default.fileExists(atPath: originals.path) ? try FileManager.default.contentsOfDirectory(atPath: originals.path).count : 0
        let awaiting = try pendingReviews(config)
        return Observation(ids: photos.map(\.id), originalsCount: count,
                           awaitingIDs: awaiting.map(\.id), awaitingFiles: awaiting.map(\.file))
    }
    static func audit(_ config: CameraReviewFixtureConfiguration) throws -> Audit {
        let photos = try records(config)
        let pending = try pendingReviews(config)
        let retained = try pending.first.map { try hash($0.file) == config.fixtureSHA256 }
        let committed = try photos.last.map { try hash(config.library.appendingPathComponent($0.relativeSource)) == config.fixtureSHA256 }
        return Audit(fixtureIntact: try hash(config.fixture) == config.fixtureSHA256, retained: retained, committed: committed)
    }
    /// Unconfirmed captures still in the camera inbox. The app has no recovery
    /// surface, so the harness reads the durable inbox itself to prove what the
    /// production UI did with the original.
    static func pendingReviews(_ config: CameraReviewFixtureConfiguration) throws -> [(id: UUID, file: URL)] {
        let root = config.library.appendingPathComponent(".CaptureTransactions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        var result: [(id: UUID, file: URL)] = []
        for name in names.sorted() {
            guard let id = UUID(uuidString: name) else { continue }
            let directory = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["reviewDisposition"] as? String == "awaitingConfirmation" else { continue }
            for ext in ["dng", "jpg"] {
                let file = directory.appendingPathComponent("original." + ext)
                if FileManager.default.fileExists(atPath: file.path) { result.append((id, file)); break }
            }
        }
        return result
    }

    private static func records(_ config: CameraReviewFixtureConfiguration) throws -> [MobilePhoto] {
        let metadata = config.library.appendingPathComponent("library.json")
        if !FileManager.default.fileExists(atPath: metadata.path) { return [] }
        return try JSONDecoder().decode([MobilePhoto].self, from: Data(contentsOf: metadata))
    }
    private static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 64*1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif
