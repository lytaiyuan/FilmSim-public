import Foundation
import CoreGraphics
import Darwin

enum MobileSignatureStoreError: Error, LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

/// Where a library entry came from. Raw values are persistence identities.
enum MobileSignatureSource: String, Codable, Sendable {
    case png
    case text

    var displayName: String {
        switch self {
        case .png: "PNG"
        case .text: "文字"
        }
    }
}

/// One entry in the local "my signatures" list. PNG entries only hold the
/// immutable content-addressed reference; the bytes live in Assets. Text
/// entries are stored only when the user explicitly saves them.
struct MobileSignatureLibraryEntry: Codable, Equatable, Sendable, Identifiable {
    static let maximumNameCharacters = 40
    static let maximumTextCharacters = 32

    var id: UUID
    var name: String
    var source: MobileSignatureSource
    /// PNG-only reference: digest, orientation-normalized size, visible bounds.
    var asset: MobileFrameSignatureAsset?
    /// Text-only signature content.
    var text: String
    /// Text-only style. Nil for PNG entries.
    var font: MobileSignatureFont?
    /// Text-only system-face weight. Nil for PNG entries.
    var weight: MobileSignatureWeight?
    /// Text-only stored colour identity ("auto" or a validated sRGB hex).
    var color: String?
    /// PNG-only: false means the PNG has a solid background, so paper will not
    /// show through. The editor turns this into the "has a solid background"
    /// hint rather than modifying the source bytes.
    var hasTransparentPixels: Bool?
    /// Bumped on rename and replace so a catalog can describe its own edit.
    var version: Int
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, source: MobileSignatureSource,
         asset: MobileFrameSignatureAsset? = nil, text: String = "",
         font: MobileSignatureFont? = nil, weight: MobileSignatureWeight? = nil,
         color: String? = nil, hasTransparentPixels: Bool? = nil, version: Int = 1,
         createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.source = source
        self.asset = asset
        self.text = text
        self.font = font
        self.weight = weight
        self.color = color
        self.hasTransparentPixels = hasTransparentPixels
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, source, asset, text, font, weight, color, hasTransparentPixels
        case version, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decode(UUID.self, forKey: .id)
        let rawName = try container.decode(String.self, forKey: .name)
        let decodedName: String
        do {
            decodedName = try Self.resolvedName(rawName, fallback: "")
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid signature entry name"))
        }
        let decodedSource = try container.decode(MobileSignatureSource.self, forKey: .source)
        let decodedAsset = try container.decodeIfPresent(MobileFrameSignatureAsset.self, forKey: .asset)
        let decodedText = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        let decodedFont = try container.decodeIfPresent(MobileSignatureFont.self, forKey: .font)
        let decodedWeight = try container.decodeIfPresent(MobileSignatureWeight.self, forKey: .weight)
        let decodedColor = try container.decodeIfPresent(String.self, forKey: .color)
        let decodedTransparent = try container.decodeIfPresent(Bool.self, forKey: .hasTransparentPixels)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard decodedVersion >= 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid signature entry version"))
        }
        let decodedCreated = try container.decode(Date.self, forKey: .createdAt)
        let decodedUpdated = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? decodedCreated
        guard decodedCreated.timeIntervalSinceReferenceDate.isFinite,
              decodedUpdated.timeIntervalSinceReferenceDate.isFinite else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid signature entry date"))
        }
        var resolvedAsset: MobileFrameSignatureAsset?
        var resolvedText = ""
        var resolvedFont: MobileSignatureFont?
        var resolvedWeight: MobileSignatureWeight?
        var resolvedColorValue: String?
        var resolvedTransparent: Bool?
        switch decodedSource {
        case .png:
            guard let decodedAsset, decodedAsset.isValid else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "PNG signature entry lacks a valid asset reference"))
            }
            guard decodedText.isEmpty, decodedFont == nil, decodedWeight == nil,
                  decodedColor == nil, let decodedTransparent else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "PNG signature entry contains text-only fields"))
            }
            resolvedAsset = decodedAsset
            resolvedTransparent = decodedTransparent
        case .text:
            guard decodedAsset == nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Text signature entry contains a PNG asset"))
            }
            let sanitized = MobileFrameTextOverride.sanitized(decodedText, for: .author)
            guard !sanitized.isEmpty, sanitized.count <= Self.maximumTextCharacters else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Text signature entry has invalid content"))
            }
            let font = decodedFont ?? .system
            let color = decodedColor ?? "auto"
            guard MobileSignatureColor(stored: color) != nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Text signature entry has an invalid colour"))
            }
            resolvedText = sanitized
            resolvedFont = font
            resolvedWeight = decodedWeight ?? .regular
            resolvedColorValue = color
        }
        id = decodedID
        name = decodedName
        source = decodedSource
        asset = resolvedAsset
        text = resolvedText
        font = resolvedFont
        weight = resolvedWeight
        color = resolvedColorValue
        hasTransparentPixels = resolvedTransparent
        version = decodedVersion
        createdAt = decodedCreated
        updatedAt = decodedUpdated
    }

    // MARK: - Sanitizing

    /// Removes control characters and collapses runs of whitespace. The name is
    /// display-only; it is never used to build a file path.
    static func sanitizedName(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                if scalar == "\n" || scalar == "\r" || scalar == "\t" { scalars.append(" ") }
            default:
                scalars.append(scalar)
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func sanitizedText(_ raw: String) -> String {
        MobileFrameTextOverride.sanitized(raw, for: .author)
    }

    /// Empty input falls back to a generic, non-private label; overlong names
    /// are reported instead of silently truncated.
    static func resolvedName(_ raw: String, fallback: String) throws -> String {
        let candidate = sanitizedName(raw)
        var resolved = candidate.isEmpty ? sanitizedName(fallback) : candidate
        if resolved.isEmpty { resolved = "签名" }
        guard resolved.count <= maximumNameCharacters else {
            throw MobileSignatureStoreError.message("签名名称不能超过 \(maximumNameCharacters) 个字符。")
        }
        return resolved
    }
}

/// Persisted signature library index. Only identity, naming and validated
/// geometry are stored; PNG bytes stay in content-addressed files and paths or
/// Base64 never enter the catalog.
struct MobileSignatureCatalog: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maximumEntryCount = 500

    var schemaVersion: Int
    var revision: Int
    var entries: [MobileSignatureLibraryEntry]
    /// sha256 -> removal date. Tombstones let the store keep an asset for a
    /// grace period and only delete it after the reference callback agrees.
    var removedAssets: [String: Date]

    init() {
        schemaVersion = Self.currentSchemaVersion
        revision = 0
        entries = []
        removedAssets = [:]
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, revision, entries, removedAssets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSchema = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        guard decodedSchema == Self.currentSchemaVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Unsupported signature catalog version"))
        }
        let decodedRevision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        guard decodedRevision >= 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid signature catalog revision"))
        }
        let decodedEntries = try container.decodeIfPresent([MobileSignatureLibraryEntry].self,
                                                            forKey: .entries) ?? []
        guard decodedEntries.count <= Self.maximumEntryCount else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Too many signature catalog entries"))
        }
        var ids = Set<UUID>()
        for entry in decodedEntries {
            guard ids.insert(entry.id).inserted else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Duplicate signature catalog identity"))
            }
        }
        let decodedRemoved = try container.decodeIfPresent([String: Date].self,
                                                           forKey: .removedAssets) ?? [:]
        guard decodedRemoved.count <= Self.maximumEntryCount else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Too many signature tombstones"))
        }
        for (digest, date) in decodedRemoved {
            guard MobileFrameSignatureAsset.isSHA256(digest),
                  date.timeIntervalSinceReferenceDate.isFinite else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Invalid signature tombstone"))
            }
        }
        schemaVersion = decodedSchema
        revision = decodedRevision
        entries = decodedEntries
        removedAssets = decodedRemoved
    }
}

/// A decoded, downsampled signature image. Immutable and safe to hold for a
/// whole band-render sequence so the PNG is decoded once per export.
struct MobileSignatureDecodedImage: Sendable {
    let sha256: String
    let image: CGImage
    let pixelWidth: Int
    let pixelHeight: Int
}

/// A bounded-cache pin. Hold it while a band renderer uses the image; call
/// release exactly once (a repeated release is a no-op).
struct MobileSignatureImageLease: Sendable {
    let decoded: MobileSignatureDecodedImage
    private let token: UUID
    private let store: MobileSignatureStore

    fileprivate init(decoded: MobileSignatureDecodedImage, token: UUID, store: MobileSignatureStore) {
        self.decoded = decoded
        self.token = token
        self.store = store
    }

    func release() async {
        await store.releaseDecodeLease(token)
    }
}

/// A validated PNG waiting in Staging for the user to confirm the import.
struct MobileSignatureStagedImport: Equatable, Sendable, Identifiable {
    let id: UUID
    let name: String
    let asset: MobileFrameSignatureAsset
    let hasTransparentPixels: Bool
    let byteCount: Int
}

/// Local personal-signature library. The actor serializes every file and
/// catalog mutation; the renderer can hold decoded images outside it.
///
/// Layout under the injectable root (default MobileLibrary.folder/FrameSignatures):
///   catalog.json (plus a best-effort catalog.json.bak recovery copy)
///   Assets/<sha256>.png      immutable content-addressed PNG bytes
///   Staging/<uuid>.partial   validated import waiting for confirmation
actor MobileSignatureStore {
    enum Checkpoint: Sendable {
        case assetPublished
        case beforeCatalogWrite
        case catalogPublished
    }

    static let directoryName = "FrameSignatures"
    static let catalogFilename = "catalog.json"
    static let catalogBackupFilename = "catalog.json.bak"
    static let assetsDirectoryName = "Assets"
    static let stagingDirectoryName = "Staging"
    static let schemaVersion = MobileSignatureCatalog.currentSchemaVersion
    static let maximumCatalogByteCount = 8 * 1024 * 1024
    /// Seven days is the v1 deletion grace period. Cleanup is additionally
    /// gated by the caller's reference callback (gallery, backups, undo,
    /// clipboard, drafts and running exports).
    static let defaultRemovalGrace: TimeInterval = 7 * 24 * 60 * 60
    static let maximumStagingAge: TimeInterval = 24 * 60 * 60
    static let maximumCachedImageCount = 6
    static let maximumCachedImageBytes = 48 * 1024 * 1024

    static var defaultRoot: URL {
        MobileLibrary.folder.appendingPathComponent(directoryName, isDirectory: true)
    }

    private enum PathKind: Equatable {
        case missing
        case file
        case directory
        case other
    }

    private struct CachedDecode {
        let image: CGImage
        let pixelWidth: Int
        let pixelHeight: Int
        let byteCount: Int
    }

    private let root: URL
    private let catalogURL: URL
    private let backupURL: URL
    private let assetsURL: URL
    private let stagingURL: URL
    private let checkpoint: (@Sendable (Checkpoint) throws -> Void)?
    private var catalog: MobileSignatureCatalog?
    private var cache: [String: CachedDecode] = [:]
    private var cacheOrder: [String] = []
    private var cacheBytes = 0
    private var pins: [String: Int] = [:]
    private var leases: [UUID: String] = [:]

    init(root: URL? = nil, checkpoint: (@Sendable (Checkpoint) throws -> Void)? = nil) {
        let resolved = (root ?? Self.defaultRoot).standardizedFileURL
        self.root = resolved
        self.catalogURL = resolved.appendingPathComponent(Self.catalogFilename, isDirectory: false)
        self.backupURL = resolved.appendingPathComponent(Self.catalogBackupFilename, isDirectory: false)
        self.assetsURL = resolved.appendingPathComponent(Self.assetsDirectoryName, isDirectory: true)
        self.stagingURL = resolved.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
        self.checkpoint = checkpoint
    }

    // MARK: - Library reads

    /// Visible entries in creation order. A catalog file that cannot be
    /// recovered is reported as an error and is never overwritten.
    func library() throws -> [MobileSignatureLibraryEntry] {
        try loadCatalog().entries
    }

    func entry(id: UUID) throws -> MobileSignatureLibraryEntry? {
        try loadCatalog().entries.first { $0.id == id }
    }

    func libraryRevision() throws -> Int {
        try loadCatalog().revision
    }

    // MARK: - PNG import

    /// Validates the PNG, writes it to Staging and returns a token. Nothing is
    /// visible in the library until commitStagedImport runs.
    func stagePNG(data: Data, name: String) throws -> MobileSignatureStagedImport {
        try prepareDirectories()
        let analysis = try MobileSignatureImage.analyzePNG(data)
        let resolvedName = try MobileSignatureLibraryEntry.resolvedName(name, fallback: "PNG 签名")
        let id = UUID()
        let stagingFile = stagingURL.appendingPathComponent(id.uuidString + ".partial")
        try writeOwnedFile(data, to: stagingFile)
        try? syncDirectory(stagingURL)
        return MobileSignatureStagedImport(id: id, name: resolvedName, asset: analysis.asset,
                                           hasTransparentPixels: analysis.hasTransparentPixels,
                                           byteCount: data.count)
    }

    /// Re-validates the staged bytes and atomically publishes them before the
    /// catalog references them. On failure the staging file is kept so the
    /// caller can retry; on success it is removed. Importing identical content
    /// again reuses the existing entry and repairs a missing asset file.
    @discardableResult
    func commitStagedImport(_ staged: MobileSignatureStagedImport) throws -> MobileSignatureLibraryEntry {
        guard staged.byteCount > 0, staged.byteCount <= MobileSignatureImage.maximumByteCount else {
            throw MobileSignatureStoreError.message("暂存的签名文件无效，请重新选择。")
        }
        var current = try loadCatalog()
        let data = try MobileSignatureImage.boundedPNGData(at: stagingFileURL(id: staged.id))
        guard data.count == staged.byteCount else {
            throw MobileSignatureStoreError.message("暂存的签名文件已失效，请重新选择。")
        }
        let analysis = try MobileSignatureImage.analyzePNG(data)
        guard analysis.asset == staged.asset,
              analysis.hasTransparentPixels == staged.hasTransparentPixels else {
            throw MobileSignatureStoreError.message("暂存的签名文件已变化，请重新选择。")
        }
        try publishAsset(data: data, sha256: analysis.sha256)
        try checkpoint?(.assetPublished)
        if let existing = current.entries.first(where: { entry in
            entry.source == .png && entry.asset?.sha256 == analysis.sha256
        }) {
            removeStagingFile(staged.id)
            return existing
        }
        let entry = MobileSignatureLibraryEntry(name: staged.name, source: .png, asset: analysis.asset,
                                                hasTransparentPixels: analysis.hasTransparentPixels)
        current.entries.append(entry)
        current.removedAssets.removeValue(forKey: analysis.sha256)
        try saveCatalog(current)
        removeStagingFile(staged.id)
        return entry
    }

    /// Convenience one-shot import used when the UI has already decided to
    /// save the image. The two-phase API above remains available for the
    /// explicit "save signature" confirmation.
    @discardableResult
    func importPNG(data: Data, name: String) throws -> MobileSignatureLibraryEntry {
        let staged = try stagePNG(data: data, name: name)
        return try commitStagedImport(staged)
    }

    /// File-picker import. The security-scoped URL is paired here; the original
    /// filename is never stored (only the generic default name when the caller
    /// provides none).
    @discardableResult
    func importPNG(fileURL: URL, name: String? = nil) throws -> MobileSignatureLibraryEntry {
        guard fileURL.isFileURL else {
            throw MobileSignatureStoreError.message("请选择本地 PNG 文件。")
        }
        guard fileURL.pathExtension.lowercased() == "png" else {
            throw MobileSignatureStoreError.message("请选择 PNG 文件。")
        }
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        let data = try MobileSignatureImage.boundedPNGData(at: fileURL)
        return try importPNG(data: data, name: name ?? "PNG 签名")
    }

    func discardStagedImport(_ staged: MobileSignatureStagedImport) {
        removeStagingFile(staged.id)
    }

    /// Preview for a staged PNG before it becomes a library entry.
    func stagedPreviewImage(_ staged: MobileSignatureStagedImport, maximumPixelSize: Int = 512,
                            background: MobileSignaturePreviewBackground = .checkerboard,
                            tint: MobileSignatureTint = .original) throws -> CGImage {
        try prepareDirectories()
        let data = try MobileSignatureImage.boundedPNGData(at: stagingFileURL(id: staged.id))
        guard MobileSignatureImage.sha256(of: data) == staged.asset.sha256 else {
            throw MobileSignatureStoreError.message("暂存的签名文件已失效，请重新选择。")
        }
        let image = try MobileSignatureImage.decodePNG(data, maximumPixelSize: maximumPixelSize)
        return try MobileSignatureImage.previewImage(of: image, background: background,
                                                     tint: tint, maximumPixelSize: maximumPixelSize)
    }

    // MARK: - Text signatures

    /// Text signatures are saved only on explicit user action and are stored
    /// with their display style, never silently printed on another photo.
    @discardableResult
    func saveTextSignature(name: String, text rawText: String,
                           font: MobileSignatureFont = .system,
                           weight: MobileSignatureWeight = .regular,
                           color: MobileSignatureColor = .automatic) throws -> MobileSignatureLibraryEntry {
        try prepareDirectories()
        let current = try loadCatalog()
        let text = MobileSignatureLibraryEntry.sanitizedText(rawText)
        guard !text.isEmpty else {
            throw MobileSignatureStoreError.message("文字签名不能为空。")
        }
        guard text.count <= MobileSignatureLibraryEntry.maximumTextCharacters else {
            throw MobileSignatureStoreError.message(
                "文字签名不能超过 \(MobileSignatureLibraryEntry.maximumTextCharacters) 个字符。")
        }
        let resolvedName = try MobileSignatureLibraryEntry.resolvedName(name, fallback: "文字签名")
        let colorValue = color.storedValue
        if let existing = current.entries.first(where: { entry in
            entry.source == .text && entry.text == text && entry.font == font
                && entry.weight == weight && entry.color == colorValue
        }) {
            return existing
        }
        var updated = current
        let entry = MobileSignatureLibraryEntry(name: resolvedName, source: .text, text: text,
                                                font: font, weight: weight, color: colorValue)
        updated.entries.append(entry)
        try saveCatalog(updated)
        return entry
    }

    // MARK: - Rename and replace

    /// Renaming a library entry never touches an existing photo: photos point
    /// at the immutable asset digest, not the entry name.
    @discardableResult
    func rename(id: UUID, to name: String) throws -> MobileSignatureLibraryEntry {
        var current = try loadCatalog()
        guard let index = current.entries.firstIndex(where: { $0.id == id }) else {
            throw MobileSignatureStoreError.message("找不到要重命名的签名。")
        }
        let resolved = try MobileSignatureLibraryEntry.resolvedName(name, fallback: current.entries[index].name)
        guard resolved != current.entries[index].name else { return current.entries[index] }
        var entry = current.entries[index]
        entry.name = resolved
        entry.version += 1
        entry.updatedAt = Date()
        current.entries[index] = entry
        try saveCatalog(current)
        return entry
    }

    /// Replacing a library image publishes a new content-addressed asset. The
    /// previous digest is kept until cleanup because older photos may still
    /// reference it.
    @discardableResult
    func replacePNG(id: UUID, data: Data) throws -> MobileSignatureLibraryEntry {
        var current = try loadCatalog()
        guard let index = current.entries.firstIndex(where: { $0.id == id }) else {
            throw MobileSignatureStoreError.message("找不到要替换的签名。")
        }
        guard current.entries[index].source == .png else {
            throw MobileSignatureStoreError.message("只有 PNG 签名可以替换图片。")
        }
        let previousDigest = current.entries[index].asset?.sha256
        let analysis = try MobileSignatureImage.analyzePNG(data)
        try publishAsset(data: data, sha256: analysis.sha256)
        try checkpoint?(.assetPublished)
        var entry = current.entries[index]
        entry.asset = analysis.asset
        entry.hasTransparentPixels = analysis.hasTransparentPixels
        entry.version += 1
        entry.updatedAt = Date()
        current.entries[index] = entry
        current.removedAssets.removeValue(forKey: analysis.sha256)
        // The previous bytes get a tombstone so the grace period protects photos
        // that were already rendered against the old digest.
        if let previousDigest, previousDigest != analysis.sha256,
           !current.entries.contains(where: { $0.asset?.sha256 == previousDigest }) {
            current.removedAssets[previousDigest] = Date()
        }
        try saveCatalog(current)
        return entry
    }

    // MARK: - Removal

    /// "Remove from my signatures" only stops showing the entry. The PNG asset
    /// is never deleted here; cleanup needs the reference callback and the
    /// grace period. Removing a signature from a photo is a placement change
    /// and does not call this method.
    func removeFromLibrary(id: UUID) throws {
        var current = try loadCatalog()
        guard let index = current.entries.firstIndex(where: { $0.id == id }) else {
            throw MobileSignatureStoreError.message("找不到要从签名库移除的签名。")
        }
        let entry = current.entries.remove(at: index)
        if let digest = entry.asset?.sha256 {
            let stillVisible = current.entries.contains { $0.asset?.sha256 == digest }
            if !stillVisible { current.removedAssets[digest] = Date() }
        }
        try saveCatalog(current)
    }

    // MARK: - Asset access and decoding

    func assetURL(sha256: String) throws -> URL {
        guard MobileFrameSignatureAsset.isSHA256(sha256) else {
            throw MobileSignatureStoreError.message("签名摘要无效。")
        }
        return assetsURL.appendingPathComponent(sha256 + ".png")
    }

    /// Downsampled decode with a bounded cache. The first decode verifies the
    /// file digest and orientation-normalized dimensions; a missing, damaged or
    /// replaced file is reported instead of rendering a wrong sign.
    func decodedImage(for asset: MobileFrameSignatureAsset,
                      maximumPixelSize: Int) throws -> MobileSignatureDecodedImage {
        guard asset.isValid else {
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        }
        guard maximumPixelSize > 0 else {
            throw MobileSignatureStoreError.message("签名解码尺寸无效。")
        }
        let bucket = Self.cacheBucket(min(maximumPixelSize, MobileSignatureImage.maximumPixelDimension))
        let key = Self.cacheKey(sha256: asset.sha256, maximumPixelSize: bucket)
        if let cached = cache[key] {
            touchCache(key)
            return MobileSignatureDecodedImage(sha256: asset.sha256, image: cached.image,
                                               pixelWidth: cached.pixelWidth, pixelHeight: cached.pixelHeight)
        }
        let assetFile = assetsURL.appendingPathComponent(asset.sha256 + ".png")
        switch try pathKind(assetFile) {
        case .other:
            throw MobileSignatureStoreError.message("签名文件路径含符号链接或非普通文件，未使用。")
        case .missing, .directory:
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        case .file:
            break
        }
        let data: Data
        do {
            data = try MobileSignatureImage.boundedPNGData(at: assetFile)
        } catch {
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        }
        guard MobileSignatureImage.sha256(of: data) == asset.sha256 else {
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        }
        let size = try MobileSignatureImage.normalizedPixelSize(ofPNGData: data)
        guard size.width == asset.pixelWidth, size.height == asset.pixelHeight else {
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        }
        let image: CGImage
        do {
            image = try MobileSignatureImage.decodePNG(data, maximumPixelSize: bucket)
        } catch {
            throw MobileSignatureStoreError.message("签名文件不可用，请重新选择或移除签名。")
        }
        let item = CachedDecode(image: image, pixelWidth: image.width, pixelHeight: image.height,
                                byteCount: image.width * image.height * 4)
        remember(key: key, item: item)
        return MobileSignatureDecodedImage(sha256: asset.sha256, image: image,
                                           pixelWidth: image.width, pixelHeight: image.height)
    }

    /// Pins one decoded image in the cache for the duration of a band-render
    /// sequence. Release the lease when the sequence ends.
    func imageLease(for asset: MobileFrameSignatureAsset,
                    maximumPixelSize: Int) throws -> MobileSignatureImageLease {
        let decoded = try decodedImage(for: asset, maximumPixelSize: maximumPixelSize)
        let bucket = Self.cacheBucket(min(maximumPixelSize, MobileSignatureImage.maximumPixelDimension))
        let key = Self.cacheKey(sha256: asset.sha256, maximumPixelSize: bucket)
        pins[key, default: 0] += 1
        let token = UUID()
        leases[token] = key
        return MobileSignatureImageLease(decoded: decoded, token: token, store: self)
    }

    func releaseDecodeLease(_ token: UUID) {
        guard let key = leases.removeValue(forKey: token) else { return }
        let remaining = (pins[key] ?? 0) - 1
        if remaining > 0 { pins[key] = remaining } else { pins.removeValue(forKey: key) }
        trimCache()
    }

    func clearDecodeCache() {
        cache.removeAll()
        cacheOrder.removeAll()
        cacheBytes = 0
    }

    func decodeCacheStats() -> (count: Int, byteCount: Int) {
        (cache.count, cacheBytes)
    }

    func previewImage(for asset: MobileFrameSignatureAsset, maximumPixelSize: Int = 512,
                      background: MobileSignaturePreviewBackground = .checkerboard,
                      tint: MobileSignatureTint = .original) throws -> CGImage {
        let decoded = try decodedImage(for: asset, maximumPixelSize: maximumPixelSize)
        return try MobileSignatureImage.previewImage(of: decoded.image, background: background,
                                                     tint: tint, maximumPixelSize: maximumPixelSize)
    }

    // MARK: - Deferred cleanup

    /// Removes only assets that are not referenced by the visible catalog,
    /// whose tombstone (or file age) is older than the grace period, and for
    /// which the caller's reference check returns false. Callers pass a closure
    /// covering the photo library, backups, undo history, clipboard, drafts and
    /// running exports; when that set is unreliable, do not call cleanup yet.
    @discardableResult
    func cleanupUnreferencedAssets(isReferenced: @Sendable (String) -> Bool,
                                   minimumAge: TimeInterval = MobileSignatureStore.defaultRemovalGrace,
                                   now: Date = Date()) throws -> [String] {
        var current = try loadCatalog()
        try prepareDirectories()
        var removed: [String] = []
        var changed = false
        let referenced = Set(current.entries.compactMap { $0.asset?.sha256 })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: assetsURL.path)) ?? []
        for name in names.sorted() {
            guard name.hasSuffix(".png") else {
                throw MobileSignatureStoreError.message("签名资源目录含未知文件，未清理。")
            }
            let digest = String(name.dropLast(4))
            guard MobileFrameSignatureAsset.isSHA256(digest) else {
                throw MobileSignatureStoreError.message("签名资源目录含未知文件，未清理。")
            }
            let url = assetsURL.appendingPathComponent(name)
            guard try pathKind(url) == .file else {
                throw MobileSignatureStoreError.message("签名资源目录含符号链接或非普通文件，未清理。")
            }
            if referenced.contains(digest) {
                if current.removedAssets.removeValue(forKey: digest) != nil { changed = true }
                continue
            }
            var newest = fileModificationDate(url) ?? .distantPast
            if let tombstone = current.removedAssets[digest], tombstone > newest { newest = tombstone }
            guard now.timeIntervalSince(newest) >= minimumAge else { continue }
            guard !isReferenced(digest) else { continue }
            guard Darwin.unlink(url.path) == 0 else {
                throw MobileSignatureStoreError.posix("无法清理签名资源")
            }
            removed.append(digest)
            current.removedAssets.removeValue(forKey: digest)
            changed = true
        }
        if changed { try saveCatalog(current) }
        if !removed.isEmpty { try? syncDirectory(assetsURL) }
        try? cleanupStagingFiles(olderThan: minimumAge, now: now)
        return removed
    }

    // MARK: - Catalog lifecycle

    private func loadCatalog() throws -> MobileSignatureCatalog {
        if let catalog { return catalog }
        try prepareDirectories()
        removeStaleStagingFiles()
        switch try pathKind(catalogURL) {
        case .directory:
            throw MobileSignatureStoreError.message("签名索引路径无效，未执行操作。")
        case .other:
            throw MobileSignatureStoreError.message("签名索引路径含符号链接或非普通文件，未执行操作。")
        case .missing:
            if let backupData = try? readCatalogFile(backupURL), let decoded = try? decodeCatalog(backupData) {
                try? writeCatalogFileAtomically(backupData)
                catalog = decoded
                return decoded
            }
            if try assetFileCount() > 0 {
                throw MobileSignatureStoreError.message("签名索引缺失，但签名资源仍然存在。请恢复索引后再继续。")
            }
            let empty = MobileSignatureCatalog()
            catalog = empty
            return empty
        case .file:
            guard let data = try readCatalogFile(catalogURL) else {
                throw MobileSignatureStoreError.message("签名索引无法读取，未执行操作。")
            }
            if let decoded = try? decodeCatalog(data) {
                catalog = decoded
                try? writeBackupFile(data)
                return decoded
            }
            if let backupData = try? readCatalogFile(backupURL), let decoded = try? decodeCatalog(backupData) {
                try? writeCatalogFileAtomically(backupData)
                catalog = decoded
                return decoded
            }
            throw MobileSignatureStoreError.message(
                "签名索引已损坏，无法安全读取。为避免丢失签名，本次没有覆盖索引。")
        }
    }

    private func saveCatalog(_ updated: MobileSignatureCatalog) throws {
        var next = updated
        next.schemaVersion = Self.schemaVersion
        next.revision = max(updated.revision, catalog?.revision ?? 0) + 1
        let data = try encodeCatalog(next)
        try checkpoint?(.beforeCatalogWrite)
        try writeCatalogFileAtomically(data)
        try? syncDirectory(root)
        try? writeBackupFile(data)
        if let checkpoint { try? checkpoint(.catalogPublished) }
        catalog = next
    }

    private func encodeCatalog(_ value: MobileSignatureCatalog) throws -> Data {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(value)
        } catch {
            throw MobileSignatureStoreError.message("无法编码签名索引。")
        }
    }

    private func decodeCatalog(_ data: Data) throws -> MobileSignatureCatalog {
        guard data.count <= Self.maximumCatalogByteCount else {
            throw MobileSignatureStoreError.message("签名索引文件过大，未读取。")
        }
        do {
            return try JSONDecoder().decode(MobileSignatureCatalog.self, from: data)
        } catch {
            throw MobileSignatureStoreError.message("签名索引已损坏或版本不受支持。")
        }
    }

    private func readCatalogFile(_ url: URL) throws -> Data? {
        switch try pathKind(url) {
        case .missing:
            return nil
        case .file:
            return try readBoundedRegularFile(url, maximumByteCount: Self.maximumCatalogByteCount)
        case .directory, .other:
            throw MobileSignatureStoreError.message("签名索引路径含符号链接或非普通文件。")
        }
    }

    private func writeCatalogFileAtomically(_ data: Data) throws {
        switch try pathKind(catalogURL) {
        case .directory, .other:
            throw MobileSignatureStoreError.message("签名索引路径含符号链接或非普通文件，未写入。")
        case .missing, .file:
            try writeFileAtomically(data, to: catalogURL, in: stagingURL)
        }
    }

    private func writeBackupFile(_ data: Data) throws {
        try writeFileAtomically(data, to: backupURL, in: stagingURL)
    }

    private func assetFileCount() throws -> Int {
        guard try pathKind(assetsURL) == .directory else { return 0 }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: assetsURL.path)) ?? []
        return names.filter { name in
            name.hasSuffix(".png") && MobileFrameSignatureAsset.isSHA256(String(name.dropLast(4)))
        }.count
    }

    // MARK: - Directory and file primitives

    private func prepareDirectories() throws {
        guard root.isFileURL, !root.path.isEmpty else {
            throw MobileSignatureStoreError.message("签名库必须位于本地文件目录。")
        }
        try ensureDirectory(root, create: true)
        try ensureDirectory(assetsURL, create: true)
        try ensureDirectory(stagingURL, create: true)
    }

    private func ensureDirectory(_ url: URL, create: Bool) throws {
        switch try pathKind(url) {
        case .directory:
            return
        case .file:
            throw MobileSignatureStoreError.message("签名库路径已被普通文件占用，未执行操作。")
        case .other:
            throw MobileSignatureStoreError.message("签名库路径含符号链接或非目录项，未执行操作。")
        case .missing:
            guard create else {
                throw MobileSignatureStoreError.message("签名库目录不存在。")
            }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw MobileSignatureStoreError.message("无法创建签名库目录。")
            }
            guard try pathKind(url) == .directory else {
                throw MobileSignatureStoreError.message("签名库路径含符号链接或非目录项，未执行操作。")
            }
        }
    }

    private func pathKind(_ url: URL) throws -> PathKind {
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            if errno == ENOENT { return .missing }
            throw MobileSignatureStoreError.posix("无法检查签名库路径")
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return .other
        }
    }

    private func writeOwnedFile(_ data: Data, to url: URL) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                                     S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw MobileSignatureStoreError.posix("无法创建签名库临时文件")
        }
        defer { Darwin.close(descriptor) }
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, start.advanced(by: offset), bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else {
                    throw MobileSignatureStoreError.posix("签名库写入失败")
                }
                offset += written
            }
        }
        while Darwin.fsync(descriptor) != 0 {
            if errno != EINTR { throw MobileSignatureStoreError.posix("签名库同步失败") }
        }
    }

    private func writeFileAtomically(_ data: Data, to target: URL, in temporaryDirectory: URL) throws {
        let temporary = temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try writeOwnedFile(data, to: temporary)
        defer { _ = Darwin.unlink(temporary.path) }
        switch try pathKind(target) {
        case .directory, .other:
            throw MobileSignatureStoreError.message("签名库路径含符号链接或非普通文件，未写入。")
        case .missing, .file:
            break
        }
        guard Darwin.rename(temporary.path, target.path) == 0 else {
            throw MobileSignatureStoreError.posix("无法写入签名库文件")
        }
        try? syncDirectory(target.deletingLastPathComponent())
    }

    private func readBoundedRegularFile(_ url: URL, maximumByteCount: Int) throws -> Data {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw MobileSignatureStoreError.posix("无法读取签名库文件")
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw MobileSignatureStoreError.message("签名库文件不是普通文件。")
        }
        guard info.st_size >= 0, info.st_size <= maximumByteCount else {
            throw MobileSignatureStoreError.message("签名库文件过大，未读取。")
        }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw MobileSignatureStoreError.posix("签名库文件读取失败") }
            if count == 0 { break }
            guard data.count <= maximumByteCount - count else {
                throw MobileSignatureStoreError.message("签名库文件过大，未读取。")
            }
            buffer.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                data.append(base.assumingMemoryBound(to: UInt8.self), count: count)
            }
        }
        return data
    }

    private func syncDirectory(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw MobileSignatureStoreError.posix("无法同步签名库目录")
        }
        defer { Darwin.close(descriptor) }
        while Darwin.fsync(descriptor) != 0 {
            if errno != EINTR { throw MobileSignatureStoreError.posix("签名库目录同步失败") }
        }
    }

    private func fileModificationDate(_ url: URL) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return attributes[.modificationDate] as? Date
    }

    // MARK: - Asset publication

    /// Publishes validated bytes under their digest. Existing content-addressed
    /// bytes are reused; a damaged file with the same name is replaced
    /// atomically. The caller writes the catalog only after this succeeds.
    private func publishAsset(data: Data, sha256: String) throws {
        guard MobileFrameSignatureAsset.isSHA256(sha256) else {
            throw MobileSignatureStoreError.message("签名摘要无效。")
        }
        try prepareDirectories()
        let target = assetsURL.appendingPathComponent(sha256 + ".png")
        switch try pathKind(target) {
        case .directory, .other:
            throw MobileSignatureStoreError.message("签名资源路径含符号链接或非普通文件，未写入。")
        case .file:
            if assetFileMatches(target, sha256: sha256) { return }
        case .missing:
            break
        }
        let temporary = stagingURL.appendingPathComponent(UUID().uuidString + ".partial")
        try writeOwnedFile(data, to: temporary)
        defer { _ = Darwin.unlink(temporary.path) }
        switch try pathKind(target) {
        case .directory, .other:
            throw MobileSignatureStoreError.message("签名资源路径含符号链接或非普通文件，未写入。")
        case .missing, .file:
            break
        }
        guard Darwin.rename(temporary.path, target.path) == 0 else {
            throw MobileSignatureStoreError.posix("无法发布签名文件")
        }
        try syncDirectory(assetsURL)
    }

    private func assetFileMatches(_ url: URL, sha256: String) -> Bool {
        guard let existing = try? MobileSignatureImage.boundedPNGData(at: url) else { return false }
        return MobileSignatureImage.sha256(of: existing) == sha256
    }

    // MARK: - Staging helpers

    private func stagingFileURL(id: UUID) throws -> URL {
        let name = id.uuidString + ".partial"
        guard UUID(uuidString: String(name.dropLast(".partial".count))) != nil else {
            throw MobileSignatureStoreError.message("暂存的签名编号无效。")
        }
        return stagingURL.appendingPathComponent(name)
    }

    private func removeStagingFile(_ id: UUID) {
        let url = stagingURL.appendingPathComponent(id.uuidString + ".partial")
        _ = Darwin.unlink(url.path)
        try? syncDirectory(stagingURL)
    }

    private func removeStaleStagingFiles() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: stagingURL.path) else { return }
        let now = Date()
        for name in names {
            guard name.hasSuffix(".partial"),
                  UUID(uuidString: String(name.dropLast(".partial".count))) != nil else { continue }
            let url = stagingURL.appendingPathComponent(name)
            guard (try? pathKind(url)) == .file,
                  let modified = fileModificationDate(url),
                  now.timeIntervalSince(modified) >= Self.maximumStagingAge else { continue }
            _ = Darwin.unlink(url.path)
        }
    }

    private func cleanupStagingFiles(olderThan age: TimeInterval, now: Date) throws {
        guard try pathKind(stagingURL) == .directory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: stagingURL.path)) ?? []
        for name in names {
            let base = name.hasSuffix(".partial") ? String(name.dropLast(".partial".count)) : ""
            guard !base.isEmpty, UUID(uuidString: base) != nil else {
                throw MobileSignatureStoreError.message("签名暂存目录含未知文件或符号链接，未清理。")
            }
            let url = stagingURL.appendingPathComponent(name)
            guard try pathKind(url) == .file else {
                throw MobileSignatureStoreError.message("签名暂存目录含未知文件或符号链接，未清理。")
            }
            guard let modified = fileModificationDate(url),
                  now.timeIntervalSince(modified) >= age else { continue }
            _ = Darwin.unlink(url.path)
        }
        try? syncDirectory(stagingURL)
    }

    // MARK: - Bounded decode cache

    private static func cacheBucket(_ maximumPixelSize: Int) -> Int {
        var bucket = 1
        while bucket < maximumPixelSize, bucket < MobileSignatureImage.maximumPixelDimension {
            bucket <<= 1
        }
        return min(max(bucket, 1), MobileSignatureImage.maximumPixelDimension)
    }

    private static func cacheKey(sha256: String, maximumPixelSize: Int) -> String {
        sha256 + ":" + String(maximumPixelSize)
    }

    private func touchCache(_ key: String) {
        guard cacheOrder.last != key else { return }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    private func remember(key: String, item: CachedDecode) {
        guard item.byteCount <= Self.maximumCachedImageBytes else { return }
        if let existing = cache.removeValue(forKey: key) {
            cacheBytes -= existing.byteCount
            cacheOrder.removeAll { $0 == key }
        }
        cache[key] = item
        cacheBytes += item.byteCount
        cacheOrder.append(key)
        trimCache()
    }

    private func trimCache() {
        while cache.count > Self.maximumCachedImageCount || cacheBytes > Self.maximumCachedImageBytes {
            guard let index = cacheOrder.firstIndex(where: { (pins[$0] ?? 0) == 0 }) else { break }
            let key = cacheOrder.remove(at: index)
            if let item = cache.removeValue(forKey: key) { cacheBytes -= item.byteCount }
        }
    }
}

extension MobileSignatureStoreError {
    fileprivate static func posix(_ action: String) -> MobileSignatureStoreError {
        let code = errno
        return .message("\(action)：\(String(cString: strerror(code)))（\(code)）。")
    }
}
