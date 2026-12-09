import CoreText
import Foundation

/// The frame typography follows the design reference's own font stacks:
/// Georgia/Songti for serif, Helvetica Neue/PingFang for sans, Menlo/Hiragino
/// for mono, Snell Roundhand/Kaiti for script, and Kaiti for seal titles.
/// iOS ships those faces, but the app also embeds open-licensed fallbacks so a
/// missing face can never change a frame's typography on another runtime.
enum MobileFrameFontRegistry {
    struct BundledFont: Sendable {
        let resource: String
        let family: String
        let postScript: String
    }

    /// Only the fallback faces that are not guaranteed by the design stacks
    /// themselves are embedded; CJK glyph fallback still uses the system's
    /// Songti/PingFang/Kaiti faces through the cascade list.
    static let bundledFonts: [BundledFont] = [
        .init(resource: "Gelasio-Variable", family: "Gelasio", postScript: "Gelasio-Regular"),
        .init(resource: "Gelasio-Italic-Variable", family: "Gelasio", postScript: "Gelasio-Italic"),
        .init(resource: "GreatVibes-Regular", family: "Great Vibes", postScript: "GreatVibes-Regular"),
        .init(resource: "Inter-Variable", family: "Inter", postScript: "Inter-Regular"),
        .init(resource: "JetBrainsMono-Variable", family: "JetBrains Mono", postScript: "JetBrainsMono-Regular"),
        .init(resource: "LXGWWenKai-Regular", family: "LXGW WenKai", postScript: "LXGWWenKai-Regular"),
        .init(resource: "NotoSerifSC-Variable", family: "Noto Serif SC", postScript: "NotoSerifSC-Regular"),
        .init(resource: "ChongXiSmallSeal", family: "Chong Xi Small Seal", postScript: "ChongXiSmallSeal"),
        .init(resource: "EBAS-Shuowen", family: "EBAS", postScript: "EBAS")
    ]

    struct FaceChoice: Sendable {
        /// The face used by the original design.
        let designName: String
        /// The embedded fallback used only when the design face is unavailable.
        let bundledName: String?
        /// The original design's fallback stack, in order.
        let cascades: [String]
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var didRegister = false
        var registered: [String: Bool] = [:]
    }

    private static let state = State()

    static func faceChoice(for family: MobileFrameFontFamily) -> FaceChoice {
        switch family {
        case .serif:
            return FaceChoice(designName: "Georgia", bundledName: "Gelasio",
                              cascades: ["Songti SC", "STSong", "Noto Serif SC", "LXGW WenKai"])
        case .sans:
            return FaceChoice(designName: "Helvetica Neue", bundledName: "Inter",
                              cascades: ["PingFang SC", "Hiragino Sans GB"])
        case .mono:
            return FaceChoice(designName: "Menlo", bundledName: "JetBrains Mono",
                              cascades: ["Hiragino Sans GB", "PingFang SC"])
        case .handwriting:
            return FaceChoice(designName: "Snell Roundhand", bundledName: "Great Vibes",
                              cascades: ["Brush Script MT", "Kaiti SC", "LXGW WenKai", "Songti SC"])
        case .italic:
            return FaceChoice(designName: "Georgia-Italic", bundledName: "Gelasio-Italic",
                              cascades: ["Songti SC", "Noto Serif SC"])
        case .kai:
            return FaceChoice(designName: "Kaiti SC", bundledName: "LXGW WenKai",
                              cascades: ["Songti SC", "Noto Serif SC", "STSong"])
        case .system:
            // The actual face is created with UIFont.systemFont in
            // MobileFrameTypography so the selected weight is honoured.
            return FaceChoice(designName: "System Font", bundledName: nil,
                              cascades: ["PingFang SC", "Hiragino Sans GB", "Songti SC"])
        }
    }

    /// Registers every embedded font once. Missing bundle resources (headless
    /// typecheckers and small test harnesses) are recorded and never crash.
    static func ensureRegistered() {
        state.lock.lock()
        if state.didRegister {
            state.lock.unlock()
            return
        }
        state.didRegister = true
        state.lock.unlock()
        for font in bundledFonts {
            let url = Bundle.main.url(forResource: font.resource, withExtension: "ttf")
                ?? Bundle.main.url(forResource: font.resource, withExtension: "otf")
            guard let url else {
                state.lock.lock(); state.registered[font.postScript] = false; state.lock.unlock()
                continue
            }
            var error: Unmanaged<CFError>?
            let success = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            _ = error
            let available = success || rawIsAvailable(font.postScript)
            state.lock.lock(); state.registered[font.postScript] = available; state.lock.unlock()
        }
    }

    static func isAvailable(_ name: String) -> Bool {
        ensureRegistered()
        return rawIsAvailable(name)
    }

    /// The first available PostScript name for a seal face, or nil when every
    /// embedded candidate is missing (the caller then skips drawing rather than
    /// filling tofu into the seal).
    static func availableSealFontName(_ font: MobileSealFont) -> String? {
        ensureRegistered()
        for name in font.postScriptNames where rawIsAvailable(name) { return name }
        return nil
    }

    static func registeredBundledFonts() -> [String] {
        ensureRegistered()
        state.lock.lock()
        defer { state.lock.unlock() }
        return bundledFonts.filter { state.registered[$0.postScript] == true }
            .map { $0.postScript }
            .sorted()
    }

    /// One machine-readable record per design family for the diagnostic
    /// experiment and for the human validation report.
    static func diagnostics() -> [[String: Any]] {
        ensureRegistered()
        return MobileFrameFontFamily.allCases.map { family in
            let choice = faceChoice(for: family)
            let designAvailable = isAvailable(choice.designName)
            let bundledAvailable = choice.bundledName.map { isAvailable($0) } ?? false
            let selected: String
            let source: String
            if designAvailable {
                selected = choice.designName
                source = "design"
            } else if bundledAvailable, let bundled = choice.bundledName {
                selected = bundled
                source = "bundled"
            } else {
                selected = choice.designName
                source = "systemSubstitute"
            }
            let font = CTFontCreateWithName(selected as CFString, 12, nil)
            let familyName = CTFontCopyFamilyName(font) as String
            let postScript = CTFontCopyPostScriptName(font) as String
            return ["family": family.rawValue,
                    "designName": choice.designName,
                    "bundledName": choice.bundledName ?? "",
                    "designAvailable": designAvailable,
                    "bundledAvailable": bundledAvailable,
                    "selected": selected,
                    "source": source,
                    "resolvedFamily": familyName,
                    "resolvedPostScript": postScript,
                    "cascade": choice.cascades]
        }
    }

    private static func rawIsAvailable(_ name: String) -> Bool {
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        let family = normalize(CTFontCopyFamilyName(font) as String)
        let postScript = normalize(CTFontCopyPostScriptName(font) as String)
        let wanted = normalize(name)
        return family == wanted || postScript == wanted || postScript.hasPrefix(wanted + "-")
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
    }
}
