import Foundation

/// A serial batch's facts, independent of rendering, PhotoKit and UI delivery.
/// Confine mutations to the batch owner (the session's MainActor). A renderer's
/// fraction describes its current stage; only a confirmed album save completes
/// a photo. Neither fraction is an estimate of elapsed or remaining time.
struct MobileExportBatchState: Sendable {
    let runID: UUID
    let totalCount: Int
    private(set) var cancelRequested = false

    private enum ItemState: Sendable { case processing, saving, saved, failed }
    private struct Item: Sendable {
        let index: Int
        let id: UUID
        var stage: Int?
        var fraction: Double?
        var state: ItemState = .processing
    }
    private var current: Item?
    private var savedIDs: Set<UUID> = []
    private var failedIDs: Set<UUID> = []
    /// Last monotonic whole-batch render fraction. It is advanced only when the
    /// current item's stage/fraction moves forward and is frozen on failure or
    /// cancellation, so a terminal page never rewinds the bar it just showed.
    private var lastOverallRenderFraction: Double = 0

    init(totalCount: Int, runID: UUID = UUID()) {
        precondition(totalCount >= 0, "A batch cannot contain a negative photo count")
        self.totalCount = totalCount
        self.runID = runID
    }

    var currentItemID: UUID? { current?.id }
    var currentIndex: Int? { current?.index }
    var currentStage: Int? { current?.stage }
    var phaseFraction: Double? { current?.fraction }
    var savedCount: Int { savedIDs.count }
    var failedCount: Int { failedIDs.count }
    var isSaving: Bool { current?.state == .saving }
    var hasFailed: Bool { !failedIDs.isEmpty }
    /// True while this batch can be picked up again. A scene pause leaves the
    /// current item processing, or already saved with later items pending when
    /// the pause landed between the album save and the next item; both resume
    /// from `savedCount`. Nothing cancelled and nothing failed, so a resume
    /// entry can never continue a batch that already settled. An in-flight
    /// album transaction is excluded: its result must be recorded first, and
    /// the session only offers a resume after that.
    var canResume: Bool {
        guard !cancelRequested, !hasFailed, !isComplete else { return false }
        switch current?.state {
        case nil, .processing, .saved: return true
        default: return false
        }
    }
    var isComplete: Bool { savedCount == totalCount }
    var overallFraction: Double {
        totalCount == 0 ? 1 : Double(savedCount) / Double(totalCount)
    }

    /// Monotonic overall render progress across this serial batch. Renderer
    /// stages occupy contiguous bands (see `renderBand`); a stage with no
    /// measurable fraction stops at its band start, and album saving counts as
    /// the current item's render endpoint. The page keeps the visible bar below
    /// 100 % until the completed state, and the fraction never falls when a
    /// photo or stage advances.
    var overallRenderFraction: Double {
        guard totalCount > 0 else { return 1 }
        return min(1, max(0, lastOverallRenderFraction))
    }

    /// Renderer stage orders are `MobileSession`'s private mapping:
    /// preparing 10, decoding 20, opening 30, developing 40, scanning 50,
    /// processing 55, encoding 60, writing 70, completed 80. The bands are
    /// contiguous so a stage boundary starts exactly where the previous one
    /// ended; a jump between stages can therefore only move forward.
    private static func renderBand(for stage: Int?) -> (start: Double, end: Double) {
        switch stage ?? 10 {
        case ..<20: return (0.00, 0.01)   // preparing
        case ..<30: return (0.01, 0.06)   // decoding
        case ..<40: return (0.06, 0.07)   // opening
        case ..<50: return (0.07, 0.92)   // developing
        case ..<55: return (0.92, 0.96)   // scanning
        case ..<60: return (0.96, 0.97)   // processing
        case ..<70: return (0.97, 0.99)   // encoding
        case ..<80: return (0.99, 1.00)   // writing
        default:    return (1.00, 1.00)   // completed
        }
    }

    private func renderOverall(for item: Item) -> Double {
        guard totalCount > 0 else { return 1 }
        let finished = Double(savedIDs.count) / Double(totalCount)
        let band = Self.renderBand(for: item.stage)
        let fraction = min(1, max(0, item.fraction ?? 0))
        let current = band.start + (band.end - band.start) * fraction
        return min(1, finished + current / Double(totalCount))
    }

    /// A serial batch advances only after the preceding photo was saved.
    /// The frozen count and index also reject accidental skipped/repeated work.
    @discardableResult
    mutating func beginItem(index: Int, id: UUID) -> Bool {
        guard !cancelRequested, !hasFailed, !isComplete,
              index >= 0, index < totalCount, index == savedCount,
              !savedIDs.contains(id), !failedIDs.contains(id),
              current == nil || current?.state == .saved else { return false }
        current = Item(index: index, id: id)
        lastOverallRenderFraction = Double(savedIDs.count) / Double(totalCount)
        return true
    }

    /// A full-resolution attempt that fails or exceeds its deadline is retried
    /// at a lower size for the same photo. The retry starts at a lower stage,
    /// so its events were rejected by the normal monotonic stage rule; reset the
    /// stage/fraction while keeping the frozen batch fraction so the visible bar
    /// never rewinds.
    @discardableResult
    mutating func restartCurrentItem(itemID: UUID) -> Bool {
        guard !cancelRequested, var item = current, item.id == itemID,
              item.state == .processing else { return false }
        item.stage = nil
        item.fraction = nil
        current = item
        return true
    }

    /// Reject stale runs/items/stages and invalid measurements. Same-stage
    /// progress is monotonic; an unknown sample cannot erase a known one.
    /// A new stage may honestly be indeterminate (fraction == nil).
    @discardableResult
    mutating func accept(runID: UUID, itemID: UUID, stage: Int, fraction: Double?) -> Bool {
        guard self.runID == runID, !cancelRequested,
              var item = current, item.id == itemID, item.state == .processing,
              stage >= 0, stage >= (item.stage ?? 0) else { return false }
        if let fraction, !fraction.isFinite || !(0...1).contains(fraction) { return false }
        if item.stage != stage {
            item.stage = stage
            item.fraction = fraction
        } else if let fraction {
            item.fraction = max(item.fraction ?? 0, fraction)
        }
        current = item
        lastOverallRenderFraction = max(lastOverallRenderFraction, renderOverall(for: item))
        return true
    }

    /// Call immediately before submitting the album transaction. A cancellation
    /// already requested must not submit a new save. PhotoKit has no measured
    /// stage fraction, so the saving stage is always indeterminate.
    @discardableResult
    mutating func beginSaving(itemID: UUID, stage: Int = 100) -> Bool {
        guard !cancelRequested, var item = current,
              item.id == itemID, item.state == .processing,
              stage >= 0, stage >= (item.stage ?? 0) else { return false }
        item.stage = stage
        item.fraction = nil
        item.state = .saving
        current = item
        // The developed file is complete; only the unmeasurable album handoff
        // remains, so the item is at its render endpoint (not the batch's).
        lastOverallRenderFraction = max(lastOverallRenderFraction,
                                        (Double(savedIDs.count) + 1) / Double(totalCount))
        return true
    }

    /// Returns an item whose album transaction never reached its commit
    /// boundary to `.processing`, so a paused batch can try it again. The
    /// saver checks cancellation *before* submitting to PhotoKit and never
    /// after it, so a cancellation observed while saving means nothing was
    /// added to the album. Only an explicit pause reaches this: a user
    /// cancellation keeps the batch cancelled and is never resumed, and a
    /// confirmed result stays `.saved`.
    @discardableResult
    mutating func retreatSaving(itemID: UUID) -> Bool {
        guard !cancelRequested, !hasFailed, var item = current, item.id == itemID,
              item.state == .saving else { return false }
        item.state = .processing
        item.stage = nil
        item.fraction = nil
        current = item
        return true
    }

    /// Record the actual transaction result before checking cancellation again:
    /// a save already in flight can succeed after the user presses Cancel.
    /// Repeated completion delivery is a no-op and cannot double-count a photo.
    @discardableResult
    mutating func markSaved(id: UUID) -> Bool {
        guard var item = current, item.id == id, item.state == .saving,
              !savedIDs.contains(id), !failedIDs.contains(id) else { return false }
        savedIDs.insert(id)
        item.state = .saved
        item.fraction = nil
        current = item
        // The same endpoint as `beginSaving`; the next item starts from here.
        lastOverallRenderFraction = max(lastOverallRenderFraction,
                                        Double(savedIDs.count) / Double(totalCount))
        return true
    }

    /// A failed serial batch stops; completed saves remain recorded. Also accepts
    /// a failed in-flight album result while cancellation is being settled.
    @discardableResult
    mutating func markFailed(id: UUID) -> Bool {
        guard var item = current, item.id == id,
              item.state == .processing || item.state == .saving,
              !savedIDs.contains(id), !failedIDs.contains(id) else { return false }
        failedIDs.insert(id)
        item.state = .failed
        item.fraction = nil
        current = item
        return true
    }

    mutating func requestCancel() { cancelRequested = true }
}
