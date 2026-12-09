import CoreGraphics
import Foundation

/// Font choices for the 08 seal face. The default is the design's 崇羲篆體;
/// the other faces come from the same reference sheet and are embedded so a
/// seal never falls back to an arbitrary system font.
enum MobileSealFont: String, CaseIterable, Codable, Sendable {
    case chongxi
    case kai
    case song
    case shuowen

    var displayName: String {
        switch self {
        case .chongxi: "崇羲篆体"
        case .kai: "霞鹜文楷"
        case .song: "思源宋体"
        case .shuowen: "说文解字"
        }
    }

    /// PostScript names in preference order. The drawing code uses the first
    /// name that Core Text resolves; embedded fonts are registered at launch.
    var postScriptNames: [String] {
        switch self {
        case .chongxi: ["ChongXiSmallSeal"]
        case .kai: ["LXGWWenKai-Regular", "LXGW WenKai"]
        case .song: ["NotoSerifSC-Regular", "Noto Serif SC"]
        case .shuowen: ["EBAS"]
        }
    }
}

/// Cinnabar palette from the seal design doc. The style also seeds the rough
/// edge so switching style changes the chipped outline without changing the
/// text or geometry.
enum MobileSealStyle: String, CaseIterable, Codable, Sendable {
    case cinnabar
    case warmCinnabar
    case oldCinnabar
    case neutralCinnabar

    var displayName: String {
        switch self {
        case .cinnabar: "朱砂"
        case .warmCinnabar: "暖朱"
        case .oldCinnabar: "旧朱"
        case .neutralCinnabar: "中性朱"
        }
    }

    var redHex: String {
        switch self {
        case .cinnabar: "#9f2a21"
        case .warmCinnabar: "#a63025"
        case .oldCinnabar: "#96231b"
        case .neutralCinnabar: "#a52a20"
        }
    }

    var edgeSeed: UInt32 {
        switch self {
        case .cinnabar: 7
        case .warmCinnabar: 23
        case .oldCinnabar: 41
        case .neutralCinnabar: 59
        }
    }
}

enum MobileSealText {
    static func sanitize(_ value: String) -> String {
        var output = ""
        for character in value {
            if isHan(character) { output.append(character) }
            if output.count == 6 { break }
        }
        return output
    }

    static func isHan(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }
}

struct SealDesign: Codable, Equatable, Sendable {
    enum Face: String, Codable, Sendable { case seal, kai }
    enum Cut: String, Codable, Sendable { case intaglio, relief }
    enum Shape: String, Codable, Sendable { case rectangle, rounded, oval, circle }
    enum Style: String, Codable, Sendable, CaseIterable { case long, red, oval }
    var version = 1
    var text: String
    var face = Face.seal
    var cut = Cut.intaglio
    var shape = Shape.rectangle
    var columns: [Int] = [] // reading order, rightmost first
    var aspect = 0.0 // zero selects the layout's default
    var margin = 0.075, gap = 0.042, border = 0.035, weight = 0.012
    var wear = 0.45, inkVariation = 0.35, edgeSpread = 0.38, glyphSpread = 0.22
    var rgb: UInt32 = 0xA12D23
    var seed: UInt32 = 63
    init(_ text: String, style: Style = .long) {
        self.text = text
        let n = text.count
        rgb = 0x804132
        margin = 0.033
        gap = 0.017
        weight = n > 4 ? 0.015 : 0.021
        wear = 0.32
        inkVariation = 0.17
        edgeSpread = 0.86
        glyphSpread = 0.62
        border = 0.021
        aspect = [1,0.76,0.73,0.72,0.62,0.56,0.85][(1...6).contains(n) ? n : 0]
        if style == .red {
            cut = .relief
            border = 0.029
            aspect = n == 5 ? 0.78 : 0.91
        }
        if style == .oval {
            shape = .oval
            aspect = 0.665
            margin = 0.03
        }
        for c in text.utf8 { seed = (seed ^ UInt32(c)) &* 16777619 }
    }
    static func choices(_ n: Int) -> [[Int]] {
        switch n {
        case 1: return [[1]]
        case 2: return [[1,1],[2]]
        case 3: return [[1,2],[2,1],[1,1,1]]
        case 4: return [[2,2],[1,2,1]]
        case 5: return [[2,3],[3,2],[2,1,2]]
        case 6: return [[2,2,2],[3,3]]
        default: return []
        }
    }
}

extension SealDesign.Style {
    var title: String {
        switch self {
        case .long: "白文长印"
        case .red: "朱文方印"
        case .oval: "白文椭印"
        }
    }
}
