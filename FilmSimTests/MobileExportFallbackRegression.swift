// Foundation-only gate for the full-resolution export fallback:
// xcrun swiftc -D MOBILE_EXPORT_FALLBACK_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-export-fallback-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileExportFallback.swift' \
//   'FilmSimTests/MobileExportFallbackRegression.swift' \
//   -o /tmp/filmsim-export-fallback-check
// /tmp/filmsim-export-fallback-check
import Foundation
#if !MOBILE_EXPORT_FALLBACK_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct ExportFallbackFailure: Error, CustomStringConvertible {
    let description: String
}

private struct ExportFallbackTestError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private enum ExportFallbackCases {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ExportFallbackFailure(description: message) }
    }

    static func deadlineAndSize() throws {
        try require(MobileExportFallback.fullResolutionDeadline == 60,
                    "full-resolution deadline is not one minute")
        try require(MobileExportFallback.fallbackLongEdge == 4096,
                    "fallback long edge is not 4096")
        try require(MobileExportFallback.isFullResolution(nil), "nil long edge is not full resolution")
        try require(!MobileExportFallback.isFullResolution(4096), "4096 was treated as full resolution")
    }

    static func memoryFailures() throws {
        let messages = [
            "could not map a 53673984-byte plane: Cannot allocate memory (errno=12; active_file_backed_bytes=8547581952)",
            "out of GPU memory mapping 11648 bytes",
            "low-memory export requires disk-backed scratch storage",
            "could not reserve export scratch disk space: No space left on device",
        ]
        for message in messages {
            try require(MobileExportFallback.isMemoryAllocationFailure(message),
                        "memory failure not recognized: \(message)")
            try require(MobileExportFallback.shouldFallback(longEdge: nil, message: message),
                        "full-resolution memory failure did not fall back")
            try require(!MobileExportFallback.shouldFallback(longEdge: 4096, message: message),
                        "explicit 4096 export was retried as a full-resolution failure")
        }
        try require(!MobileExportFallback.isMemoryAllocationFailure("user cancelled"),
                    "unrelated error treated as an allocation failure")
    }

    static func timeoutFailures() throws {
        try require(MobileExportFallback.isTimeout(MobileExportFallback.timeoutMessage),
                    "timeout message not recognized")
        try require(MobileExportFallback.shouldFallback(longEdge: nil, message: MobileExportFallback.timeoutMessage),
                    "full-resolution timeout did not fall back")
        try require(!MobileExportFallback.shouldFallback(longEdge: 4096, message: MobileExportFallback.timeoutMessage),
                    "explicit 4096 timeout fell back again")
        try require(!MobileExportFallback.shouldFallback(longEdge: nil, message: "CancellationError"),
                    "user cancellation became a retry")
    }

    /// The 2026-12-05 incident's two Metal command-buffer errors must be
    /// classified as GPU failures, must never be retried automatically, and
    /// must produce descending manual retry targets for the export page.
    static func gpuCommandBufferFailures() throws {
        let incident = [
            "GPU command buffer failed: Execution of the command buffer was aborted due to an error during execution. Impacting Interactivity (0000000e:kIOGPUCommandBufferCallbackErrorImpactingInteractivity)",
            "GPU command buffer failed: Execution of the command buffer was aborted due to an error during execution. Insufficient Permission (to submit GPU work from background) (00000006:kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted)",
        ]
        for message in incident {
            try require(MobileExportFallback.isGPUCommandBufferFailure(message),
                        "GPU command-buffer failure not recognized: \(message)")
            try require(!MobileExportFallback.shouldFallback(longEdge: nil, message: message),
                        "a GPU command-buffer failure was retried automatically")
            try require(MobileExportFallback.userMessage(for: ExportFallbackTestError(message: message)) == nil,
                        "a GPU command-buffer failure was rewritten as a memory message")
        }
        try require(!MobileExportFallback.isGPUCommandBufferFailure(
            "could not map a 53673984-byte plane: Cannot allocate memory"),
            "an allocation failure was classified as a GPU command-buffer failure")
        try require(!MobileExportFallback.isGPUCommandBufferFailure("user cancelled"),
            "a cancellation was classified as a GPU command-buffer failure")
        try require(MobileExportFallback.manualRetryLongEdges(below: nil) == [4096, 2048, 1080],
                    "full-resolution retry targets are wrong")
        try require(MobileExportFallback.manualRetryLongEdges(below: 4096) == [2048, 1080],
                    "4096 retry targets are wrong")
        try require(MobileExportFallback.manualRetryLongEdges(below: 2048) == [1080],
                    "2048 retry targets are wrong")
        try require(MobileExportFallback.manualRetryLongEdges(below: 1080).isEmpty,
                    "1080 offered a retry target that is not smaller")
    }

    static func fallbackNameAndMessage() throws {
        let destination = URL(fileURLWithPath: "/tmp/exports/1_IMG_3185.jpg")
        let fallback = MobileExportFallback.fallbackName(for: destination)
        try require(fallback.lastPathComponent == "1_IMG_3185_4096.jpg",
                    "fallback file name was \(fallback.lastPathComponent)")
        try require(fallback.pathExtension == "jpg", "fallback lost its extension")
        let memory = MobileExportFallback.userMessage(for: ExportFallbackTestError(
            message: "could not map a 53673984-byte plane: Cannot allocate memory"))
        try require(memory?.contains("4096") == true, "memory error did not tell the user to use 4096")
        try require(MobileExportFallback.userMessage(for: ExportFallbackTestError(message: "other")) == nil,
                    "unrelated error produced a memory message")
    }

    static func run() throws {
        try deadlineAndSize()
        try memoryFailures()
        try timeoutFailures()
        try gpuCommandBufferFailures()
        try fallbackNameAndMessage()
        print("Export fallback PASS: sixty-second full-resolution deadline, memory/timeout retry at 4096, explicit-size and cancellation exclusions, GPU command-buffer failures kept manual")
    }
}

#if MOBILE_EXPORT_FALLBACK_REGRESSION
@main enum MobileExportFallbackRegression {
    static func main() {
        do {
            try ExportFallbackCases.run()
        } catch {
            print("Export fallback FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class MobileExportFallbackRegression: XCTestCase {
    func testDeadlineAndSize() throws { try ExportFallbackCases.deadlineAndSize() }
    func testMemoryFailures() throws { try ExportFallbackCases.memoryFailures() }
    func testTimeoutFailures() throws { try ExportFallbackCases.timeoutFailures() }
    func testGPUCommandBufferFailures() throws { try ExportFallbackCases.gpuCommandBufferFailures() }
    func testFallbackNameAndMessage() throws { try ExportFallbackCases.fallbackNameAndMessage() }
}
#endif
