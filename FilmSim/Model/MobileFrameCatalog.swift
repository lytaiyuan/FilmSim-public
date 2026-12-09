import Foundation

// MARK: - Stable preset identity

enum MobileFrameGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case classic
    case woodMetal
    case floatFrame
    case exhibit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: "经典装裱"
        case .woodMetal: "木作与金属"
        case .floatFrame: "悬浮装裱"
        case .exhibit: "展签与版式"
        }
    }
}

/// Frame material family. Raw values match the design reference's rail names
/// and select one fixed palette below.
enum MobileFrameRail: String, CaseIterable, Codable, Sendable {
    case black, graphite, white, ivory, red, wine, silver, oak, maple, walnut, gold, clear, none

    /// True for rails whose grain must run along each rail's long axis.
    var isWood: Bool {
        switch self { case .oak, .maple, .walnut: true; default: false }
    }
}

/// Treatment pipeline selector. The native compositor implements one drawing
/// routine per case; the preset table below chooses one per frame.
enum MobileFrameTreatment: String, CaseIterable, Codable, Sendable {
    case bevel
    case shadow
    case signature
    case silverline
    case deckle
    case seal
    case linen
    case acrylic
    case index
    case goldline
    case tray
    case archive
    case double
    case corners
    case plaque
}

// MARK: - Typography identity

enum MobileFrameFontFamily: String, CaseIterable, Codable, Sendable {
    case serif
    case sans
    case mono
    case handwriting
    case italic
    case kai
    /// The system face used by the personal signature. Template typography
    /// keeps its own designed families; this case exists so the signature can
    /// resolve through the same measurement/drawing path.
    case system

    var displayName: String {
        switch self {
        case .serif: "宋体"
        case .sans: "无衬线"
        case .mono: "等宽"
        case .handwriting: "手写"
        case .italic: "斜体"
        case .kai: "楷体"
        case .system: "系统"
        }
    }
}

enum MobileFrameTextAlignment: String, CaseIterable, Codable, Sendable {
    case leading, center, trailing
}

struct MobileFrameTextStyle: Equatable, Sendable {
    var family: MobileFrameFontFamily
    var size: Double
    var color: String
    var alignment: MobileFrameTextAlignment
    var maximumLines: Int
    var minimumScale: Double
    /// Slight decorative rotation in radians, matching the design reference.
    var rotation: Double = 0

    init(family: MobileFrameFontFamily, size: Double, color: String,
         alignment: MobileFrameTextAlignment = .leading,
         maximumLines: Int = 1, minimumScale: Double = 0.75, rotation: Double = 0) {
        self.family = family
        self.size = size
        self.color = color
        self.alignment = alignment
        self.maximumLines = maximumLines
        self.minimumScale = minimumScale
        self.rotation = rotation
    }
}

// MARK: - Text slots

/// One editable field a preset prints. The resolver turns these into absolute
/// design-unit placements; drawing never invents visible text.
struct MobileFrameTextSlot: Equatable, Sendable {
    let field: MobileFrameTextField
    let style: MobileFrameTextStyle
}

// MARK: - Signature rule

/// Where the personal signature can live for one preset. The solver uses this
/// to reserve a safe area before the outer canvas is finalised.
struct MobileFrameSignatureRule: Equatable, Sendable {
    enum Slot: Equatable, Sendable {
        /// 04: the right-hand caption slot, shared with the printed author.
        case rightCaption
        /// Most presets: the bottom mat, preferring the trailing edge.
        case bottomTrailing
        /// 08: below the seal column.
        case belowSeal
        /// 20: a separate line below the plaque.
        case belowPlaque
        /// 11: inside the acrylic sheet, avoiding the corner bolts.
        case acrylicInterior
    }

    var slot: Slot
    var maximumWidthFraction: Double
    var defaultWidthFraction: Double
}

// MARK: - Preset

struct MobileFramePreset: Identifiable, Equatable, Sendable {
    let id: String
    let number: Int
    let name: String
    let englishName: String
    let group: MobileFrameGroup
    let note: String
    let material: String
    let mount: String
    let rail: MobileFrameRail
    let painting: MobileFrameTreatment
    /// Rail width, side padding, top padding and bottom padding in design
    /// units on a 1000-unit-wide finished photo.
    let railWidth: Int
    let sideMargin: Int
    let topMargin: Int
    let bottomMargin: Int
    /// Backing colour as an sRGB hex literal, or "transparent" for 11.
    let background: String
    let annotations: [String]

    /// Extra paper column reserved for 08's vertical title, design units.
    var extraRightDesign: Int { painting == .seal ? 132 : 0 }

    var backgroundColour: MobileFrameColor? {
        background == "transparent" ? nil : MobileFrameColor(hex: background)
    }

    var supportsGenericCaption: Bool {
        switch id {
        case "signedEdition", "vermilionSeal", "exhibitionIndex", "archiveRecord", "midnightPlaque":
            false
        default:
            true
        }
    }

    var acrylicBacked: Bool { painting == .acrylic }

    /// The editable fields this preset exposes, in editor order.
    var textFields: [MobileFrameTextField] {
        switch painting {
        case .signature: [.edition, .title, .author]
        case .seal: [.title, .author, .year, .sealText]
        case .index: [.indexNumber, .title, .author, .series, .year]
        case .archive: [.title, .year, .author, .archiveID]
        case .plaque: [.title, .author, .year]
        default: [.title, .author, .year, .note]
        }
    }

    /// Template-owned strings. Adding a frame starts with the sample copy from
    /// the original design mockup (04 edition, 08 seal/subtitle, 12 index,
    /// 16 archive, 20 plaque, generic caption title). Only the photo title is
    /// replaced with the app's placeholder 「照片标题」; every value remains
    /// editable/hidable and 「恢复本款默认」 returns to these strings.
    var templateDefaultTexts: [MobileFrameTextField: String] {
        switch painting {
        case .signature:
            return [.edition: "3 / 25", .title: "照片标题", .author: "FilmSim"]
        case .seal:
            return [.title: "照片标题", .author: "FilmSim", .year: "2026",
                    .sealText: "影"]
        case .index:
            return [.indexNumber: "01", .title: "照片标题", .author: "FilmSim",
                    .series: "PHOTOGRAPHIC  STUDIES", .year: "2026"]
        case .archive:
            return [.title: "照片标题", .year: "2026", .author: "FilmSim",
                    .archiveID: "FS – A  /  01"]
        case .plaque:
            return [.title: "照片标题", .author: "FilmSim", .year: "2026"]
        default:
            return [.title: "照片标题"]
        }
    }

    var textSlots: [MobileFrameTextSlot] {
        switch painting {
        case .signature:
            return [
                .init(field: .edition, style: .init(family: .serif, size: 23, color: "#69665e")),
                .init(field: .title, style: .init(family: .serif, size: 23, color: "#585349",
                                                  alignment: .center, maximumLines: 1)),
                .init(field: .author, style: .init(family: .handwriting, size: 34, color: "#514f4a",
                                                  alignment: .trailing))
            ]
        case .seal:
            return [
                .init(field: .title, style: .init(family: .kai, size: 35, color: "#312c20",
                                                  alignment: .center)),
                .init(field: .author, style: .init(family: .serif, size: 17, color: "#5d503a")),
                .init(field: .year, style: .init(family: .serif, size: 17, color: "#5d503a")),
                .init(field: .sealText, style: .init(family: .serif, size: 21, color: "#fff2dc",
                                                     alignment: .center))
            ]
        case .index:
            return [
                .init(field: .indexNumber, style: .init(family: .sans, size: 72, color: "#35322c")),
                .init(field: .title, style: .init(family: .sans, size: 31, color: "#35322c",
                                                  maximumLines: 1)),
                .init(field: .author, style: .init(family: .sans, size: 18, color: "#62615c")),
                .init(field: .series, style: .init(family: .mono, size: 17, color: "#35322c",
                                                   alignment: .trailing)),
                .init(field: .year, style: .init(family: .mono, size: 20, color: "#35322c",
                                                 alignment: .trailing))
            ]
        case .archive:
            return [
                .init(field: .title, style: .init(family: .mono, size: 23, color: "#35322c",
                                                  maximumLines: 1)),
                .init(field: .year, style: .init(family: .mono, size: 23, color: "#35322c")),
                .init(field: .author, style: .init(family: .mono, size: 17, color: "#605b51")),
                .init(field: .archiveID, style: .init(family: .mono, size: 19, color: "#35322c",
                                                      alignment: .trailing))
            ]
        case .plaque:
            return [
                .init(field: .title, style: .init(family: .serif, size: 24, color: "#413216",
                                                  alignment: .center)),
                .init(field: .author, style: .init(family: .serif, size: 16, color: "#413216",
                                                   alignment: .center)),
                .init(field: .year, style: .init(family: .serif, size: 16, color: "#413216",
                                                 alignment: .center))
            ]
        default:
            return [
                .init(field: .title, style: .init(family: .serif, size: 26, color: "#35322c",
                                                  maximumLines: 2)),
                .init(field: .author, style: .init(family: .serif, size: 18, color: "#5d503a")),
                .init(field: .year, style: .init(family: .serif, size: 18, color: "#5d503a")),
                .init(field: .note, style: .init(family: .serif, size: 15, color: "#6a675f"))
            ]
        }
    }

    var signatureRule: MobileFrameSignatureRule {
        switch painting {
        case .signature:
            MobileFrameSignatureRule(slot: .rightCaption, maximumWidthFraction: 0.27, defaultWidthFraction: 0.18)
        case .seal:
            MobileFrameSignatureRule(slot: .belowSeal, maximumWidthFraction: 0.34, defaultWidthFraction: 0.18)
        case .plaque:
            MobileFrameSignatureRule(slot: .belowPlaque, maximumWidthFraction: 0.46, defaultWidthFraction: 0.18)
        case .acrylic:
            MobileFrameSignatureRule(slot: .acrylicInterior, maximumWidthFraction: 0.30, defaultWidthFraction: 0.16)
        default:
            MobileFrameSignatureRule(slot: .bottomTrailing, maximumWidthFraction: 0.42, defaultWidthFraction: 0.18)
        }
    }

    /// 04 prints the author and the personal signature in the same right-hand
    /// slot; the signature replaces the printed author until it is removed.
    var signatureReplacesAuthor: Bool { painting == .signature }
}

// MARK: - Palette

enum MobileFrameCatalog {
    /// Bumping this invalidates every cached framed result; the version is part
    /// of the result key. Materials and typography live together under it.
    static let version = "frames-1.6"

    static let all: [MobileFramePreset] = [
        MobileFramePreset(id: "museumBlack", number: 1, name: "经典黑框", englishName: "Museum Black", group: .classic, note: "细黑框把视线收回画面。下边的白卡比上边略宽，让照片看起来稳稳地落在框里，尤其适合成组展出。", material: "哑光黑铝", mount: "暖白卡纸 · 下宽上窄", rail: .black, painting: .bevel, railWidth: 24, sideMargin: 128, topMargin: 122, bottomMargin: 159, background: "#f6f4ed", annotations: ["哑光细框", "暖白斜切口", "加宽下沿"]),
        MobileFramePreset(id: "naturalOak", number: 2, name: "浅橡原木", englishName: "Natural Oak", group: .woodMetal, note: "浅橡木顺着四条框边走纹，在转角处斜接。窄一些的米白卡纸让木色靠近画面，适合有阳光、草木和肤色的照片。", material: "白橡木 · 斜接角", mount: "米白卡纸 · 等宽开窗", rail: .oak, painting: .bevel, railWidth: 42, sideMargin: 85, topMargin: 85, bottomMargin: 85, background: "#f5f1e6", annotations: ["白橡木纹", "斜切纸芯", "等宽卡纸"]),
        MobileFramePreset(id: "shadowBox", number: 3, name: "悬浮暗盒", englishName: "Shadow Box", group: .floatFrame, note: "照片四周留一圈白色纸边，整张相纸浮在深灰背板上。边缘投下的窄影让人能分辨纸张与盒底之间的距离。", material: "深灰盒框", mount: "白边相纸 · 炭灰背板", rail: .graphite, painting: .shadow, railWidth: 28, sideMargin: 106, topMargin: 106, bottomMargin: 119, background: "#393937", annotations: ["深盒内壁", "相纸白边", "背板投影"]),
        MobileFramePreset(id: "signedEdition", number: 4, name: "铅笔签名", englishName: "Signed Edition", group: .exhibit, note: "把底边留给版号、作品名和签名，三处文字沿同一条基线排开。黑框很轻，近看才会注意到纸上的字迹。", material: "乌木色窄框", mount: "棉纸 · 版号与落款", rail: .black, painting: .signature, railWidth: 14, sideMargin: 102, topMargin: 98, bottomMargin: 170, background: "#f6f3ea", annotations: ["乌木窄框", "棉纸留白", "版号与落款"]),
        MobileFramePreset(id: "silverKeyline", number: 5, name: "黑卡银线", englishName: "Silver Keyline", group: .classic, note: "大片炭黑卡纸压低照片周围的亮度，一道银灰细线把暗部从黑底中分离出来。可以换成黑白样片看阴影的层次。", material: "石墨黑铝", mount: "黑芯卡纸 · 银灰细线", rail: .black, painting: .silverline, railWidth: 22, sideMargin: 142, topMargin: 138, bottomMargin: 165, background: "#222321", annotations: ["黑铝框", "银灰内线", "黑芯卡纸"]),
        MobileFramePreset(id: "brushedSilver", number: 6, name: "拉丝银铝", englishName: "Brushed Silver", group: .woodMetal, note: "窄银边只在转角和棱线上闪一下。冷白衬纸衔接金属与影像，适合建筑的直线、玻璃反光和硬朗的黑白影调。", material: "银色拉丝铝", mount: "冷白卡纸 · 窄边", rail: .silver, painting: .bevel, railWidth: 25, sideMargin: 60, topMargin: 60, bottomMargin: 72, background: "#f0f1f0", annotations: ["拉丝银铝", "冷白纸芯", "窄边留白"]),
        MobileFramePreset(id: "deckleEdge", number: 7, name: "毛边棉纸", englishName: "Deckle Edge", group: .floatFrame, note: "手工纸的边缘有细小起伏，露出底下的亚麻布。照片完整印在毛边以内，适合看重纸面触感的静物与风景。", material: "浅枫木", mount: "手撕棉纸 · 亚麻背衬", rail: .maple, painting: .deckle, railWidth: 30, sideMargin: 142, topMargin: 135, bottomMargin: 151, background: "#b7ad99", annotations: ["枫木框", "棉纸毛边", "亚麻背衬"]),
        MobileFramePreset(id: "vermilionSeal", number: 8, name: "朱印小品", englishName: "Vermilion Seal", group: .exhibit, note: "右侧多留一列纸，竖排题名、细字落款与一方朱印依次落下。横幅多了一处停笔，竖幅则更像一页册画。", material: "深色胡桃木", mount: "暖色素纸 · 竖题与朱印", rail: .walnut, painting: .seal, railWidth: 19, sideMargin: 84, topMargin: 86, bottomMargin: 108, background: "#ede6d5", annotations: ["深木细框", "素纸开窗", "竖题与朱印"]),
        MobileFramePreset(id: "whiteOnWhite", number: 9, name: "白中白", englishName: "White on White", group: .classic, note: "白色框条和衬纸之间只靠一层浅影分界。四边收得很窄，适合天空、雪地或大面积浅色背景。", material: "哑白漆木", mount: "白芯卡纸 · 窄窗", rail: .white, painting: .bevel, railWidth: 34, sideMargin: 54, topMargin: 54, bottomMargin: 54, background: "#fbfaf6", annotations: ["白漆框", "白芯斜口", "等宽窄窗"]),
        MobileFramePreset(id: "walnutLinen", number: 10, name: "胡桃与麻", englishName: "Walnut & Linen", group: .woodMetal, note: "深胡桃木围住一圈经纬分明的麻布，内侧再嵌一道细木条。里外两道木色呼应，适合暖调静物和室内人像。", material: "黑胡桃木 · 内嵌细木线", mount: "本色亚麻衬板", rail: .walnut, painting: .linen, railWidth: 53, sideMargin: 118, topMargin: 118, bottomMargin: 138, background: "#d6cbb4", annotations: ["胡桃木纹", "内嵌木线", "亚麻织纹"]),
        MobileFramePreset(id: "acrylicFloat", number: 11, name: "透明夹层", englishName: "Acrylic Float", group: .floatFrame, note: "四枚金属螺柱把两片透明板固定在角上，相片像悬在墙前。切换展墙颜色，可以直接看到透明边缘的变化。", material: "透明亚克力 · 银色螺柱", mount: "无卡纸 · 四角固定", rail: .clear, painting: .acrylic, railWidth: 9, sideMargin: 93, topMargin: 93, bottomMargin: 93, background: "transparent", annotations: ["透明板边", "悬空相纸", "金属螺柱"]),
        MobileFramePreset(id: "exhibitionIndex", number: 12, name: "展览图录", englishName: "Exhibition Index", group: .exhibit, note: "左下角用醒目的编号起笔，作品信息沿细线排开。一小块朱红色像目录索引，适合同一专题连续编号的作品。", material: "无外框", mount: "暖白印纸 · 网格展签", rail: .none, painting: .index, railWidth: 0, sideMargin: 64, topMargin: 64, bottomMargin: 188, background: "#f7f5ed", annotations: ["印纸外缘", "等宽页边", "图录展签"]),
        MobileFramePreset(id: "quietMargin", number: 13, name: "宽幅留白", englishName: "Quiet Margin", group: .classic, note: "把照片缩放在大面积暖白纸中央，底边再多留一截。留白加宽后，观众得走近一些才能看清细节，适合画面安静的小幅作品。", material: "象牙白木框", mount: "宽棉卡 · 重心上移", rail: .ivory, painting: .bevel, railWidth: 25, sideMargin: 252, topMargin: 240, bottomMargin: 318, background: "#f5f0e4", annotations: ["象牙白框", "棉卡开窗", "加宽下沿"]),
        MobileFramePreset(id: "antiqueGilt", number: 14, name: "古金线脚", englishName: "Antique Gilt", group: .woodMetal, note: "外沿、凹槽和内唇分成三层，金色只在凸起处变亮。灰绿色衬纸隔开金属与照片，适合古典肖像或浓郁的静物。", material: "仿古金箔 · 多层线脚", mount: "鼠尾草灰卡 · 金色内线", rail: .gold, painting: .goldline, railWidth: 56, sideMargin: 115, topMargin: 112, bottomMargin: 136, background: "#abae9e", annotations: ["仿古金线脚", "金色内线", "灰绿卡纸"]),
        MobileFramePreset(id: "trayFrame", number: 15, name: "窄缝浮框", englishName: "Tray Frame", group: .floatFrame, note: "画面一直延伸到裱板边缘，四周只留一道暗缝。浅木框与照片之间没有白卡，适合色彩饱满、构图紧凑的作品。", material: "浅橡木托框", mount: "无卡纸 · 四周留缝", rail: .oak, painting: .tray, railWidth: 36, sideMargin: 29, topMargin: 29, bottomMargin: 29, background: "#29251f", annotations: ["橡木托框", "悬浮板边", "内侧暗缝"]),
        MobileFramePreset(id: "archiveRecord", number: 16, name: "馆藏档案", englishName: "Archive Record", group: .exhibit, note: "把照片当作一件馆藏来编目。底部压出两行打字机体小字，左边记录题名与作者，右边留给藏品号和示意条码。", material: "无外框", mount: "灰米色档案纸 · 编目栏", rail: .none, painting: .archive, railWidth: 0, sideMargin: 79, topMargin: 79, bottomMargin: 156, background: "#e2dfd3", annotations: ["档案纸", "纸面开窗", "馆藏编号"]),
        MobileFramePreset(id: "bordeauxDouble", number: 17, name: "酒红双卡", englishName: "Bordeaux Double Mat", group: .classic, note: "在象牙白卡纸下垫一张酒红色内卡，只露出窄窄一圈。内卡把画面中的暖色引到纸上，又不至于铺满整张衬纸。", material: "酒红色漆框", mount: "象牙白外卡 · 酒红内卡", rail: .wine, painting: .double, railWidth: 29, sideMargin: 138, topMargin: 133, bottomMargin: 158, background: "#f3efdf", annotations: ["酒红漆框", "双层斜切口", "象牙白外卡"]),
        MobileFramePreset(id: "signalRed", number: 18, name: "朱漆细框", englishName: "Signal Red", group: .woodMetal, note: "用一条亮红漆框给大面积冷色定下边界。框条很薄，衬纸却留得宽，红色和照片里的小色块可以隔空呼应。", material: "朱红亮漆木框", mount: "雾灰卡纸 · 宽边", rail: .red, painting: .bevel, railWidth: 23, sideMargin: 157, topMargin: 157, bottomMargin: 181, background: "#e5e5de", annotations: ["朱红漆面", "浅灰开窗", "宽幅衬纸"]),
        MobileFramePreset(id: "photoCorners", number: 19, name: "相册角贴", englishName: "Photo Corners", group: .floatFrame, note: "四枚黑色三角角贴扣在相纸的白边上，露出下面的深褐衬页。旧相册里固定照片的办法，也适合一组旅行小照。", material: "深棕木框", mount: "白边相纸 · 四角贴装", rail: .walnut, painting: .corners, railWidth: 24, sideMargin: 126, topMargin: 126, bottomMargin: 149, background: "#837463", annotations: ["深棕木框", "相纸白边", "三角角贴"]),
        MobileFramePreset(id: "midnightPlaque", number: 20, name: "靛蓝题签", englishName: "Midnight Plaque", group: .exhibit, note: "深靛蓝绒面留出宽底边，中央嵌一枚拉丝黄铜签。名字和年份刻在金属上，适合纪念作品或一组展览的收尾。", material: "黑色细框", mount: "靛蓝绒面 · 黄铜铭牌", rail: .black, painting: .plaque, railWidth: 23, sideMargin: 111, topMargin: 111, bottomMargin: 191, background: "#1f3042", annotations: ["黑色细框", "绒面开窗", "黄铜铭牌"]),
    ]

    static func preset(id: String) -> MobileFramePreset? {
        all.first { $0.id == id }
    }

    static func presets(in group: MobileFrameGroup) -> [MobileFramePreset] {
        all.filter { $0.group == group }
    }

    /// Rail palettes extracted from the design reference's finishes map. Order
    /// is the vertical rail gradient: outer edge through inner lip.
    static let railPalettes: [MobileFrameRail: [String]] = [
        .black: ["#161616", "#383837", "#282827", "#212120", "#121211", "#101010", "#393938"],
        .graphite: ["#20211e", "#5c5c58", "#41423f", "#363734", "#222320", "#161715", "#474844"],
        .white: ["#c8c8c2", "#fffffe", "#f6f6f3", "#f3f3ef", "#e5e5de", "#c7c8c1", "#fdfdf9"],
        .ivory: ["#c4bcae", "#fffef9", "#f4efe3", "#ede7d9", "#e4dccd", "#b9b19e", "#f4efdf"],
        .red: ["#772516", "#ee6d47", "#ce3920", "#cb341d", "#b32b16", "#882616", "#dc4b33"],
        .wine: ["#32181b", "#8e4a47", "#6c302f", "#61292c", "#532324", "#351617", "#773736"],
        .silver: ["#777b7a", "#ffffff", "#b6b8b8", "#e2e2df", "#aaaead", "#868988", "#f7f8f3"],
        .oak: ["#896443", "#ecd2a9", "#d4ad7d", "#cda578", "#bd946b", "#94704c", "#e6c99f"],
        .maple: ["#ac875b", "#ffebc7", "#edd0a3", "#ebcd9e", "#ddbc90", "#b28d5d", "#ead0a5"],
        .walnut: ["#301e16", "#805b43", "#60402e", "#573a29", "#482c1f", "#28170e", "#724f3b"],
        .gold: ["#574326", "#e3c383", "#ab8143", "#705329", "#c09b56", "#84612c", "#f3d898", "#80602e", "#594123", "#d5b16a", "#967339", "#f4d89c", "#634824"],
    ]
}
