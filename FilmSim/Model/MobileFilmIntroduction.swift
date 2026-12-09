import Foundation

/// Editorial copy for one film stock in the library guide ("胶片图鉴").
///
/// The text is reference material only: it never feeds the engine, the wire
/// edit or a stock's measured profile. The technical line mirrors the summary
/// convention used by the guide document (sensitivity · process · balance).
struct MobileFilmIntroduction: Sendable, Equatable {
    /// One compact line, for example "ISO 400 · C-41 · 日光平衡" or
    /// "EI 1600 · C-41 · 推一档" for a push-processed variant.
    let technicalLine: String
    /// Body paragraphs, rendered in order.
    let paragraphs: [String]
}

/// The hand-curated guide that backs the library's right-hand pane.
///
/// Every filming stock in `Resources/StockCatalog.json` has exactly one entry.
/// `Tools/check-film-catalog.py` asserts that coverage so a future catalog
/// addition cannot silently open the library with an empty introduction.
enum MobileFilmGuide {
    static func introduction(for stock: MobileStock) -> MobileFilmIntroduction? {
        introductions[stock.id]
    }

    static func introduction(forID id: String) -> MobileFilmIntroduction? {
        introductions[id]
    }

    /// Keyed by the catalog's preset ID; ordering follows the catalog's
    /// colour-negative, reversal, black-and-white and cinema groups.
    static let introductions: [String: MobileFilmIntroduction] = [
        // MARK: 彩色负片
        "cinestill_800t": MobileFilmIntroduction(
            technicalLine: "ISO 800 · C-41 · 钨丝灯平衡",
            paragraphs: [
                "CineStill 800T 源自电影胶片 Kodak Vision3 500T，去除了背面的防光晕碳黑层（remjet），因此明亮光源周围容易出现标志性的红色光晕。它针对钨丝灯照明设计，在夜间街道、霓虹灯和室内暖光环境下很有特色。日光下拍摄时，如果不使用色温转换滤镜，画面通常会偏蓝。"
            ]),
        "fujifilm_c200": MobileFilmIntroduction(
            technicalLine: "ISO 200 · C-41 · 日光平衡",
            paragraphs: [
                "C200 是富士面向日常摄影的 ISO 200 彩色负片，色彩明快，绿色和蓝色表现比较清爽，肤色略带粉调。它不像 Pro 400H 那样柔和，也没有 X-Tra 400 那么浓郁，适合阳光充足时拍摄旅行、人物和生活场景。"
            ]),
        "fujifilm_pro_400h": MobileFilmIntroduction(
            technicalLine: "ISO 400 · C-41 · 日光平衡",
            paragraphs: [
                "Pro 400H 以柔和的反差、细腻颗粒和偏清淡的色彩受到人像摄影师欢迎。它对绿色、青色和粉色的表现很有辨识度，适当增加曝光时，画面往往更加明亮柔和。适合婚礼、逆光人像、窗边肖像和浅色系场景。这款胶片已于 2021 年停产。"
            ]),
        "fujifilm_xtra_400": MobileFilmIntroduction(
            technicalLine: "ISO 400 · C-41 · 日光平衡",
            paragraphs: [
                "X-Tra 400 是一款适用范围较广的日常胶片。相比 C200，它的色彩更浓，尤其强调绿色和蓝色，ISO 400 也更适合阴天、室内和光线变化较大的环境。适合街头、旅行及日常记录。如果偏好更柔和的颜色，可以选择 Pro 400H；如果喜欢暖色复古效果，可以试试 Gold 200。"
            ]),
        "kodak_ektar_100": MobileFilmIntroduction(
            technicalLine: "ISO 100 · C-41 · 日光平衡",
            paragraphs: [
                "Ektar 100 的特点是极细的颗粒、较高的饱和度和鲜明的反差，尤其擅长表现红色、蓝色及丰富的自然景物色彩。适合风景、建筑、静物和产品摄影。用于人像时需要留意肤色，它可能让皮肤显得偏红，尤其是在光线不理想或曝光不足时。"
            ]),
        "kodak_gold_200": MobileFilmIntroduction(
            technicalLine: "ISO 200 · C-41 · 日光平衡",
            paragraphs: [
                "Gold 200 是一款色调偏暖的日常胶片，黄色、橙色和红色表现较为突出，容易呈现传统家庭相册中常见的怀旧色彩。它的饱和度适中，颗粒比较细，适合阳光下的人像、旅行和生活记录。如果喜欢温暖、轻松的复古照片，可以优先尝试这一款。"
            ]),
        "kodak_portra_160": MobileFilmIntroduction(
            technicalLine: "ISO 160 · C-41 · 日光平衡",
            paragraphs: [
                "Portra 160 以细腻的颗粒、较低的反差和自然的肤色表现见长。整体色彩柔和，不会刻意增强饱和度，适合人像、婚礼和静物摄影，尤其适合光线充足或比较稳定的环境。相比 Portra 400 和 800，它对欠曝的容忍度较低，拍摄时应尽量保证暗部有足够的曝光。"
            ]),
        "kodak_portra_400": MobileFilmIntroduction(
            technicalLine: "ISO 400 · C-41 · 日光平衡",
            paragraphs: [
                "Portra 400 是广受欢迎的人像胶片，兼顾细腻颗粒、自然肤色和较高的曝光宽容度。它的色彩略偏暖，高光过渡柔和，即使在多云、窗边或光线变化较大的环境中也比较容易获得稳定的效果。适合人像、婚礼、旅行和街头摄影。如果希望增加反差和颗粒感，也可以尝试增感冲洗。"
            ]),
        "kodak_portra_800": MobileFilmIntroduction(
            technicalLine: "ISO 800 · C-41 · 日光平衡",
            paragraphs: [
                "Portra 800 适合室内、黄昏及其他光线不足的场景。与 Portra 400 相比，它的颗粒更明显，整体色调偏暖，但仍保留了 Portra 系列自然的肤色表现。适合夜间人像、婚礼现场和街头摄影，也可以通过增感冲洗进一步应对弱光，不过反差和颗粒会随之增加。"
            ]),
        "kodak_portra_800_push1": MobileFilmIntroduction(
            technicalLine: "EI 1600 · C-41 · 推一档",
            paragraphs: [
                "这是 Portra 800 按 EI 1600 曝光并增感冲洗一档后的效果。相比标准版本，反差更强、颗粒更明显，暗部细节有所减少，但仍保留偏暖的肤色特点。适合室内演出、夜间人像和不方便使用闪光灯的场景。"
            ]),
        "kodak_portra_800_push2": MobileFilmIntroduction(
            technicalLine: "EI 3200 · C-41 · 推两档",
            paragraphs: [
                "这是 Portra 800 按 EI 3200 曝光并增感冲洗两档后的效果。颗粒和反差进一步增强，暗部细节损失较多，整体色彩也会显得更深沉。适合舞台、霓虹灯和夜间纪实等场景。如果希望画面保留丰富的阴影细节，标准版本会更合适。"
            ]),
        "kodak_ultramax_400": MobileFilmIntroduction(
            technicalLine: "ISO 400 · C-41 · 日光平衡",
            paragraphs: [
                "Ultramax 400 是面向日常拍摄的高感光度彩色负片，颜色比较鲜艳，反差也比 Gold 200 更明显。ISO 400 让它能够适应更多光线条件，适合旅行、聚会、街头和随手记录。相比 Portra 系列，它更强调鲜明的色彩，而不是特别柔和的肤色过渡。"
            ]),

        // MARK: 反转片
        "fujifilm_provia_100f": MobileFilmIntroduction(
            technicalLine: "ISO 100 · E-6 · 日光平衡",
            paragraphs: [
                "Provia 100F 是一款色彩较为中性、颗粒细腻的反转片。与 Velvia 相比，它的饱和度和反差更适中，适合需要准确表现物体原有颜色的场景。它可以用于风景、人像、建筑和产品摄影，也是希望尝试反转片、又不想让色彩过于浓烈时的选择。"
            ]),
        "fujifilm_velvia_100": MobileFilmIntroduction(
            technicalLine: "ISO 100 · E-6 · 日光平衡",
            paragraphs: [
                "Velvia 100 以高饱和度和鲜明反差著称，尤其擅长表现蓝天、绿植、花卉和日落。它的颗粒很细，画面色彩浓郁，适合风景和自然摄影。不过，用于人像时可能让肤色显得偏红、反差过强。该型号于 2021 年在美国停售。"
            ]),
        "kodak_ektachrome_100": MobileFilmIntroduction(
            technicalLine: "ISO 100 · E-6 · 日光平衡",
            paragraphs: [
                "Ektachrome E100 是柯达重新推出的经典反转片，颗粒非常细，色彩还原相对自然，整体反差比 Velvia 温和。它对蓝色和中性色的表现尤其清晰，适合风景、建筑、产品及人像摄影。相比强调高饱和度的反转片，它更适合希望保留真实色彩的画面。"
            ]),
        "kodak_kodachrome_64": MobileFilmIntroduction(
            technicalLine: "ISO 64 · K-14 · 日光平衡",
            paragraphs: [
                "Kodachrome 64 是经典的柯达反转片，采用特殊的 K-14 冲洗工艺。它以鲜明但不过分夸张的色彩、突出的红色和棕色，以及清晰的细节表现闻名，曾广泛用于旅行和纪实摄影。胶片已于 2009 年停产，最后一家提供 K-14 冲洗服务的机构也在 2010 年结束服务。现在可以通过模拟重新体验它的经典色彩。"
            ]),

        // MARK: 黑白负片
        "fujifilm_neopan_acros_100_ii": MobileFilmIntroduction(
            technicalLine: "ISO 100 · 黑白负片",
            paragraphs: [
                "Acros II 是富士推出的细颗粒黑白胶片，灰阶过渡平滑，能够细致地表现建筑线条、静物纹理和柔和的光影。它的长时间曝光表现尤其出色，在一定曝光时间范围内所需的额外补偿较少，适合夜景、建筑和风景摄影。Acros 系列于 2019 年以 Acros II 的形式重新推出。"
            ]),
        "ilford_hp5_plus_400": MobileFilmIntroduction(
            technicalLine: "ISO 400 · 黑白负片",
            paragraphs: [
                "HP5 Plus 400 是一款适应性很强的黑白胶片，具有中等反差、自然的灰阶过渡和较好的曝光宽容度。它的颗粒感通常比 Tri-X 更温和，也适合通过增感冲洗用于低光场景。无论街头、旅行、人像还是舞台摄影，都可以使用。如果希望保留传统黑白胶片的质感，又不想让反差过于强烈，它是不错的选择。"
            ]),
        "kodak_tmax_100": MobileFilmIntroduction(
            technicalLine: "ISO 100 · 黑白负片",
            paragraphs: [
                "T-Max 100 采用细颗粒乳剂，具有较高的清晰度和丰富的灰阶层次。相比 Tri-X 400，它的颗粒更不明显，适合强调细节、纹理和明暗过渡的照片。推荐用于风景、建筑、静物及需要大幅输出的作品。如果不喜欢明显的颗粒感，可以优先考虑这一款。"
            ]),
        "kodak_tri_x_400": MobileFilmIntroduction(
            technicalLine: "ISO 400 · 黑白负片",
            paragraphs: [
                "Tri-X 400 是经典的黑白纪实胶片，颗粒感比较明显，反差鲜明，能够突出人物轮廓、光影和画面质感。它适合街头、新闻、人像及弱光摄影，也经常通过增感冲洗用于更暗的环境。与追求细腻画质的黑白胶片相比，Tri-X 更适合希望照片保留传统胶片颗粒感的用户。"
            ]),

        // MARK: 电影负片
        "kodak_verita_200d": MobileFilmIntroduction(
            technicalLine: "EI 200 · ECN-2 · 日光平衡",
            paragraphs: [
                "Verita 200D 是柯达的日光型电影负片，整体色彩较浓，反差也比较鲜明。按照本图鉴所采用的模拟设定，它比 Vision3 系列更强调直接的色彩表现，适合日光外景、广告和音乐视频等场景。使用时应注意高光与阴影的细节保留。"
            ]),
        "kodak_vision3_200t": MobileFilmIntroduction(
            technicalLine: "EI 200 · ECN-2 · 钨丝灯平衡",
            paragraphs: [
                "这是一款以钨丝灯照明为基准的 ISO 200 电影负片模拟，适合室内人物、暖光环境和部分夜景。它的颗粒相对细腻，暗部可能带有轻微冷调。与 500T 相比，它更偏向光线条件较好的室内拍摄。在日光下使用时，若不进行色温校正，画面可能偏蓝。"
            ]),
        "kodak_vision3_250d": MobileFilmIntroduction(
            technicalLine: "EI 250 · ECN-2 · 日光平衡",
            paragraphs: [
                "Vision3 250D 是适用范围很广的日光型电影负片。它兼顾细腻颗粒、自然色彩和较高的曝光宽容度，适合人物、纪录片、广告和一般外景拍摄。相比 50D，它在光线不足时更灵活；相比 500T，则更适合日光环境。如果需要一款通用的白天电影胶片，可以从 250D 开始。"
            ]),
        "kodak_vision3_500t": MobileFilmIntroduction(
            technicalLine: "EI 500 · ECN-2 · 钨丝灯平衡",
            paragraphs: [
                "Vision3 500T 是为钨丝灯和弱光环境设计的高感光度电影负片。它具有较好的曝光宽容度，能够在夜景、室内和车内等复杂光线下保留较多暗部细节，适合人物和纪实场景。CineStill 800T 也源自这款胶片，但去除防光晕背层后，两者的高光表现有所不同。"
            ]),
        "kodak_vision3_50d": MobileFilmIntroduction(
            technicalLine: "EI 50 · ECN-2 · 日光平衡",
            paragraphs: [
                "Vision3 50D 是该系列中感光度最低、颗粒最细的日光型电影负片。它具有较高的清晰度和良好的高光细节表现，适合阳光充足的外景、风景和广告拍摄。相比 250D，它更适合追求干净画面和精细纹理的场景，但在弱光下使用会受到较大限制。"
            ]),
    ]
}

extension MobileStock {
    /// The library guide's copy for this stock, when one is available.
    var introduction: MobileFilmIntroduction? { MobileFilmGuide.introduction(for: self) }
}
