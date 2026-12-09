import Foundation

// MARK: - Stable field and switch identity

/// Every piece of text a template can print. Raw values are persistence
/// identities: never reorder or rename them, and never use localized names for
/// storage.
enum MobileFrameTextField: String, CaseIterable, Codable, Sendable {
    case title
    case author
    case year
    case note
    case edition
    case sealText
    case indexNumber
    case series
    case archiveID

    var displayName: String {
        switch self {
        case .title: "作品名"
        case .author: "署名"
        case .year: "年份"
        case .note: "短句"
        case .edition: "版号"
        case .sealText: "印文"
        case .indexNumber: "编号"
        case .series: "系列名"
        case .archiveID: "藏品号"
        }
    }

    /// Upper bound used by the editor for input. These are input guidance, not
    /// a license to silently truncate: the resolver reports overflow instead.
    var maximumCharacters: Int {
        switch self {
        case .title: 40
        case .author: 32
        case .year: 12
        case .note: 80
        case .edition: 24
        case .sealText: 6
        case .indexNumber: 24
        case .series: 80
        case .archiveID: 32
        }
    }

    /// All frame text is single line. The resolver may wrap a title into at most
    /// two lines where the template allows it.
    var isSingleLine: Bool { true }

    var placeholder: String {
        switch self {
        case .title: "例：海湾小屋"
        case .author: "例：你的名字"
        case .year: "例：2026"
        case .note: "例：夏天，海边"
        case .edition: "例：3 / 25"
        case .sealText: "一至六个字"
        case .indexNumber: "例：001"
        case .series: "例：PHOTOGRAPHIC STUDIES"
        case .archiveID: "例：FS – A 001"
        }
    }
}

/// Template switches that are persisted per frame preset. Raw values are
/// persistence identities.
enum MobileFrameSwitchKey: String, CaseIterable, Codable, Sendable {
    /// Generic caption block available on every preset that has room.
    case genericCaption
    /// 16 Archive Record decorative bars.
    case showBarcode
    /// 20 Midnight Plaque brass plate.
    case showPlaque
    /// 08 Vermilion Seal stamp.
    case showSeal

    var displayName: String {
        switch self {
        case .genericCaption: "添加题签"
        case .showBarcode: "装饰条码"
        case .showPlaque: "显示铭牌"
        case .showSeal: "显示印章"
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .genericCaption: false
        case .showBarcode: true
        case .showPlaque: true
        case .showSeal: true
        }
    }
}

/// How a stored text field behaves relative to the preset's template default.
enum MobileFrameTextMode: String, Codable, Sendable {
    /// Draw the template's own default (if any).
    case inherit
    /// Draw the user's literal value. An empty literal stays empty.
    case custom
    /// Do not draw this field; keep its value so re-enabling restores it.
    case hidden

    var displayName: String {
        switch self {
        case .inherit: "沿用模板"
        case .custom: "自定义"
        case .hidden: "隐藏"
        }
    }
}

// MARK: - Text override

struct MobileFrameTextOverride: Codable, Equatable, Sendable {
    var mode: MobileFrameTextMode
    var value: String

    init(mode: MobileFrameTextMode = .custom, value: String = "") {
        self.mode = mode
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case mode, value }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawMode = (try? container.decodeIfPresent(String.self, forKey: .mode)) ?? nil
        mode = rawMode.flatMap(MobileFrameTextMode.init(rawValue:)) ?? .custom
        value = ((try? container.decodeIfPresent(String.self, forKey: .value)) ?? nil) ?? ""
    }

    /// Clear control characters and flatten single-line fields. Grapheme
    /// clusters are never split; over-length values are preserved and reported
    /// by the resolver instead of truncated here.
    static func sanitized(_ value: String, for field: MobileFrameTextField) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                // A newline or tab in a text-field input becomes one space.
                if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                    scalars.append(" ")
                }
            default:
                scalars.append(scalar)
            }
        }
        let flattened = String(String.UnicodeScalarView(scalars))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if field == .sealText {
            return MobileSealText.sanitize(flattened)
        }
        if field.isSingleLine { return flattened }
        return String(String.UnicodeScalarView(scalars))
    }
}

// MARK: - Signature asset reference

/// Immutable reference to one validated PNG in the local signature library.
/// The digest is content-addressed; replacing the library image creates a new
/// digest and leaves older photos pointing at the bytes they were rendered
/// with. The visible rectangle is measured after orientation normalization.
struct MobileFrameSignatureAsset: Codable, Equatable, Sendable {
    var sha256: String
    var pixelWidth: Int
    var pixelHeight: Int
    var visibleLeft: Int
    var visibleTop: Int
    var visibleWidth: Int
    var visibleHeight: Int

    static let maximumPixelDimension = 8192
    static let maximumPixelCount = 32_000_000

    init(sha256: String, pixelWidth: Int, pixelHeight: Int,
         visibleLeft: Int, visibleTop: Int, visibleWidth: Int, visibleHeight: Int) {
        self.sha256 = sha256
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.visibleLeft = visibleLeft
        self.visibleTop = visibleTop
        self.visibleWidth = visibleWidth
        self.visibleHeight = visibleHeight
    }

    private enum CodingKeys: String, CodingKey {
        case sha256, pixelWidth, pixelHeight, visibleLeft, visibleTop, visibleWidth, visibleHeight
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sha256 = (try? container.decode(String.self, forKey: .sha256)) ?? ""
        pixelWidth = (try? container.decode(Int.self, forKey: .pixelWidth)) ?? 0
        pixelHeight = (try? container.decode(Int.self, forKey: .pixelHeight)) ?? 0
        visibleLeft = (try? container.decode(Int.self, forKey: .visibleLeft)) ?? 0
        visibleTop = (try? container.decode(Int.self, forKey: .visibleTop)) ?? 0
        visibleWidth = (try? container.decode(Int.self, forKey: .visibleWidth)) ?? pixelWidth
        visibleHeight = (try? container.decode(Int.self, forKey: .visibleHeight)) ?? pixelHeight
        if !isValid { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
            debugDescription: "Invalid signature asset reference")) }
    }

    var isValid: Bool {
        guard Self.isSHA256(sha256),
              pixelWidth > 0, pixelHeight > 0,
              pixelWidth <= Self.maximumPixelDimension, pixelHeight <= Self.maximumPixelDimension,
              pixelWidth <= Self.maximumPixelCount / max(1, pixelHeight),
              visibleWidth > 0, visibleHeight > 0,
              visibleLeft >= 0, visibleTop >= 0,
              visibleLeft <= pixelWidth - visibleWidth,
              visibleTop <= pixelHeight - visibleHeight else { return false }
        return true
    }

    /// Content digest restricted to 64 lowercase hexadecimal characters. Paths
    /// are never stored, so a digest cannot be a path-traversal vector.
    static func isSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
        }
    }
}

// MARK: - Signature placement

enum MobileSignatureKind: String, Codable, Sendable {
    case none, text, png
    var displayName: String { switch self { case .none: "无"; case .text: "文字"; case .png: "PNG" } }
}

enum MobileSignatureFont: String, CaseIterable, Codable, Sendable {
    /// The signature uses one deliberate face: the system font. Earlier builds
    /// stored four faces (handwriting, serif, sans, italic); those raw values
    /// decode to the system face so existing signatures keep printing.
    case system
    var displayName: String { "系统字体" }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self(rawValue: raw) ?? .system
    }
}

/// Adjustable weight for the system signature face. Raw values are persistence
/// identities; unknown values fall back to regular.
enum MobileSignatureWeight: String, CaseIterable, Codable, Sendable {
    case light, regular, medium, semibold, bold
    var displayName: String {
        switch self {
        case .light: "细"
        case .regular: "常规"
        case .medium: "中"
        case .semibold: "半粗"
        case .bold: "粗"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self(rawValue: raw) ?? .regular
    }
}

enum MobileSignatureAnchor: String, CaseIterable, Codable, Sendable {
    case auto, leading, center, trailing
    var displayName: String {
        switch self {
        case .auto: "自动"
        case .leading: "左下"
        case .center: "居中"
        case .trailing: "右下"
        }
    }
}

enum MobileSignatureTint: String, Codable, Sendable {
    case original, black, white
    var displayName: String {
        switch self { case .original: "原色"; case .black: "着黑"; case .white: "着白" }
    }
}

/// Signature ink color identity. "auto" picks black or white from the ink area's
/// backdrop luminance; a concrete sRGB hex value is used literally.
struct MobileSignatureColor: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case automatic, fixed(MobileFrameColor) }

    var mode: Mode

    static let automatic = MobileSignatureColor(mode: .automatic)

    init(mode: Mode) { self.mode = mode }
    init?(stored: String) {
        if stored == "auto" { self.mode = .automatic; return }
        guard let color = MobileFrameColor(hex: stored) else { return nil }
        self.mode = .fixed(color)
    }

    var storedValue: String {
        switch mode {
        case .automatic: "auto"
        case .fixed(let color): color.hexString
        }
    }

    static let presets: [(name: String, color: MobileSignatureColor)] = [
        ("自动", .automatic),
        ("黑", .init(mode: .fixed(MobileFrameColor(hex: "#1c1c1a")!))),
        ("白", .init(mode: .fixed(MobileFrameColor(hex: "#f8f6f0")!))),
        ("灰", .init(mode: .fixed(MobileFrameColor(hex: "#77746e")!))),
        ("棕", .init(mode: .fixed(MobileFrameColor(hex: "#6b4a2f")!)))
    ]
}

struct SignaturePlacement: Codable, Equatable, Sendable {
    var kind: MobileSignatureKind = .none
    var text = ""
    var font: MobileSignatureFont = .system
    var weight: MobileSignatureWeight = .regular
    var color: MobileSignatureColor = .automatic
    var png: MobileFrameSignatureAsset?
    var pngTint: MobileSignatureTint = .original
    var trimTransparentPadding = true
    var anchor: MobileSignatureAnchor = .auto
    var widthPercent = SignaturePlacement.defaultWidthPercent
    var opacityPercent = 100
    var offsetX = 0.0
    var offsetY = 0.0
    var ownLine = false
    /// The text signature the user saved to the local library, if any. This is
    /// a library entry identity, not a copy of the signature content.
    var savedSignatureID: String?

    static let defaultWidthPercent = 10
    static let widthRange = 4...18
    static let opacityRange = 10...100
    static let offsetRange = -100.0...100.0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case kind, text, font, weight, color, png, pngTint, trimTransparentPadding, anchor
        case widthPercent, opacityPercent, offsetX, offsetY, ownLine, savedSignatureID
    }

    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = MobileSignatureKind(rawValue: (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? nil
            ?? "none") ?? .none
        text = ((try? container.decodeIfPresent(String.self, forKey: .text)) ?? nil) ?? ""
        font = (try? container.decodeIfPresent(MobileSignatureFont.self, forKey: .font)) ?? .system
        weight = (try? container.decodeIfPresent(MobileSignatureWeight.self, forKey: .weight)) ?? .regular
        let storedColor = ((try? container.decodeIfPresent(String.self, forKey: .color)) ?? nil) ?? "auto"
        color = MobileSignatureColor(stored: storedColor) ?? .automatic
        png = ((try? container.decodeIfPresent(MobileFrameSignatureAsset.self, forKey: .png)) ?? nil)
        if let asset = png, !asset.isValid { png = nil }
        pngTint = MobileSignatureTint(rawValue: (try? container.decodeIfPresent(String.self, forKey: .pngTint)) ?? nil
            ?? "") ?? .original
        trimTransparentPadding = ((try? container.decodeIfPresent(Bool.self, forKey: .trimTransparentPadding)) ?? nil) ?? true
        anchor = MobileSignatureAnchor(rawValue: (try? container.decodeIfPresent(String.self, forKey: .anchor)) ?? nil
            ?? "") ?? .auto
        widthPercent = Self.clamp(((try? container.decodeIfPresent(Int.self, forKey: .widthPercent)) ?? nil)
            ?? Self.defaultWidthPercent, Self.widthRange)
        opacityPercent = Self.clamp(((try? container.decodeIfPresent(Int.self, forKey: .opacityPercent)) ?? nil) ?? 100,
            Self.opacityRange)
        let decodedX = ((try? container.decodeIfPresent(Double.self, forKey: .offsetX)) ?? nil) ?? 0
        let decodedY = ((try? container.decodeIfPresent(Double.self, forKey: .offsetY)) ?? nil) ?? 0
        offsetX = Self.clamp(decodedX.isFinite ? decodedX : 0, Self.offsetRange)
        offsetY = Self.clamp(decodedY.isFinite ? decodedY : 0, Self.offsetRange)
        ownLine = ((try? container.decodeIfPresent(Bool.self, forKey: .ownLine)) ?? nil) ?? false
        savedSignatureID = ((try? container.decodeIfPresent(String.self, forKey: .savedSignatureID)) ?? nil)
        if !text.isEmpty { text = MobileFrameTextOverride.sanitized(text, for: .author) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind.rawValue, forKey: .kind)
        try container.encode(text, forKey: .text)
        try container.encode(font.rawValue, forKey: .font)
        try container.encode(weight.rawValue, forKey: .weight)
        try container.encode(color.storedValue, forKey: .color)
        try container.encodeIfPresent(png, forKey: .png)
        try container.encode(pngTint.rawValue, forKey: .pngTint)
        try container.encode(trimTransparentPadding, forKey: .trimTransparentPadding)
        try container.encode(anchor.rawValue, forKey: .anchor)
        try container.encode(widthPercent, forKey: .widthPercent)
        try container.encode(opacityPercent, forKey: .opacityPercent)
        try container.encode(offsetX, forKey: .offsetX)
        try container.encode(offsetY, forKey: .offsetY)
        try container.encode(ownLine, forKey: .ownLine)
        try container.encodeIfPresent(savedSignatureID, forKey: .savedSignatureID)
    }

    var isActive: Bool { kind != .none }
    var effectiveKind: MobileSignatureKind {
        switch kind {
        case .png: png == nil ? .none : .png
        case .text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .none : .text
        case .none: .none
        }
    }

    mutating func clamp() {
        widthPercent = Self.clamp(widthPercent, Self.widthRange)
        opacityPercent = Self.clamp(opacityPercent, Self.opacityRange)
        offsetX = Self.clamp(offsetX.isFinite ? offsetX : 0, Self.offsetRange)
        offsetY = Self.clamp(offsetY.isFinite ? offsetY : 0, Self.offsetRange)
        if let asset = png, !asset.isValid { png = nil }
    }

    private static func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Acrylic backing

/// 11 Acrylic Float has no transparent output in the raster pipeline, so the
/// mount defines a saved backing colour. Imported signature PNGs still keep
/// their alpha.
enum MobileAcrylicBacking: String, CaseIterable, Codable, Sendable {
    case warmGray, porcelain, sage, charcoal

    var displayName: String {
        switch self { case .warmGray: "暖灰"; case .porcelain: "瓷白"; case .sage: "灰绿"; case .charcoal: "炭黑" }
    }
    var hex: String {
        switch self {
        case .warmGray: "#d5d2ca"
        case .porcelain: "#efefeb"
        case .sage: "#a3ada5"
        case .charcoal: "#393a38"
        }
    }
    static let fallback: MobileAcrylicBacking = .warmGray
}

// MARK: - Colours

/// sRGB colour used by frame materials and signature ink. Parsed from the
/// design reference hex literals; components are validated and clamped so
/// persisted garbage cannot reach a drawing call.
struct MobileFrameColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(max(red.isFinite ? red : 0, 0), 1)
        self.green = min(max(green.isFinite ? green : 0, 0), 1)
        self.blue = min(max(blue.isFinite ? blue : 0, 0), 1)
        self.alpha = min(max(alpha.isFinite ? alpha : 1, 0), 1)
    }

    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8,
              let number = UInt64(value, radix: 16) else { return nil }
        if value.count == 6 {
            self.init(red: Double((number >> 16) & 0xff) / 255,
                      green: Double((number >> 8) & 0xff) / 255,
                      blue: Double(number & 0xff) / 255)
        } else {
            self.init(red: Double((number >> 24) & 0xff) / 255,
                      green: Double((number >> 16) & 0xff) / 255,
                      blue: Double((number >> 8) & 0xff) / 255,
                      alpha: Double(number & 0xff) / 255)
        }
    }

    var hexString: String {
        let r = Int((red * 255).rounded()), g = Int((green * 255).rounded()), b = Int((blue * 255).rounded())
        if alpha >= 0.999 { return String(format: "#%02x%02x%02x", r, g, b) }
        return String(format: "#%02x%02x%02x%02x", r, g, b, Int((alpha * 255).rounded()))
    }

    func withAlpha(_ alpha: Double) -> MobileFrameColor {
        MobileFrameColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    func mixed(with other: MobileFrameColor, amount: Double) -> MobileFrameColor {
        let t = min(max(amount, 0), 1)
        return MobileFrameColor(red: red + (other.red - red) * t,
                                green: green + (other.green - green) * t,
                                blue: blue + (other.blue - blue) * t,
                                alpha: alpha + (other.alpha - alpha) * t)
    }

    init(white: Double, alpha: Double = 1) {
        self.init(red: white, green: white, blue: white, alpha: alpha)
    }

    static let clear = MobileFrameColor(red: 0, green: 0, blue: 0, alpha: 0)
    static let black = MobileFrameColor(red: 0, green: 0, blue: 0)
    static let white = MobileFrameColor(red: 1, green: 1, blue: 1)
}

// MARK: - Frame settings

/// Everything one photo remembers about its mount. An absent
/// MobileEdit.pictureFrame means the photo never had a frame; an explicit
/// enabled = false keeps the user's style, text and signature choices so
/// re-enabling restores them.
struct MobileFrameSettings: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var enabled = false
    var presetID = MobileFrameSettings.defaultPresetID
    /// Per-preset margin percentage, only storing the presets the user changed.
    var margins: [String: Int] = [:]
    /// Shared fields (title, author, year, note and the seal wording) reused
    /// across presets. The seal is a stamping choice rather than a per-frame
    /// label, so switching frames must not reset the user's 印文.
    var sharedText: [String: MobileFrameTextOverride] = [:]
    /// Template-specific fields (edition, index, series, archive ID).
    var templateText: [String: [String: MobileFrameTextOverride]] = [:]
    /// Per-preset switches keyed by presetID plus switch raw value.
    var switches: [String: Bool] = [:]
    var acrylicBacking: MobileAcrylicBacking = .fallback
    /// 08 seal appearance. The text lives in sharedText(.sealText) so it
    /// follows the normal editable/inherit/undo path and survives frame
    /// switching.
    // nil preserves the original square stamp on pre-SwiftSeal frames.
    var sealPreset: SealDesign.Style? = .long
    var sealFont: MobileSealFont = .chongxi
    var sealStyle: MobileSealStyle = .cinnabar
    var sealScale: Double = 1
    var signature = SignaturePlacement()

    static let defaultPresetID = "museumBlack"
    static let schemaVersion = 1
    static let marginRange = 60...160
    static let marginStep = 5
    static let defaultMargin = 100
    static let sealScaleRange = 0.6...1.6
    static let sealScaleStep = 0.05
    static let defaultSealScale = 1.0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, enabled, presetID, margins, sharedText, templateText, switches
        case acrylicBacking, sealPreset, sealFont, sealStyle, sealScale, signature
    }

    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = ((try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? nil) ?? 1
        enabled = ((try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil) ?? false
        presetID = ((try? container.decodeIfPresent(String.self, forKey: .presetID)) ?? nil)
            .flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultPresetID
        if let decoded = (try? container.decodeIfPresent([String: Int].self, forKey: .margins)) ?? nil {
            for (key, value) in decoded where !key.isEmpty {
                margins[key] = Self.normalizedMargin(value)
            }
        }
        if let decoded = (try? container.decodeIfPresent([String: MobileFrameTextOverride].self, forKey: .sharedText)) ?? nil {
            sharedText = decoded.filter { !$0.key.isEmpty }
        }
        if let decoded = (try? container.decodeIfPresent([String: [String: MobileFrameTextOverride]].self, forKey: .templateText)) ?? nil {
            templateText = decoded.filter { !$0.key.isEmpty }.mapValues { $0.filter { !$0.key.isEmpty } }
        }
        // v1 stored 印文 per preset. Move the current preset's legacy value (or
        // any legacy value) into sharedText so selecting another frame never
        // loses the wording the user already edited.
        if sharedText[MobileFrameTextField.sealText.rawValue] == nil {
            let sealKey = MobileFrameTextField.sealText.rawValue
            let legacy = templateText[presetID]?[sealKey]
                ?? templateText.values.compactMap { $0[sealKey] }.first
            if let legacy { sharedText[sealKey] = legacy }
        }
        let sealKey = MobileFrameTextField.sealText.rawValue
        for key in Array(templateText.keys) {
            templateText[key]?.removeValue(forKey: sealKey)
            if templateText[key]?.isEmpty == true { templateText.removeValue(forKey: key) }
        }
        if let decoded = (try? container.decodeIfPresent([String: Bool].self, forKey: .switches)) ?? nil {
            switches = decoded.filter { !$0.key.isEmpty }
        }
        acrylicBacking = MobileAcrylicBacking(rawValue: (try? container.decodeIfPresent(String.self, forKey: .acrylicBacking)) ?? nil
            ?? "") ?? .fallback
        sealPreset = try? container.decodeIfPresent(SealDesign.Style.self, forKey: .sealPreset)
        if sealPreset == nil, presetID != "vermilionSeal", sharedText["sealText"] == nil {
            sealPreset = .long
        }
        sealFont = MobileSealFont(rawValue: (try? container.decodeIfPresent(String.self, forKey: .sealFont)) ?? nil
            ?? "") ?? .chongxi
        sealStyle = MobileSealStyle(rawValue: (try? container.decodeIfPresent(String.self, forKey: .sealStyle)) ?? nil
            ?? "") ?? .cinnabar
        sealScale = Self.normalizedSealScale(
            ((try? container.decodeIfPresent(Double.self, forKey: .sealScale)) ?? nil) ?? Self.defaultSealScale)
        signature = ((try? container.decodeIfPresent(SignaturePlacement.self, forKey: .signature)) ?? nil)
            ?? SignaturePlacement()
    }

    // MARK: Margins

    /// 60...160, rounded to the slider's 5% step.
    static func normalizedMargin(_ value: Int) -> Int {
        let clamped = min(max(value, marginRange.lowerBound), marginRange.upperBound)
        let stepped = Int((Double(clamped) / Double(marginStep)).rounded()) * marginStep
        return min(max(stepped, marginRange.lowerBound), marginRange.upperBound)
    }

    func margin(for presetID: String) -> Int {
        Self.normalizedMargin(margins[presetID] ?? Self.defaultMargin)
    }

    mutating func setMargin(_ value: Int, for presetID: String) {
        let normalized = Self.normalizedMargin(value)
        if normalized == Self.defaultMargin { margins.removeValue(forKey: presetID) }
        else { margins[presetID] = normalized }
    }

    /// Restores one preset's margin to 100% without touching the rest.
    mutating func resetMargin(for presetID: String) {
        margins.removeValue(forKey: presetID)
    }

    static func normalizedSealScale(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSealScale }
        let clamped = min(max(value, sealScaleRange.lowerBound), sealScaleRange.upperBound)
        let stepped = (clamped / sealScaleStep).rounded() * sealScaleStep
        let bounded = min(max(stepped, sealScaleRange.lowerBound), sealScaleRange.upperBound)
        return (bounded * 1000).rounded() / 1000
    }

    mutating func setSealScale(_ value: Double) {
        sealScale = Self.normalizedSealScale(value)
    }

    mutating func resetSealAppearance() {
        sealPreset = .long
        sealFont = .chongxi
        sealStyle = .cinnabar
        sealScale = Self.defaultSealScale
    }

    // MARK: Text

    static func isShared(_ field: MobileFrameTextField) -> Bool {
        switch field {
        case .title, .author, .year, .note, .sealText: true
        default: false
        }
    }

    func textOverride(_ field: MobileFrameTextField, presetID: String) -> MobileFrameTextOverride {
        if Self.isShared(field) {
            return sharedText[field.rawValue] ?? MobileFrameTextOverride(mode: .inherit, value: "")
        }
        return templateText[presetID]?[field.rawValue] ?? MobileFrameTextOverride(mode: .inherit, value: "")
    }

    mutating func setText(_ override: MobileFrameTextOverride, for field: MobileFrameTextField, presetID: String) {
        var sanitized = override
        sanitized.value = MobileFrameTextOverride.sanitized(sanitized.value, for: field)
        if Self.isShared(field) {
            sharedText[field.rawValue] = sanitized
        } else {
            var table = templateText[presetID] ?? [:]
            table[field.rawValue] = sanitized
            templateText[presetID] = table
        }
    }

    mutating func resetText(for field: MobileFrameTextField, presetID: String) {
        if Self.isShared(field) { sharedText.removeValue(forKey: field.rawValue) }
        else {
            templateText[presetID]?.removeValue(forKey: field.rawValue)
            if templateText[presetID]?.isEmpty == true { templateText.removeValue(forKey: presetID) }
        }
    }

    // MARK: Switches

    func isSwitchOn(_ key: MobileFrameSwitchKey, presetID: String) -> Bool {
        switches[Self.switchStorageKey(key, presetID: presetID)] ?? key.defaultEnabled
    }

    mutating func setSwitch(_ key: MobileFrameSwitchKey, on: Bool, presetID: String) {
        let storageKey = Self.switchStorageKey(key, presetID: presetID)
        if on == key.defaultEnabled { switches.removeValue(forKey: storageKey) }
        else { switches[storageKey] = on }
    }

    mutating func resetSwitch(_ key: MobileFrameSwitchKey, presetID: String) {
        switches.removeValue(forKey: Self.switchStorageKey(key, presetID: presetID))
    }

    /// Switches are stored with the preset identity so one template's choices
    /// never bleed into another. The slash is not used by any preset ID.
    static func switchStorageKey(_ key: MobileFrameSwitchKey, presetID: String) -> String {
        presetID + "/" + key.rawValue
    }

    // MARK: Reset

    /// Clears mount choices for the current photo only. The local signature
    /// library and the filmed edge are untouched.
    mutating func resetStyle(for presetID: String) {
        margins.removeValue(forKey: presetID)
        sharedText.removeAll()
        templateText.removeValue(forKey: presetID)
        switches = switches.filter { !$0.key.hasPrefix(presetID + "/") }
        acrylicBacking = .fallback
        if presetID == "vermilionSeal" { resetSealAppearance() }
        signature = SignaturePlacement()
    }

    mutating func clamp() {
        margins = margins.mapValues { Self.normalizedMargin($0) }
        // A caption pasted onto an old square must not lose characters.
        if sealPreset == nil, (sharedText[MobileFrameTextField.sealText.rawValue]?.value.count ?? 0) > 4 {
            sealPreset = .long
        }
        sealScale = Self.normalizedSealScale(sealScale)
        signature.clamp()
    }
}
