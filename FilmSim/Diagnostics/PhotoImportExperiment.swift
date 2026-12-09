#if DEBUG
import SwiftUI
import Photos
import UniformTypeIdentifiers
import ImageIO
import CryptoKit
import CoreImage
import Metal

/// Creates only named regression assets in Simulator Photos. User/device
/// libraries are never fixture sources or destinations for this entry point.
@MainActor
struct PhotoImportExperimentView: View {
    private struct ResourceRecord: Codable, Sendable {
        let type: Int
        let filename: String
        let uti: String
    }
    private struct AssetRecord: Codable, Sendable {
        let id: String
        let kind: String
        let expectedRAW: Bool
        let expectedSHA256: String
        var resources: [ResourceRecord] = []
        var badgeRAW: Bool?
        var importedSHA256: String?
        var importedFilename: String?
        var importedTypeIdentifier: String?
        var nativeWidth: Int?
        var nativeHeight: Int?
        var decodedFiniteRGB: Int?
    }
    private struct Manifest: Codable, Sendable {
        let runPrefix: String
        let runID: String
        let sourceRAWSHA256: String
        let sourceJPEGSHA256: String
        var assets: [AssetRecord]
        var verificationPassed = false
    }
    private struct SelectionItem: Codable, Sendable {
        let id: String
        let kind: String
        let isRAW: Bool
        let sha256: String
        let filename: String
        let width: Int
        let height: Int
    }
    private struct SelectionReport: Codable {
        let status: String
        let identifiers: [String]
        let items: [SelectionItem]
        let error: String?
    }
    private struct ResourceInput: Sendable {
        let type: PHAssetResourceType
        let url: URL
        let filename: String
        let contentType: UTType
    }
    private final class IdentifierBox: @unchecked Sendable {
        private let lock = NSLock()
        private var identifier: String?
        func put(_ value: String?) { lock.lock(); identifier = value; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return identifier }
    }
    private struct ExperimentFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @State private var status = "准备导入资源回归"
    @State private var started = false
    @State private var ready = false
    @State private var busy = false
    @State private var showsPicker = false
    @State private var manifest: Manifest?
    @State private var manifestJSON = "{}"
    @State private var selectionJSON = "{}"
    @State private var runFolder: URL?

    var body: some View {
        #if targetEnvironment(simulator)
        VStack(spacing: 20) {
            Text(status).font(.system(size: 14))
            if ready {
                Text("测试照片已就绪")
                    .accessibilityIdentifier("photo-import-experiment-ready")
            }
            Button("打开照片选择") { showsPicker = true }
                .accessibilityIdentifier("photo-import-experiment-open-picker")
                .disabled(!ready || busy)
        }
        .preferredColorScheme(.dark)
        .overlay(alignment: .topLeading) {
            VStack(spacing: 0) {
                Color.clear.frame(width: 1,height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("照片导入测试清单")
                    .accessibilityValue(manifestJSON)
                    .accessibilityIdentifier("photo-import-experiment-manifest")
                Color.clear.frame(width: 1,height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("照片选择测试结果")
                    .accessibilityValue(selectionJSON)
                    .accessibilityIdentifier("photo-import-experiment-selection")
            }.allowsHitTesting(false)
        }
        .task { await run() }
        .sheet(isPresented: $showsPicker) {
            MobilePhotoPicker(onCancel: { showsPicker = false }, onImport: { identifiers in
                showsPicker = false
                Task { await verifySelection(identifiers) }
            })
        }
        #else
        Text("照片导入实验仅限模拟器")
        #endif
    }

    private func run() async {
        #if targetEnvironment(simulator)
        guard !started else { return }
        started = true
        do {
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "--filmsim-photo-import-experiment"), flag+1 < arguments.count else { return }
            let name = arguments[flag+1]
            let documents = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"), name.hasPrefix("FilmSimPhotoImportExperiment-"),
                  !name.contains("/"), !name.contains("..") else {
                throw ExperimentFailure(message: "拒绝在模拟器隔离目录外创建测试资产")
            }
            let root = documents.appendingPathComponent(name,isDirectory: true)
            let fixtures = root.appendingPathComponent("Fixtures",isDirectory: true)
            let files = try FileManager.default.contentsOfDirectory(at: fixtures,includingPropertiesForKeys: nil)
            let rawFiles = files.filter { MobileLibrary.rawExtensions.contains($0.pathExtension.lowercased()) }
            guard rawFiles.count == 1, let raw = rawFiles.first,
                  let jpeg = files.first(where: { ["jpg","jpeg"].contains($0.pathExtension.lowercased()) }) else {
                throw ExperimentFailure(message: "Fixtures 需要一张 RAW 和一张 JPEG 原文件")
            }
            let rawHash = try await Self.hash(raw), jpegHash = try await Self.hash(jpeg)
            let results = root.appendingPathComponent("Results",isDirectory: true)
            try FileManager.default.createDirectory(at: results,withIntermediateDirectories: true)
            let currentManifest = results.appendingPathComponent("manifest.json")
            var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if access == .notDetermined { access = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
            guard access == .authorized || access == .limited else {
                throw ExperimentFailure(message: "测试需要模拟器照片读写权限")
            }
            var value: Manifest
            let reused = FileManager.default.fileExists(atPath: currentManifest.path)
            if reused {
                let existing = try JSONDecoder().decode(Manifest.self,from: Data(contentsOf: currentManifest))
                guard existing.assets.count == 4, Set(existing.assets.map(\.id)).count == 4,
                      existing.sourceRAWSHA256 == rawHash, existing.sourceJPEGSHA256 == jpegHash,
                      UUID(uuidString: existing.runID) != nil else {
                    throw ExperimentFailure(message: "已有测试清单不完整或样本改变，请使用新的隔离目录名称")
                }
                value = existing
            } else {
                guard PHAssetCreationRequest.supportsAssetResourceTypes([
                    NSNumber(value: PHAssetResourceType.photo.rawValue),NSNumber(value: PHAssetResourceType.alternatePhoto.rawValue)]) else {
                    throw ExperimentFailure(message: "模拟器不支持原生 RAW+JPEG 资源组合")
                }
                let runID = UUID().uuidString
                value = Manifest(runPrefix: "FilmSimImport-"+runID,runID: runID,
                    sourceRAWSHA256: rawHash,sourceJPEGSHA256: jpegHash,assets: [])
            }
            let output = results.appendingPathComponent("Run-"+value.runID,isDirectory: true)
            try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
            runFolder = output
            if !reused {
                let prefix = value.runPrefix
                let rawExtension = raw.pathExtension.lowercased()
                let rawType = UTType(filenameExtension: raw.pathExtension) ?? .rawImage
                // Historical kind names stay stable for the existing picker UI
                // tests. Resource filenames always describe the actual RAW.
                let specs: [(String,Bool,[ResourceInput],Bool?)] = [
                    ("singleDNG",true,[.init(type:.photo,url:raw,filename:prefix+"-single."+rawExtension,contentType:rawType)],nil),
                    ("dngPrimaryPair",true,[.init(type:.photo,url:raw,filename:prefix+"-raw-primary."+rawExtension,contentType:rawType),
                        .init(type:.alternatePhoto,url:jpeg,filename:prefix+"-raw-primary.jpg",contentType:.jpeg)],true),
                    ("jpegPrimaryPair",true,[.init(type:.photo,url:jpeg,filename:prefix+"-jpeg-primary.jpg",contentType:.jpeg),
                        .init(type:.alternatePhoto,url:raw,filename:prefix+"-jpeg-primary."+rawExtension,contentType:rawType)],false),
                    ("jpeg",false,[.init(type:.photo,url:jpeg,filename:prefix+"-single.jpg",contentType:.jpeg)],nil)
                ]
                for (index,spec) in specs.enumerated() {
                    status = "创建测试资产 \(index+1) / 4"
                    let identifier = try await Self.create(spec.2,date: Date().addingTimeInterval(Double(index)),rawPrimary: spec.3)
                    value.assets.append(.init(id: identifier,kind: spec.0,expectedRAW: spec.1,expectedSHA256: spec.1 ? rawHash : jpegHash))
                    try save(value,to: currentManifest,also: output.appendingPathComponent("manifest.json"))
                }
            }
            // A saved pass is not evidence for the current importer. Reuse only
            // the native assets; repeat all resource reads and hashes each run.
            value.verificationPassed = false
            for index in value.assets.indices {
                value.assets[index].resources = []
                value.assets[index].badgeRAW = nil
                value.assets[index].importedSHA256 = nil
                value.assets[index].importedFilename = nil
                value.assets[index].importedTypeIdentifier = nil
                value.assets[index].nativeWidth = nil
                value.assets[index].nativeHeight = nil
                value.assets[index].decodedFiniteRGB = nil
            }
            try save(value,to: currentManifest,also: output.appendingPathComponent("manifest.json"))
            let importer = MobilePhotoAssetImporter()
            for index in value.assets.indices {
                status = "验证原始资源 \(index+1) / 4"
                let record = value.assets[index]
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [record.id],options: nil).firstObject else {
                    throw ExperimentFailure(message: "本次测试资产不可见：\(record.kind)")
                }
                value.assets[index].resources = PHAssetResource.assetResources(for: asset).map(Self.describe)
                let badge = MobilePhotoAssetImporter.containsRAW(asset)
                value.assets[index].badgeRAW = badge
                guard badge == record.expectedRAW else { throw ExperimentFailure(message: "RAW 标记与真实资源不符：\(record.kind)") }
                let file = try await importer.importAsset(identifier: record.id)
                defer { MobilePhotoAssetImporter.discardTemporaryFile(file) }
                let hash = try await Self.hash(file)
                guard hash == record.expectedSHA256 else { throw ExperimentFailure(message: "导入内容不是期望原资源：\(record.kind)") }
                value.assets[index].importedSHA256 = hash
                value.assets[index].importedFilename = file.lastPathComponent
                if let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
                    value.assets[index].importedTypeIdentifier = CGImageSourceGetType(source) as String?
                }
                if record.expectedRAW {
                    let decoded = try await Self.verifyRAW(file)
                    guard file.pathExtension.lowercased() == raw.pathExtension.lowercased() else {
                        throw ExperimentFailure(message: "RAW 原片扩展名没有保留")
                    }
                    value.assets[index].nativeWidth = decoded.width
                    value.assets[index].nativeHeight = decoded.height
                    value.assets[index].decodedFiniteRGB = decoded.finiteRGB
                }
                try save(value,to: currentManifest,also: output.appendingPathComponent("manifest.json"))
                print("FilmSim photo import experiment: PASS \(record.kind) RAW=\(badge) sha256=\(hash)")
            }
            value.verificationPassed = true
            try save(value,to: currentManifest,also: output.appendingPathComponent("manifest.json"))
            manifest = value; manifestJSON = try Self.json(value)
            ready = true; status = "四种真实资源验证通过"
            print("FilmSim photo import experiment: READY \(reused ? "reaudited" : "created") \(value.runPrefix)")
            if arguments.contains("--open-picker") { showsPicker = true }
        } catch {
            status = error.localizedDescription
            print("FilmSim photo import experiment: FAIL \(error.localizedDescription)")
        }
        #endif
    }

    private func verifySelection(_ identifiers: [String]) async {
        #if targetEnvironment(simulator)
        guard let manifest,let output = runFolder,!busy else { return }
        busy = true; defer { busy = false }
        var items: [SelectionItem] = []
        do {
            guard !identifiers.isEmpty, Set(identifiers).count == identifiers.count,
                  identifiers.allSatisfy({ id in manifest.assets.contains { $0.id == id } }) else {
                throw ExperimentFailure(message: "选择包含重复项或本次测试之外的资产")
            }
            selectionJSON = try Self.json(SelectionReport(status:"running",identifiers:identifiers,items:[],error:nil))
            let importer = MobilePhotoAssetImporter()
            for (index,identifier) in identifiers.enumerated() {
                status = "验证所选顺序 \(index+1) / \(identifiers.count)"
                let expected = manifest.assets.first { $0.id == identifier }!
                let file = try await importer.importAsset(identifier: identifier)
                defer { MobilePhotoAssetImporter.discardTemporaryFile(file) }
                let hash = try await Self.hash(file)
                guard hash == expected.expectedSHA256 else { throw ExperimentFailure(message:"选择导入的原始资源不符") }
                let photo = try autoreleasepool { try MobileLibrary.importFile(file) }
                defer {
                    try? FileManager.default.removeItem(at: photo.sourceURL)
                    try? FileManager.default.removeItem(at: photo.thumbnailURL)
                }
                guard photo.isRAW == expected.expectedRAW,photo.width > 0,photo.height > 0 else {
                    throw ExperimentFailure(message:"图库实际导入的 RAW 状态或尺寸不符")
                }
                items.append(.init(id:identifier,kind:expected.kind,isRAW:photo.isRAW,sha256:hash,
                    filename:photo.filename,width:photo.width,height:photo.height))
            }
            let report = SelectionReport(status:"passed",identifiers:identifiers,items:items,error:nil)
            selectionJSON = try Self.json(report)
            try JSONEncoder().encode(report).write(to: output.appendingPathComponent("selection.json"),options:.atomic)
            status = "选择顺序与原片验证通过"
            print("FilmSim photo import experiment: SELECTION PASS \(items.map(\.kind))")
        } catch {
            let report = SelectionReport(status:"failed",identifiers:identifiers,items:items,error:error.localizedDescription)
            selectionJSON = (try? Self.json(report)) ?? "{}"
            try? JSONEncoder().encode(report).write(to: output.appendingPathComponent("selection.json"),options:.atomic)
            status = error.localizedDescription
            print("FilmSim photo import experiment: SELECTION FAIL \(error.localizedDescription)")
        }
        #endif
    }

    private func save(_ value: Manifest,to current: URL,also archival: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: archival,options:.atomic); try data.write(to: current,options:.atomic)
    }
    private nonisolated static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return String(decoding:try encoder.encode(value),as:UTF8.self)
    }
    private nonisolated static func hash(_ url: URL) async throws -> String {
        try await Task.detached(priority:.utility) {
            let file = try FileHandle(forReadingFrom:url); defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount:1024*1024),!data.isEmpty {
                try Task.checkCancellation(); hash.update(data:data)
            }
            return hash.finalize().map { String(format:"%02x",$0) }.joined()
        }.value
    }
    private struct RAWVerification: Sendable { let width: Int; let height: Int; let finiteRGB: Int }
    private nonisolated static func verifyRAW(_ url: URL) async throws -> RAWVerification {
        try await Task.detached(priority:.utility) {
            try autoreleasepool {
                guard let device = MTLCreateSystemDefaultDevice(),let raw = CIRAWFilter(imageURL:url),
                      raw.nativeSize.width > 0,raw.nativeSize.height > 0 else {
                    throw ExperimentFailure(message:"测试原片没有可用的 RAW 解码器")
                }
                let native = raw.nativeSize
                let swap = (5...8).contains(raw.orientation.rawValue)
                raw.scaleFactor = min(1,128/Float(max(native.width,native.height)))
                raw.boostAmount = 0; raw.boostShadowAmount = 0
                raw.isGamutMappingEnabled = false; raw.localToneMapAmount = 0
                guard let image = raw.outputImage,!image.extent.isEmpty,!image.extent.isInfinite else {
                    throw ExperimentFailure(message:"测试 RAW 输出图像不可用")
                }
                let width = Int(image.extent.width),height = Int(image.extent.height)
                guard width > 0,height > 0,width <= 256,height <= 256 else {
                    throw ExperimentFailure(message:"测试 RAW 预览尺寸超出预算")
                }
                let context = CIContext(mtlDevice:device,options:[.cacheIntermediates:false])
                var pixels = [Float](repeating:0,count:width*height*4)
                pixels.withUnsafeMutableBytes { bytes in
                    context.render(image,toBitmap:bytes.baseAddress!,rowBytes:width*16,
                        bounds:CGRect(x:image.extent.minX,y:image.extent.minY,width:CGFloat(width),height:CGFloat(height)),
                        format:.RGBAf,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
                }
                var finite = 0,nonzero = 0
                for index in stride(from:0,to:pixels.count,by:4) {
                    for channel in 0..<3 {
                        let value = pixels[index+channel]
                        if value.isFinite { finite += 1; if abs(value) > 0.000001 { nonzero += 1 } }
                    }
                }
                guard finite == width*height*3,nonzero > 0 else {
                    throw ExperimentFailure(message:"测试 RAW 没有解码出有效非空 RGB")
                }
                return RAWVerification(width:Int(swap ? native.height : native.width),
                    height:Int(swap ? native.width : native.height),finiteRGB:finite)
            }
        }.value
    }
    private nonisolated static func describe(_ resource: PHAssetResource) -> ResourceRecord {
        let filename: String
        if #available(iOS 27,*) { filename = resource.filename ?? "unknown" }
        else { filename = resource.originalFilename }
        let uti: String
        if #available(iOS 26,*) { uti = resource.contentType.identifier }
        else { uti = resource.uniformTypeIdentifier }
        return ResourceRecord(type:resource.type.rawValue,filename:filename,uti:uti)
    }
    private nonisolated static func create(_ inputs: [ResourceInput],date: Date,rawPrimary: Bool?) async throws -> String {
        let box = IdentifierBox()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = date
            for input in inputs {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = input.filename; options.shouldMoveFile = false
                if #available(iOS 26,*) { options.contentType = input.contentType }
                else { options.uniformTypeIdentifier = input.contentType.identifier }
                request.addResource(with:input.type,fileURL:input.url,options:options)
            }
            if #available(iOS 27,*),let rawPrimary { request.originalResourceChoice = rawPrimary ? .raw : .compressed }
            box.put(request.placeholderForCreatedAsset?.localIdentifier)
        }
        guard let identifier = box.get() else { throw ExperimentFailure(message:"创建未返回测试资产ID") }
        return identifier
    }
}
#endif
