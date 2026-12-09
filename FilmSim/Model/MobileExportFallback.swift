import Foundation

/// Product rule for a full-resolution export that either exceeds the one-minute
/// deadline or fails because a file-backed engine plane cannot be mapped.
///
/// The one-minute deadline is on by default; the Settings export toggle
/// (`MobileExportPreferences.limitsFullResolutionDuration`) lets the user turn
/// it off and accept a longer full-resolution render. The memory-failure retry
/// below stays active either way: a file-backed plane that cannot be mapped is
/// not a duration choice. When the deadline does fire, the renderer is
/// cancelled, its engine is rebuilt to release the mappings, and the same photo
/// is retried at 4096 px; that path is seconds, not minutes, and it never
/// silently reports the full resolution as delivered.
enum MobileExportFallback {
    /// No **single full-resolution export** is allowed to run longer than this.
    /// The sheet hides full resolution only when one photo's estimate is already
    /// over the limit; a multi-photo batch may total longer. This deadline also
    /// covers an export that started under the estimate and then slowed down.
    static let fullResolutionDeadline: TimeInterval = 60
    static let fallbackLongEdge = 4096
    static let timeoutMessage = "全幅导出超过 1 分钟，已停止并改用 4096 长边重试。"
    static let memoryMessage = "全幅导出内存不足，已停止并改用 4096 长边重试。"

    static func isFullResolution(_ longEdge: Int?) -> Bool { longEdge == nil }

    /// Engine messages that mean the mapped export scratch could not be
    /// allocated. These are the `metal_gpu.cpp` file-backed plane failures.
    static func isMemoryAllocationFailure(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("could not map a")
            || text.contains("cannot allocate memory")
            || text.contains("out of gpu memory mapping")
            || text.contains("low-memory export requires disk-backed scratch")
            || text.contains("could not reserve export scratch disk space")
    }

    static func isTimeout(_ message: String) -> Bool {
        message == timeoutMessage || message.contains("全幅导出超过 1 分钟")
    }

    /// The two Metal command-buffer conditions the 2026-12-05 incident
    /// captured. The driver reports one as its IOGPU callback number and both
    /// arrive as a `localizedDescription` without a structured code, so the
    /// classification is textual. It is deliberately separate from
    /// `shouldFallback`: neither condition may be retried *automatically* —
    /// the user chooses a lower target after seeing what happened.
    static func isGPUCommandBufferFailure(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("gpu command buffer failed")
            || text.contains("impacting interactivity")
            || text.contains("backgroundexecutionnotpermitted")
            || text.contains("kiogpucommandbuffercallbackerror")
    }

    /// The sizes the export sheet offers, descending. Used for a manual retry
    /// after a GPU failure, not for an automatic downgrade.
    static let sizeSteps = [4096, 2048, 1080]

    /// Targets strictly below the size that just failed, largest first. A
    /// full-resolution attempt gets every step; an explicit size only gets the
    /// steps below it, so a retry can never raise the workload that failed.
    static func manualRetryLongEdges(below longEdge: Int?) -> [Int] {
        let limit = longEdge ?? Int.max
        return sizeSteps.filter { $0 < limit }
    }

    /// Only a full-resolution render is retried; the user's explicit low-size
    /// selection keeps its own error surface, and a user cancellation is never
    /// turned into an export.
    static func shouldFallback(longEdge: Int?, message: String) -> Bool {
        guard isFullResolution(longEdge) else { return false }
        return isTimeout(message) || isMemoryAllocationFailure(message)
    }

    static func fallbackName(for destination: URL) -> URL {
        let stem = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension
        return destination.deletingLastPathComponent()
            .appendingPathComponent("\(stem)_\(fallbackLongEdge).\(ext)")
    }

    static func userMessage(for error: Error) -> String? {
        let message = error.localizedDescription
        if isMemoryAllocationFailure(message) {
            return "全幅导出内存不足，已停止。请改用 4096 或更小的长边导出。"
        }
        return nil
    }
}
