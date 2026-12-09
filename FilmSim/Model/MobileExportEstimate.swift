import Foundation

/// Device memory class for the export-duration estimate. These are the only
/// tier definitions; retune them here after physical-device measurements.
enum MobileExportDeviceTier: String, Sendable, Equatable {
    case compact
    case balanced
    case performance
}

/// An approximate export duration for the current selection.
///
/// The estimate is deliberately coarse: it decides whether the default size
/// should be lowered and tells the user what to expect. It is not a promise,
/// and it never changes the renderer or the file. `seconds` is the whole batch;
/// `perPhotoSeconds` is one photo at the selected size. The one-minute product
/// deadline is per photo: `exceedsMinute` describes a single export, never the
/// sum of a batch.
struct MobileExportEstimate: Sendable, Equatable {
    enum Confidence: Sendable, Equatable { case known, unknown }

    let confidence: Confidence
    let seconds: TimeInterval?
    let perPhotoSeconds: TimeInterval?
    let outputPixels: Int
    let outputLongEdge: Int
    let exceedsMinute: Bool
    let recommendedLongEdge: Int?
    let recommendedSeconds: TimeInterval?
    let tier: MobileExportDeviceTier

    var isKnown: Bool { confidence == .known }
}

/// Foundation-only duration policy for `ExportOptionsSheet` and tests.
///
/// The baseline measurements this is calibrated from (Release, JPEG):
/// iPhone 12 (4 GB, slab=512): 48 MP full ~96 s, 60 MP full slower (still over
/// a minute), 4096 px ~14 s.
/// iPhone 18 Pro Max (12 GB, slab=512): 48 MP full ~14 s, 102 MP full ~44 s,
/// 4096 px a few seconds.
/// The engine dominates; format/quality only add a small factor. Replace the
/// constants after the export fast path is measured, and keep them here.
enum MobileExportDurationPolicy {
    static let minuteThreshold: TimeInterval = 60
    static let candidateLongEdges = [4096, 2048, 1080]

    // Seconds per output megapixel, by device tier. The performance tier is
    // piecewise: the 512-row slab on a 100 MP full frame costs more per pixel
    // than the 128-row slab on a 48 MP frame (measured 44 s vs 13.8 s), so a
    // large-frame surcharge starts at 70 MP and applies only to full resolution.
    static let compactSecondsPerMegapixel = 2.0
    static let compactReducedSecondsPerMegapixel = 1.1
    static let balancedSecondsPerMegapixel = 1.6
    static let performanceSecondsPerMegapixel = 0.295
    static let performanceLargeFrameStartMP = 70.0
    static let performanceLargeFrameSurchargePerMP = 0.44

    // Keep pathological batches from producing absurd labels.
    static let maximumSeconds: TimeInterval = 12 * 60 * 60

    static func tier(physicalMemory: UInt64, availableMemory: UInt64? = nil) -> MobileExportDeviceTier {
        // A machine low on free memory behaves like a compact device even when
        // its physical RAM is larger.
        if let availableMemory, availableMemory < 1_500_000_000 { return .compact }
        if physicalMemory >= 7_000_000_000 { return .performance }
        if physicalMemory >= 5_500_000_000 { return .balanced }
        return .compact
    }

    static func secondsPerMegapixel(for tier: MobileExportDeviceTier) -> Double {
        switch tier {
        case .compact: compactSecondsPerMegapixel
        case .balanced: balancedSecondsPerMegapixel
        case .performance: performanceSecondsPerMegapixel
        }
    }

    /// `longEdge == nil` means the full source resolution. `formatFactor` is a
    /// small multiplier for encoder overhead (JPEG 1.0, HEIF/PNG/TIFF above 1).
    static func estimate(maxPixelCount: Int?, sourceLongEdge: Int?, longEdge: Int?,
                         count: Int = 1, physicalMemory: UInt64,
                         availableMemory: UInt64? = nil,
                         formatFactor: Double = 1) -> MobileExportEstimate {
        let tier = tier(physicalMemory: physicalMemory, availableMemory: availableMemory)
        guard let maxPixelCount, maxPixelCount > 0,
              let sourceLongEdge, sourceLongEdge > 0 else {
            return MobileExportEstimate(confidence: .unknown, seconds: nil, perPhotoSeconds: nil,
                                        outputPixels: 0, outputLongEdge: 0, exceedsMinute: false,
                                        recommendedLongEdge: nil, recommendedSeconds: nil, tier: tier)
        }
        let count = max(1, count)
        let requested = max(1, longEdge ?? sourceLongEdge)
        let outputLongEdge = min(sourceLongEdge, requested)
        let scale = Double(outputLongEdge) / Double(sourceLongEdge)
        let outputPixels = max(1, Int((Double(maxPixelCount) * scale * scale).rounded()))
        let fullResolution = requested >= sourceLongEdge
        let factor = min(2, max(1, formatFactor.isFinite ? formatFactor : 1))

        let perPhoto = durationSeconds(outputPixels: outputPixels, sourcePixels: maxPixelCount,
                                       fullResolution: fullResolution, tier: tier, formatFactor: factor)
        let seconds = min(maximumSeconds, perPhoto * Double(count))
        // The export deadline is enforced per photo by MobileExportFallback, so
        // a batch that totals over a minute must not remove full resolution
        // when each photo finishes inside the deadline.
        let exceedsMinute = perPhoto > minuteThreshold

        var recommendedLongEdge: Int?
        var recommendedSeconds: TimeInterval?
        if exceedsMinute {
            for candidate in candidateLongEdges where candidate < sourceLongEdge {
                let candidateOutput = min(sourceLongEdge, candidate)
                let candidateScale = Double(candidateOutput) / Double(sourceLongEdge)
                let candidatePixels = max(1, Int((Double(maxPixelCount) * candidateScale * candidateScale).rounded()))
                let candidatePerPhoto = durationSeconds(outputPixels: candidatePixels,
                                                        sourcePixels: maxPixelCount,
                                                        fullResolution: false, tier: tier,
                                                        formatFactor: factor)
                let candidateTotal = min(maximumSeconds, candidatePerPhoto * Double(count))
                if candidatePerPhoto <= minuteThreshold {
                    recommendedLongEdge = candidate
                    recommendedSeconds = candidateTotal
                    break
                }
                // Remember the smallest candidate as a last resort below.
                recommendedLongEdge = candidate
                recommendedSeconds = candidateTotal
            }
        }

        return MobileExportEstimate(
            confidence: .known,
            seconds: seconds,
            perPhotoSeconds: perPhoto,
            outputPixels: outputPixels,
            outputLongEdge: outputLongEdge,
            exceedsMinute: exceedsMinute,
            recommendedLongEdge: recommendedLongEdge,
            recommendedSeconds: recommendedSeconds,
            tier: tier
        )
    }

    private static func durationSeconds(outputPixels: Int, sourcePixels: Int, fullResolution: Bool,
                                        tier: MobileExportDeviceTier,
                                        formatFactor: Double) -> TimeInterval {
        let outputMP = Double(outputPixels) / 1_000_000
        let sourceMP = Double(sourcePixels) / 1_000_000
        let perMP: Double
        if tier == .compact {
            perMP = fullResolution ? compactSecondsPerMegapixel : compactReducedSecondsPerMegapixel
        } else {
            perMP = secondsPerMegapixel(for: tier)
        }
        var value = outputMP * perMP
        // The 512-row slab makes a 100 MP full frame cost more per pixel than
        // a 48 MP frame; reduced sizes do not pay this full-frame surcharge.
        if fullResolution, tier == .performance {
            value += max(0, sourceMP - performanceLargeFrameStartMP) * performanceLargeFrameSurchargePerMP
        }
        return min(maximumSeconds, max(0, value * formatFactor))
    }

    /// Human duration for the estimate and warning copy. Rounds to the nearest
    /// second; a sub-second estimate still reads "0 秒" rather than claiming a
    /// precision the policy does not have.
    static func durationText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 秒" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        let minutes = total / 60
        let remainder = total % 60
        return remainder == 0 ? "\(minutes) 分钟" : "\(minutes) 分 \(remainder) 秒"
    }
}
