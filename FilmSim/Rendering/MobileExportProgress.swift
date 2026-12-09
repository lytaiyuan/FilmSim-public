import Foundation

/// A phase's completed work, not an estimate of elapsed or remaining time.
enum MobileExportStage: String, Sendable, CaseIterable {
    case preparing, decoding, opening, developing, scanning, processing, encoding, writing, completed
}

struct MobileExportProgress: Sendable, Equatable {
    let stage: MobileExportStage
    /// Nil means this operation exposes no measurable work counter.
    let fraction: Double?
    let completedUnits: Int?
    let totalUnits: Int?
    /// Optional finer-grained label ("显影 · 颗粒"); nil keeps the stage name.
    let detail: String?

    init(stage: MobileExportStage, fraction: Double? = nil,
         completedUnits: Int? = nil, totalUnits: Int? = nil, detail: String? = nil) {
        self.stage = stage
        self.detail = detail
        if let completedUnits, let totalUnits, totalUnits > 0 {
            let done = min(totalUnits, max(0, completedUnits))
            self.completedUnits = done; self.totalUnits = totalUnits
            self.fraction = Double(done) / Double(totalUnits)
        } else {
            self.completedUnits = nil; self.totalUnits = nil
            self.fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        }
    }
}

/// Maps the engine's per-segment node progress onto one monotonic developing
/// fraction. Foundation-only so the batch gate can exercise it without Metal.
/// `preprocess.*` 0-0.05, `filming.*` 0.05-0.65, `printing.*` 0.65-1.0.
enum MobileDevelopProgress {
    struct Update: Equatable, Sendable {
        let fraction: Double
        let detail: String
    }
    static func update(stage: String, pct: Double) -> Update? {
        guard pct.isFinite else { return nil }
        let position = min(1, max(0, pct / 100))
        let start: Double, end: Double, prefix: String
        if stage.hasPrefix("preprocess.") {
            start = 0; end = 0.05; prefix = "准备"
        } else if stage.hasPrefix("filming.") {
            start = 0.05; end = 0.65; prefix = "显影"
        } else if stage.hasPrefix("printing.") {
            start = 0.65; end = 1.0; prefix = "印相"
        } else {
            return nil
        }
        return Update(fraction: start + (end - start) * position,
                      detail: prefix + " · " + human(stage))
    }
    /// The engine labels are stable node names; a short Chinese suffix keeps
    /// the page honest without translating the whole topology.
    private static func human(_ stage: String) -> String {
        let key = stage.split(separator: ".").dropFirst().joined(separator: ".")
        switch key {
        case "input_cast": return "输入"
        case "decode_input": return "解码"
        case "geometry": return "几何"
        case "crop_rescale": return "裁切"
        case "complete": return "完成"
        case "auto_exposure": return "自动曝光"
        case "expose.upsample": return "放大"
        case "expose.exposure": return "曝光"
        case "expose.boost": return "提亮"
        case "expose.headroom": return "高光余量"
        case "expose.lens_blur": return "镜头模糊"
        case "expose.overscan": return "片边"
        case "expose.halation": return "光晕"
        case "expose.log": return "对数编码"
        case "develop.curves": return "曲线"
        case "develop.dir_couplers": return "方向耦合"
        case "develop.grain": return "颗粒"
        case "develop.print_curves": return "印相曲线"
        case "expose.enlarger_spectral": return "放大光谱"
        case "expose.print_exposure": return "印相曝光"
        case "expose.contrast_mask_analysis": return "蒙版分析"
        case "expose.contrast_mask": return "蒙版"
        case "overscan.film_present": return "片边呈现"
        case "overscan.light": return "片边光"
        default: return key
        }
    }
}

/// Serializes snapshots without holding the lock while invoking client code.
/// The compatibility Double callback reaches 1 only after the file is committed;
/// clients showing phase progress should consume status, not treat it as time.
final class MobileExportProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let status: @Sendable (MobileExportProgress) -> Void
    private let legacy: @Sendable (Double) -> Void
    private var last: MobileExportProgress?
    private var lastLegacy: Double?
    private var finished = false

    init(status: @escaping @Sendable (MobileExportProgress) -> Void,
         legacy: @escaping @Sendable (Double) -> Void) {
        self.status = status; self.legacy = legacy
    }
    func begin(_ stage: MobileExportStage, detail: String? = nil) {
        emit(.init(stage: stage, detail: detail))
    }
    func rows(_ stage: MobileExportStage, completed: Int, total: Int, detail: String? = nil) {
        emit(.init(stage: stage, completedUnits: completed, totalUnits: total, detail: detail))
    }
    /// A stage whose measurable counter is a fraction rather than units. The
    /// engine's node callback uses this for the developing segment.
    func fraction(_ stage: MobileExportStage, _ fraction: Double, detail: String? = nil) {
        emit(.init(stage: stage, fraction: fraction, detail: detail))
    }
    func complete() { emit(.init(stage: .completed, fraction: 1)) }

    private func emit(_ event: MobileExportProgress) {
        lock.lock()
        guard !finished, event != last else { lock.unlock(); return }
        if let last, last.stage == event.stage,
           let old = last.fraction, let next = event.fraction, next < old {
            lock.unlock(); return
        }
        last = event
        if event.stage == .completed { finished = true }
        let compatible: Double
        if event.stage == .completed { compatible = 1 }
        else if event.stage == .encoding, let fraction = event.fraction { compatible = min(0.99, fraction) }
        else { compatible = lastLegacy ?? 0 }
        let updateLegacy = lastLegacy != compatible
        lastLegacy = compatible
        lock.unlock()
        status(event)
        if updateLegacy { legacy(compatible) }
    }
}
