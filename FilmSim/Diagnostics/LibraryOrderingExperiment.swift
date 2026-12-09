#if DEBUG
import SwiftUI
import Foundation
import Observation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import Photos

private struct LibraryOrderRecord: Codable, Sendable {
    let role: String
    let id: UUID
    let filename: String
    let addedAt: Date
    let capturedAt: Date?
    let isRAW: Bool
    let isFavorite: Bool
}

private struct NativeLibraryOrderAssets: Codable, Sendable {
    let oldID: String
    let newID: String
    let oldCreation: Date
    let newCreation: Date
    let oldModification: Date
    let newModification: Date
}

private struct LibraryOrderManifest: Codable, Sendable {
    var records: [LibraryOrderRecord]
    let protectedFingerprint: String
    var native: NativeLibraryOrderAssets?
}

private struct LibraryOrderFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Uses production imports, library cells, filters and the PhotoKit picker in
/// one isolated Simulator library. It neither opens nor edits normal originals.
@MainActor
struct LibraryOrderingExperimentView: View {
    @State private var session: MobileSession?
    @State private var filter: MobileLibraryFilter = .all
    @State private var manifest: LibraryOrderManifest?
    @State private var root: URL?
    @State private var protectedLibrary: URL?
    @State private var ready = false
    @State private var started = false
    @State private var preparingNative = false
    @State private var showsPicker = false
    @State private var errorMessage: String?
    @State private var auditVersion = 0
    @State private var auditPassed: Bool?
    /// Edited thumbnails the gallery could publish before any cell asked for
    /// one. Captured right after load, before the lazy worker can run.
    @State private var seededThumbnails = 0

    var body: some View {
        #if targetEnvironment(simulator)
        VStack(spacing: 0) {
            if let session {
                PhotoLibraryView(session: session, filter: $filter,
                    onImport: { showsPicker = true }, onCapture: {}, onOpen: { _ in }, onCopy: {}, onExport: {}, onExportOriginal: { _ in }, onSettings: {}, onDelete: { _ in })
                VStack(spacing: 7) {
                    HStack {
                        Button("创建选片排序样本") { Task { await prepareNativeAssets() } }
                            .disabled(!ready || preparingNative || manifest?.native != nil)
                            .accessibilityIdentifier("library-order-create-picker-assets")
                        Spacer()
                        Button("打开选片列表") { showsPicker = true }
                            .disabled(manifest?.native == nil || preparingNative)
                            .accessibilityIdentifier("library-order-open-picker")
                    }
                    HStack {
                        Button("验证持久化顺序") { Task { await audit() } }
                            .disabled(!ready || session.busy)
                            .accessibilityIdentifier("library-order-audit")
                        Spacer()
                        Text(preparingNative ? "正在修改测试旧照片" : (errorMessage ?? "隔离排序回归"))
                            .lineLimit(2)
                    }
                }
                .font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 9)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(errorMessage ?? "正在准备隔离图库排序回归").font(.system(size: 13))
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(MobileTheme.background).foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark).tint(MobileTheme.accent)
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("图库排序回归状态")
                .accessibilityValue(snapshot())
                .accessibilityIdentifier("library-order-state")
                .allowsHitTesting(false)
        }
        .sheet(isPresented: $showsPicker) {
            MobilePhotoPicker(onCancel: { showsPicker = false }, onImport: { _ in showsPicker = false })
        }
        .task { await open() }
        #else
        Text("图库排序回归仅限模拟器")
        #endif
    }

    private func open() async {
        #if targetEnvironment(simulator)
        guard !started else { return }; started = true
        do {
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "--filmsim-library-order-experiment"), flag + 1 < arguments.count else {
                throw LibraryOrderFailure("缺少排序回归目录")
            }
            let name = arguments[flag + 1]
            let prefix = "FilmSimLibraryOrderExperiment-"
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"), name.hasPrefix(prefix),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  !name.contains("/"), !name.contains("..") else {
                throw LibraryOrderFailure("排序回归只能使用模拟器隔离目录")
            }
            let root = documents.appendingPathComponent(name, isDirectory: true)
            guard MobileLibrary.folder.standardizedFileURL == root.appendingPathComponent("Library", isDirectory: true).standardizedFileURL else {
                throw LibraryOrderFailure("生产照片库没有切换到隔离排序目录")
            }
            let normal = documents.appendingPathComponent("FilmSim", isDirectory: true)
            self.root = root; protectedLibrary = normal
            let preparation = try await Task.detached(priority: .utility) {
                try LibraryOrderingDisk.prepare(root: root, normal: normal)
            }.value
            let model = MobileSession(); session = model
            for _ in 0..<1000 {
                if model.libraryReady { break }
                if let error = model.error { throw LibraryOrderFailure(error) }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.libraryReady else { throw LibraryOrderFailure("隔离图库读取超时") }
            seededThumbnails = model.photos.filter { model.thumbnailURL(for: $0) != $0.thumbnailURL }.count
            if let existing = preparation.manifest {
                guard Set(existing.records.map(\.id)) == Set(model.photos.map(\.id)) else {
                    throw LibraryOrderFailure("持久化排序样本与图库记录不一致")
                }
                manifest = existing
            } else {
                guard model.photos.isEmpty else { throw LibraryOrderFailure("新排序目录含未知图库记录") }
                await model.importURLs(preparation.files)
                if let error = model.error { throw LibraryOrderFailure(error) }
                guard model.photos.count == 4, model.photos.allSatisfy({ $0.addedAt != nil }) else {
                    throw LibraryOrderFailure("生产导入没有为每张照片记录加入 App 的时间")
                }
                let roles = ["A", "B", "C", "D"]
                let times: [Double] = [1000, 3000, 2000, 3000]
                var records: [LibraryOrderRecord] = []
                for (index, role) in roles.enumerated() {
                    let name = preparation.files[index].lastPathComponent
                    guard let slot = model.photos.firstIndex(where: { $0.filename == name }) else {
                        throw LibraryOrderFailure("生产导入丢失排序样本")
                    }
                    model.photos[slot].addedAt = Date(timeIntervalSince1970: times[index])
                    model.photos[slot].isFavorite = role == "A" || role == "D"
                    let photo = model.photos[slot]
                    records.append(LibraryOrderRecord(role: role, id: photo.id, filename: photo.filename,
                        addedAt: photo.addedAt!, capturedAt: photo.capturedAt, isRAW: photo.isRAW, isFavorite: photo.isFavorite))
                }
                guard let aShot = records.first(where: { $0.role == "A" })?.capturedAt,
                      let bShot = records.first(where: { $0.role == "B" })?.capturedAt,
                      aShot > bShot else { throw LibraryOrderFailure("PNG 原片没有保留相互矛盾的实际 EXIF 拍摄日期") }
                try await model.renderer.persist(model.photos)
                let value = LibraryOrderManifest(records: records, protectedFingerprint: preparation.fingerprint, native: nil)
                try await Task.detached(priority: .utility) { try LibraryOrderingDisk.save(value, root: root) }.value
                manifest = value
            }
            ready = true
        } catch { errorMessage = error.localizedDescription }
        #endif
    }

    private func prepareNativeAssets() async {
        guard ready, !preparingNative, let root, var value = manifest, value.native == nil else { return }
        preparingNative = true; errorMessage = nil
        defer { preparingNative = false }
        do {
            var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if authorization == .notDetermined {
                authorization = await withCheckedContinuation { continuation in
                    PHPhotoLibrary.requestAuthorization(for: .readWrite) { continuation.resume(returning: $0) }
                }
            }
            guard authorization == .authorized || authorization == .limited else {
                throw LibraryOrderFailure("排序样本需要模拟器照片读写权限")
            }
            let native = try await LibraryOrderingDisk.createNativeAssets(root: root)
            guard native.oldCreation < native.newCreation, native.oldModification > native.newModification else {
                throw LibraryOrderFailure("PhotoKit 未形成旧拍摄照片最近修改的真实时间对照")
            }
            value.native = native
            let completed = value
            try await Task.detached(priority: .utility) { try LibraryOrderingDisk.save(completed, root: root) }.value
            manifest = value
        } catch { errorMessage = error.localizedDescription }
    }

    private func audit() async {
        guard ready, let root, let normal = protectedLibrary, let manifest, let session, !session.busy else { return }
        do {
            await session.flushEdits()
            let result = try await Task.detached(priority: .utility) {
                try LibraryOrderingDisk.audit(manifest, root: root, normal: normal)
            }.value
            auditPassed = result
            if !result { errorMessage = "排序元数据或受保护图库发生变化" }
        } catch { errorMessage = error.localizedDescription; auditPassed = false }
        auditVersion += 1
    }

    private func snapshot() -> String {
        struct State: Encodable {
            let ready: Bool
            let filter: String
            let records: [LibraryOrderRecord]
            let expectedAll: [String]
            let expectedFavorites: [String]
            let expectedRAW: [String]
            let backingIDs: [String]
            let native: NativeLibraryOrderAssets?
            let auditVersion: Int
            let auditPassed: Bool?
            let seededThumbnails: Int
            let error: String?
        }
        func ids(_ roles: [String]) -> [String] {
            roles.compactMap { role in manifest?.records.first { $0.role == role }?.id.uuidString }
        }
        let value = State(ready: ready, filter: filter.rawValue, records: manifest?.records ?? [],
            expectedAll: ids(["D", "B", "C", "A"]), expectedFavorites: ids(["D", "A"]), expectedRAW: ids(["D", "C"]),
            backingIDs: session?.photos.map { $0.id.uuidString } ?? [], native: manifest?.native,
            auditVersion: auditVersion, auditPassed: auditPassed, seededThumbnails: seededThumbnails,
            error: errorMessage ?? session?.error)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

private enum LibraryOrderingDisk {
    struct Preparation: Sendable {
        let files: [URL]
        let fingerprint: String
        let manifest: LibraryOrderManifest?
    }

    static func prepare(root: URL, normal: URL) throws -> Preparation {
        let fixtures = root.appendingPathComponent("Fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Results"), withIntermediateDirectories: true)
        let source = fixtures.appendingPathComponent("source.dng")
        let file = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard file.isRegularFile == true, file.isSymbolicLink != true else {
            throw LibraryOrderFailure("排序回归缺少独立的 Fixtures/source.dng")
        }
        let fingerprint = try protectedFingerprint(normal)
        let manifestURL = root.appendingPathComponent("Results/manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            let manifest = try JSONDecoder().decode(LibraryOrderManifest.self, from: Data(contentsOf: manifestURL))
            guard manifest.protectedFingerprint == fingerprint else { throw LibraryOrderFailure("普通图库已变化，请使用新的隔离回归目录") }
            return Preparation(files: [], fingerprint: fingerprint, manifest: manifest)
        }
        let a = fixtures.appendingPathComponent("A_newest_shot_oldest_added.png")
        let b = fixtures.appendingPathComponent("B_old_shot_newly_added.png")
        let c = fixtures.appendingPathComponent("C_raw_earlier_added.dng")
        let d = fixtures.appendingPathComponent("D_raw_latest_added_tie.dng")
        try makeImage(a, jpeg: false, date: "2035:01:01 12:00:00", color: [205, 75, 60])
        try makeImage(b, jpeg: false, date: "1990:01:01 12:00:00", color: [60, 145, 215])
        if !FileManager.default.fileExists(atPath: c.path) { try FileManager.default.copyItem(at: source, to: c) }
        if !FileManager.default.fileExists(atPath: d.path) { try FileManager.default.copyItem(at: source, to: d) }
        return Preparation(files: [a, b, c, d], fingerprint: fingerprint, manifest: nil)
    }

    static func save(_ manifest: LibraryOrderManifest, root: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: root.appendingPathComponent("Results/manifest.json"), options: .atomic)
    }

    static func audit(_ manifest: LibraryOrderManifest, root: URL, normal: URL) throws -> Bool {
        let photos = try JSONDecoder().decode([MobilePhoto].self,
            from: Data(contentsOf: root.appendingPathComponent("Library/library.json")))
        let recordsMatch = manifest.records.allSatisfy { record in
            photos.contains { $0.id == record.id && $0.addedAt == record.addedAt && $0.capturedAt == record.capturedAt &&
                $0.isRAW == record.isRAW && $0.isFavorite == record.isFavorite }
        }
        let intact = try protectedFingerprint(normal) == manifest.protectedFingerprint
        let passed = photos.count == 4 && recordsMatch && intact
        let audit: [String: Any] = ["passed": passed, "recordsMatch": recordsMatch, "protectedLibraryIntact": intact,
            "backingIDs": photos.map { $0.id.uuidString }]
        try JSONSerialization.data(withJSONObject: audit, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("Results/audit.json"), options: .atomic)
        return passed
    }

    static func createNativeAssets(root: URL) async throws -> NativeLibraryOrderAssets {
        let suffix = UUID().uuidString
        let oldFile = root.appendingPathComponent("Fixtures/FilmSimOrder-\(suffix)-old.jpg")
        let newFile = root.appendingPathComponent("Fixtures/FilmSimOrder-\(suffix)-new.jpg")
        try await Task.detached(priority: .utility) {
            try makeImage(oldFile, jpeg: true, date: "2000:01:01 12:00:00", color: [200, 110, 50])
            try makeImage(newFile, jpeg: true, date: "2025:01:01 12:00:00", color: [70, 180, 110])
        }.value
        let oldDate = Date(timeIntervalSince1970: 946_728_000)
        let newDate = Date().addingTimeInterval(-86400)
        let oldID = try await createAsset(file: oldFile, date: oldDate)
        let newID = try await createAsset(file: newFile, date: newDate)
        // A real content edit, rather than a guessed effect of favoriting,
        // establishes the older shot's later modification timestamp.
        try await Task.sleep(for: .milliseconds(1200))
        guard let oldAsset = PHAsset.fetchAssets(withLocalIdentifiers: [oldID], options: nil).firstObject else {
            throw LibraryOrderFailure("无法读取刚创建的排序旧照片")
        }
        let input: PHContentEditingInput = try await withCheckedThrowingContinuation { continuation in
            let options = PHContentEditingInputRequestOptions(); options.isNetworkAccessAllowed = false
            oldAsset.requestContentEditingInput(with: options) { input, _ in
                if let input { continuation.resume(returning: input) }
                else { continuation.resume(throwing: LibraryOrderFailure("无法准备排序样本的内容修改")) }
            }
        }
        let output = PHContentEditingOutput(contentEditingInput: input)
        try FileManager.default.copyItem(at: oldFile, to: output.renderedContentURL)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.liyang.filmsim.ordering-regression",
            formatVersion: "1", data: Data("controlled-old-shot-edit".utf8))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: oldAsset).contentEditingOutput = output
            } completionHandler: { success, error in
                if success { continuation.resume() }
                else { continuation.resume(throwing: error ?? LibraryOrderFailure("系统未完成排序样本修改")) }
            }
        }
        guard let old = PHAsset.fetchAssets(withLocalIdentifiers: [oldID], options: nil).firstObject,
              let new = PHAsset.fetchAssets(withLocalIdentifiers: [newID], options: nil).firstObject,
              let oldCreation = old.creationDate, let newCreation = new.creationDate,
              let oldModification = old.modificationDate, let newModification = new.modificationDate else {
            throw LibraryOrderFailure("PhotoKit 未返回完整的创建与修改时间")
        }
        return NativeLibraryOrderAssets(oldID: oldID, newID: newID, oldCreation: oldCreation, newCreation: newCreation,
            oldModification: oldModification, newModification: newModification)
    }

    private static func createAsset(file: URL, date: Date) async throws -> String {
        let identifier = LibraryOrderIdentifier()
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = date
                let options = PHAssetResourceCreationOptions(); options.originalFilename = file.lastPathComponent
                options.shouldMoveFile = false
                request.addResource(with: .photo, fileURL: file, options: options)
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            } completionHandler: { success, error in
                if success, let id = identifier.get() { continuation.resume(returning: id) }
                else { continuation.resume(throwing: error ?? LibraryOrderFailure("系统未创建排序样本")) }
            }
        }
    }

    private static func makeImage(_ url: URL, jpeg: Bool, date: String, color: [UInt8]) throws {
        let width = 360, height = 240
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let offset = (y * width + x) * 4
            pixels[offset] = color[0] &+ UInt8(x % 40)
            pixels[offset + 1] = color[1] &+ UInt8(y % 40)
            pixels[offset + 2] = color[2]
        } }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL,
                (jpeg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else {
            throw LibraryOrderFailure("无法生成隔离排序图像")
        }
        CGImageDestinationAddImage(destination, image,
            [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw LibraryOrderFailure("无法保存隔离排序图像") }
    }

    private static func protectedFingerprint(_ directory: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: directory.path) else { return "absent" }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else {
            throw LibraryOrderFailure("无法检查受保护普通图库")
        }
        var rows: [String] = []
        for case let file as URL in enumerator {
            let value = try file.resourceValues(forKeys: keys)
            if value.isRegularFile == true {
                rows.append(String(file.path.dropFirst(directory.path.count)) + "|\(value.fileSize ?? -1)|\(value.contentModificationDate?.timeIntervalSince1970 ?? -1)")
            }
        }
        return SHA256.hash(data: Data(rows.sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private final class LibraryOrderIdentifier: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ value: String?) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
