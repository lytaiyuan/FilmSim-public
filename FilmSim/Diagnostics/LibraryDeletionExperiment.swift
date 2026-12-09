#if DEBUG
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// Uses the actual root UI, session and storage transaction, with a launch-time
/// Simulator-only library directory. It never requests Photos permission.
@MainActor
struct LibraryDeletionExperimentView: View {
    private struct Record: Codable, Sendable {
        let id: String
        let filename: String
        let relativeSource: String
        let fixtureName: String
        let fixtureSHA256: String
    }
    private struct Manifest: Codable, Sendable {
        let name: String
        let records: [Record]
        let protectedLibraryFingerprint: String
        let protectedExportName: String
        let protectedExportSHA256: String
    }
    private struct Audit: Codable, Sendable {
        let persistedIDs: [String]
        let sourcesExistingIDs: [String]
        let thumbnailsExistingIDs: [String]
        let fixtureFilesIntact: Bool
        let protectedExportIntact: Bool
        let defaultLibraryIntact: Bool
        let passed: Bool
    }
    private struct State: Encodable {
        let ready: Bool
        let root: String
        let records: [Record]
        let liveIDs: [String]
        let pickedIDs: [String]
        let selection: String?
        let isSelecting: Bool
        let isDeleting: Bool
        let busy: Bool
        let auditVersion: Int
        let audit: Audit?
        let error: String?
    }
    private struct ExperimentFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @State private var session: MobileSession?
    @State private var manifest: Manifest?
    @State private var root: URL?
    @State private var library: URL?
    @State private var protectedLibrary: URL?
    @State private var auditResult: Audit?
    @State private var auditVersion = 0
    @State private var started = false
    @State private var ready = false
    @State private var auditing = false
    @State private var status = "正在准备隔离照片库"
    @State private var failure: String?

    var body: some View {
        #if targetEnvironment(simulator)
        VStack(spacing: 0) {
            if let session {
                MobileRootView(session: session).mobileSceneLifecycle(session: session)
                HStack {
                    Button("验证磁盘") { Task { await audit() } }
                        .accessibilityIdentifier("library-deletion-experiment-audit")
                        .disabled(session.busy || auditing)
                    Button("错误提示") { session.error = "隔离照片库错误提示回归" }
                        .accessibilityIdentifier("library-deletion-experiment-error")
                        .disabled(session.busy || auditing)
                    Spacer()
                    Text(status).font(.system(size: 10)).lineLimit(1)
                    if ready {
                        Text("就绪").font(.system(size: 10))
                            .accessibilityIdentifier("library-deletion-experiment-ready")
                    }
                }
                .font(.system(size: 12)).padding(.horizontal, 16).frame(height: 32)
            } else { ProgressView(status).frame(maxWidth: .infinity,maxHeight: .infinity) }
        }
        .background(MobileTheme.background).foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1,height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("隔离删除回归状态")
                .accessibilityValue(snapshot())
                .accessibilityIdentifier("library-deletion-experiment-state")
                .allowsHitTesting(false)
        }
        .task { await open() }
        #else
        Text("删除回归实验仅限模拟器")
        #endif
    }

    private func open() async {
        #if targetEnvironment(simulator)
        guard !started else { return }; started = true
        do {
            let args = ProcessInfo.processInfo.arguments
            guard let flag = args.firstIndex(of: "--filmsim-library-deletion-experiment"),flag+1 < args.count else {
                throw ExperimentFailure(message: "缺少隔离库名称")
            }
            let name = args[flag+1]
            let documents = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0]
            guard documents.path.contains("CoreSimulator"),name.hasPrefix("FilmSimLibraryDeletionExperiment-"),
                  name.count > "FilmSimLibraryDeletionExperiment-".count,!name.contains("/"),!name.contains("..") else {
                throw ExperimentFailure(message: "拒绝在模拟器专用隔离目录外执行删除实验")
            }
            let experiment = documents.appendingPathComponent(name,isDirectory: true)
            let isolated = experiment.appendingPathComponent("Library",isDirectory: true)
            // The view cannot construct a session until the production URL
            // resolver independently confirms this exact isolated destination.
            guard MobileLibrary.folder.standardizedFileURL == isolated.standardizedFileURL else {
                throw ExperimentFailure(message: "生产照片库未切换到本次隔离目录，拒绝创建 Session")
            }
            root = experiment; library = isolated
            let normal = documents.appendingPathComponent("FilmSim",isDirectory: true)
            protectedLibrary = normal
            let results = experiment.appendingPathComponent("Results",isDirectory: true)
            let manifestURL = results.appendingPathComponent("manifest.json")
            let existing: Manifest?
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                existing = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:manifestURL))
                guard existing?.name == name,existing?.records.count == 3 else {
                    throw ExperimentFailure(message: "已有隔离清单无效，请使用新的实验名称")
                }
            } else {
                guard !FileManager.default.fileExists(atPath: isolated.path) else {
                    throw ExperimentFailure(message: "隔离库已存在但没有清单，拒绝覆盖，请使用新的实验名称")
                }
                existing = nil
            }
            try FileManager.default.createDirectory(at: results,withIntermediateDirectories: true)
            let protectedFingerprint = try await Self.fingerprint(normal)
            let fixtures = experiment.appendingPathComponent("Fixtures",isDirectory: true)
            if existing == nil {
                try FileManager.default.createDirectory(at: fixtures,withIntermediateDirectories: true)
                for index in 0..<3 {
                    let destination = fixtures.appendingPathComponent(String(format:"%02d-delete-fixture.png",index+1))
                    guard !FileManager.default.fileExists(atPath: destination.path) else {
                        throw ExperimentFailure(message: "拒绝覆盖已有外部测试原片")
                    }
                    try Self.makeFixture(destination,index:index)
                }
            }
            let value = MobileSession()
            // Exercise an immediate startup flush, before initial loading can
            // resume on MainActor. Existing records must survive relaunch.
            guard !value.libraryReady else { throw ExperimentFailure(message: "未覆盖启动期保存边界") }
            await value.flushEdits()
            while !value.libraryReady { try await Task.sleep(for:.milliseconds(10)) }
            if let existing {
                manifest = existing
            } else {
                guard value.photos.isEmpty else { throw ExperimentFailure(message: "新隔离库不是空库") }
                let inputs = (0..<3).map { fixtures.appendingPathComponent(String(format:"%02d-delete-fixture.png",$0+1)) }
                await value.importURLs(inputs)
                guard value.error == nil,value.photos.count == 3 else {
                    throw ExperimentFailure(message:value.error ?? "真实 Session 未成功导入三张测试原片")
                }
                var records: [Record] = []
                for photo in value.photos {
                    records.append(Record(id:photo.id.uuidString,filename:photo.filename,relativeSource:photo.relativeSource,
                        fixtureName:photo.filename,fixtureSHA256:try await Self.hash(fixtures.appendingPathComponent(photo.filename))))
                }
                let exportName = "Exports/protected-test-export.txt"
                let exportURL = isolated.appendingPathComponent(exportName)
                try Data("FilmSim isolated export must survive library deletion.\n".utf8).write(to:exportURL,options:.withoutOverwriting)
                let seeded = Manifest(name:name,records:records,protectedLibraryFingerprint:protectedFingerprint,
                    protectedExportName:exportName,protectedExportSHA256:try await Self.hash(exportURL))
                try JSONEncoder().encode(seeded).write(to:manifestURL,options:.atomic)
                manifest = seeded
                // A library deletion must also clear an already selected item.
                value.selection = value.photos.first?.id
            }
            session = value
            await audit()
            guard auditResult?.passed == true else { throw ExperimentFailure(message:failure ?? "初始磁盘验证失败") }
            ready = true
            print("FilmSim library deletion experiment: READY \(name) live=\(value.photos.count)")
        } catch {
            failure = error.localizedDescription; status = error.localizedDescription
            print("FilmSim library deletion experiment: FAIL \(error.localizedDescription)")
        }
        #endif
    }

    private func audit() async {
        guard let session,let manifest,let root,let library,let protectedLibrary,!auditing else { return }
        auditing = true; defer { auditing = false }
        do {
            let saved = try await session.renderer.loadLibrary()
            let persistedIDs = saved.map { $0.id.uuidString }.sorted()
            let sourceIDs = manifest.records.filter {
                FileManager.default.fileExists(atPath:library.appendingPathComponent($0.relativeSource).path)
            }.map(\.id).sorted()
            let thumbnailIDs = manifest.records.filter {
                FileManager.default.fileExists(atPath:library.appendingPathComponent("Thumbnails/\($0.id).jpg").path)
            }.map(\.id).sorted()
            var fixturesIntact = true
            for record in manifest.records {
                let file = root.appendingPathComponent("Fixtures/"+record.fixtureName)
                if try await Self.hash(file) != record.fixtureSHA256 { fixturesIntact = false }
            }
            let exportIntact = try await Self.hash(library.appendingPathComponent(manifest.protectedExportName)) == manifest.protectedExportSHA256
            let normalIntact = try await Self.fingerprint(protectedLibrary) == manifest.protectedLibraryFingerprint
            let liveIDs = session.photos.map { $0.id.uuidString }.sorted()
            let passed = persistedIDs == liveIDs && sourceIDs == persistedIDs && thumbnailIDs == persistedIDs &&
                fixturesIntact && exportIntact && normalIntact
            auditResult = Audit(persistedIDs:persistedIDs,sourcesExistingIDs:sourceIDs,thumbnailsExistingIDs:thumbnailIDs,
                fixtureFilesIntact:fixturesIntact,protectedExportIntact:exportIntact,defaultLibraryIntact:normalIntact,passed:passed)
            auditVersion += 1
            failure = passed ? nil : "磁盘/metadata/界面状态或受保护原片不一致"
            status = passed ? "磁盘验证通过" : "磁盘验证失败"
            let data = try JSONEncoder().encode(auditResult)
            try data.write(to:root.appendingPathComponent("Results/audit.json"),options:.atomic)
            print("FilmSim library deletion experiment: AUDIT \(auditVersion) pass=\(passed) live=\(liveIDs.count)")
        } catch {
            failure = error.localizedDescription; status = "磁盘验证失败"; auditResult = nil; auditVersion += 1
            print("FilmSim library deletion experiment: AUDIT FAIL \(error.localizedDescription)")
        }
    }

    private func snapshot() -> String {
        let value = State(ready:ready,root:library?.path ?? "",records:manifest?.records ?? [],
            liveIDs:session?.photos.map { $0.id.uuidString }.sorted() ?? [],
            pickedIDs:session?.picked.map(\.uuidString).sorted() ?? [],selection:session?.selection?.uuidString,
            isSelecting:session?.isSelecting ?? false,isDeleting:session?.isDeletingPhotos ?? false,
            busy:session?.busy ?? false,auditVersion:auditVersion,audit:auditResult,error:failure ?? session?.error)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding:data,as:UTF8.self)
    }

    private nonisolated static func hash(_ url: URL) async throws -> String {
        try await Task.detached(priority:.utility) {
            let file = try FileHandle(forReadingFrom:url); defer { try? file.close() }
            var digest = SHA256()
            while let data = try file.read(upToCount:1024*1024),!data.isEmpty { digest.update(data:data) }
            return digest.finalize().map { String(format:"%02x",$0) }.joined()
        }.value
    }
    /// Protect the normal Simulator library without reading or revealing its
    /// photographs: hash its file paths, sizes and modification timestamps.
    private nonisolated static func fingerprint(_ directory: URL) async throws -> String {
        try await Task.detached(priority:.utility) {
            try fingerprintOnDisk(directory)
        }.value
    }
    private nonisolated static func fingerprintOnDisk(_ directory: URL) throws -> String {
        guard FileManager.default.fileExists(atPath:directory.path) else { return "absent" }
        let keys: [URLResourceKey] = [.isRegularFileKey,.fileSizeKey,.contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at:directory,includingPropertiesForKeys:keys) else {
            throw ExperimentFailure(message:"无法检查受保护的模拟器照片库")
        }
        var rows: [String] = []
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys:Set(keys))
            if values.isRegularFile == true {
                rows.append(String(file.path.dropFirst(directory.path.count))+"|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)")
            }
        }
        return SHA256.hash(data:Data(rows.sorted().joined(separator:"\n").utf8)).map { String(format:"%02x",$0) }.joined()
    }
    private nonisolated static func makeFixture(_ url: URL,index: Int) throws {
        let width = 320,height = 240
        var pixels = [UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width {
            let position = (y*width+x)*4
            pixels[position] = UInt8((x+index*71)%256)
            pixels[position+1] = UInt8((y+index*53)%256)
            pixels[position+2] = UInt8(((x/20+y/20)%2)*120+index*30)
        } }
        guard let color = CGColorSpace(name:CGColorSpace.sRGB),
              let provider = CGDataProvider(data:Data(pixels) as CFData),
              let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                space:color,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,
                decode:nil,shouldInterpolate:false,intent:.defaultIntent),
              let writer = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else {
            throw ExperimentFailure(message:"无法创建隔离合成照片")
        }
        CGImageDestinationAddImage(writer,image,nil)
        guard CGImageDestinationFinalize(writer) else { throw ExperimentFailure(message:"无法保存隔离合成照片") }
    }
}
#endif
