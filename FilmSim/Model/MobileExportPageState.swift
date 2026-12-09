import Foundation

/// Presentation state for the full-screen export page. The session publishes
/// this state so every export entry point shows the same page; live progress
/// still comes from the renderer's `MobileExportProgress` events and the
/// batch's confirmed-save facts.
enum MobileExportPageState: Equatable {
    case exporting(isOriginal: Bool)
    /// The export stopped without failing and without being cancelled: a
    /// scene transition closed GPU admission, or the driver rejected a
    /// command buffer. The page keeps the photo, its edit and the requested
    /// options alive behind a resume/retry entry instead of dropping the user
    /// back to an alert with nothing to act on.
    case interrupted(MobileExportInterruption)
    case completed(MobileExportReport)
}

/// A stopped export that can be continued. `retryLongEdges` is empty when only
/// the same size makes sense (a background pause); otherwise the first entry
/// is the target the page offers as its primary retry.
struct MobileExportInterruption: Equatable {
    enum Cause: Equatable, Sendable {
        /// The app left the foreground; the GPU gate closed before the driver
        /// could reject a submission.
        case background
        /// A committed command buffer failed (IOGPU `Impacting Interactivity`
        /// or `BackgroundExecutionNotPermitted` in the incident).
        case gpuFailure
    }
    let cause: Cause
    /// User-facing explanation, composed by the session so the page renders
    /// one line rather than reassembling policy text.
    let detail: String
    let savedCount: Int
    let totalCount: Int
    let retryLongEdges: [Int]
}

/// A pixel size, kept as its own type because a tuple cannot take part in the
/// synthesized `Equatable` conformance the page state relies on.
struct MobileExportPixelSize: Equatable, Sendable {
    let width: Int
    let height: Int
}

/// Facts a finished export presents. Every value is already established by the
/// export batch: cancellation keeps a save that PhotoKit already confirmed, and
/// a rejected original container remains an exported file even without an album
/// receipt.
struct MobileExportReport: Equatable {
    let isOriginal: Bool
    let cancelled: Bool
    let savedCount: Int
    let fileCount: Int
    let totalCount: Int
    let status: String
    /// The pixel size of the last rendered file. Nil for an original copy
    /// (nothing was rendered) and for a batch that never produced one.
    let outputSize: MobileExportPixelSize?
    /// The lower long edge the user chose after a GPU failure, if this run was
    /// a manual retry. Nil for an ordinary export and for the automatic 4096
    /// fallback, which the status line already names.
    let retryLongEdge: Int?
    /// Whether any item used the automatic 4096 fallback. The page states the
    /// real output size for a single-photo result when it did.
    let fellBack: Bool
}
