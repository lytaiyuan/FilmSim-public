// Foundation-only gate for the export-duration policy:
// xcrun swiftc -D MOBILE_EXPORT_ESTIMATE_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-export-estimate-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileExportEstimate.swift' \
//   'FilmSimTests/MobileExportEstimateRegression.swift' \
//   -o /tmp/filmsim-export-estimate-check
// /tmp/filmsim-export-estimate-check
import Foundation
#if !MOBILE_EXPORT_ESTIMATE_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct ExportEstimateFailure: Error, CustomStringConvertible {
    let description: String
}

private enum ExportEstimateCases {
    static let compactMemory: UInt64 = 4_000_000_000
    static let balancedMemory: UInt64 = 6_000_000_000
    static let performanceMemory: UInt64 = 12_000_000_000
    static let pixels48 = 8064 * 6048
    static let edge48 = 8064
    static let pixels60 = 9504 * 6336
    static let edge60 = 9504
    static let pixels102 = 11648 * 8736
    static let edge102 = 11648
    static let pixels12 = 4032 * 3024
    static let edge12 = 4032

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ExportEstimateFailure(description: message) }
    }

    static func compactFullResolutionMustBeLowered() throws {
        let estimate = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 1, physicalMemory: compactMemory)
        try require(estimate.isKnown, "4GB 48MP estimate was unknown")
        try require(estimate.exceedsMinute, "4GB 48MP full resolution should exceed one minute")
        try require(estimate.seconds ?? 0 > 60, "4GB 48MP full seconds were not over a minute")
        try require(estimate.recommendedLongEdge == 4096,
                    "4GB 48MP full should recommend 4096, got \(String(describing: estimate.recommendedLongEdge))")
        try require((estimate.recommendedSeconds ?? .infinity) <= MobileExportDurationPolicy.minuteThreshold,
                    "4GB 48MP recommended size still exceeded one minute")
        try require(estimate.outputLongEdge == edge48 && estimate.outputPixels == pixels48,
                    "full-resolution estimate did not cover the full source")
        try require(MobileExportDurationPolicy.durationText(estimate.seconds ?? 0).contains("分"),
                    "long full estimate was not formatted as minutes")
    }

    static func compactSixtyMegapixelMustBeLowered() throws {
        let estimate = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels60, sourceLongEdge: edge60, longEdge: nil,
            count: 1, physicalMemory: compactMemory)
        try require(estimate.exceedsMinute, "4GB 60MP full should exceed one minute")
        try require(estimate.recommendedLongEdge == 4096, "4GB 60MP full should recommend 4096")
        try require((estimate.recommendedSeconds ?? .infinity) < 60,
                    "4GB 60MP 4096 recommendation should be under a minute")
    }

    static func compact4096IsFast() throws {
        let estimate = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: 4096,
            count: 1, physicalMemory: compactMemory)
        try require(estimate.isKnown, "4GB 4096 estimate was unknown")
        try require(!estimate.exceedsMinute, "4GB 4096 should stay under one minute")
        try require(estimate.outputLongEdge == 4096, "4GB 4096 output edge was \(estimate.outputLongEdge)")
        try require(estimate.outputPixels > 12_000_000 && estimate.outputPixels < 13_000_000,
                    "4GB 4096 output pixels were \(estimate.outputPixels)")
        try require(estimate.recommendedLongEdge == nil,
                    "an already-short selection should not recommend another size")
    }

    static func performanceFullResolutionStaysDefault() throws {
        for (pixels, edge) in [(pixels48, edge48), (pixels12, edge12), (pixels102, edge102)] {
            let estimate = MobileExportDurationPolicy.estimate(
                maxPixelCount: pixels, sourceLongEdge: edge, longEdge: nil,
                count: 1, physicalMemory: performanceMemory)
            try require(estimate.isKnown, "12GB \(edge) estimate was unknown")
            try require(!estimate.exceedsMinute,
                        "12GB \(edge) full resolution should stay under one minute with the Release fast path")
            try require(estimate.recommendedLongEdge == nil,
                        "12GB \(edge) full resolution should keep the full default")
            if pixels == pixels48 {
                try require((estimate.seconds ?? 0) >= 12 && (estimate.seconds ?? 0) <= 17,
                            "12GB 48MP full should be about 14 s, got \(String(describing: estimate.seconds))")
                try require(MobileExportDurationPolicy.durationText(estimate.seconds ?? 0) == "14 秒",
                            "12GB 48MP full should read about 14 seconds")
            }
            if pixels == pixels102 {
                try require((estimate.seconds ?? 0) >= 40 && (estimate.seconds ?? 0) <= 48,
                            "12GB 102MP full should be about 44 s, got \(String(describing: estimate.seconds))")
            }
        }
    }

    static func performance102FullStaysDefault() throws {
        let estimate = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels102, sourceLongEdge: edge102, longEdge: nil,
            count: 1, physicalMemory: performanceMemory)
        try require(estimate.isKnown, "12GB 102MP estimate was unknown")
        try require(!estimate.exceedsMinute, "12GB 102MP full should be under one minute")
        try require(estimate.recommendedLongEdge == nil,
                    "12GB 102MP full should not be lowered")
        try require((estimate.seconds ?? 0) >= 40 && (estimate.seconds ?? 0) <= 48,
                    "12GB 102MP full seconds were \(String(describing: estimate.seconds))")
        try require(MobileExportDurationPolicy.durationText(estimate.seconds ?? 0) == "44 秒",
                    "12GB 102MP full should read about 44 seconds")
    }

    static func smallPhotoKeepsFullResolution() throws {
        let estimate = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels12, sourceLongEdge: edge12, longEdge: nil,
            count: 1, physicalMemory: compactMemory)
        try require(!estimate.exceedsMinute, "4GB 12MP full resolution should stay under one minute")
        try require(estimate.recommendedLongEdge == nil, "4GB 12MP should keep the full default")
    }

    static func batchUsesTotalDuration() throws {
        let single = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 1, physicalMemory: compactMemory)
        let pair = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 2, physicalMemory: compactMemory)
        try require(pair.seconds ?? 0 > single.seconds ?? 0, "two-photo estimate did not add duration")
        try require(abs((pair.perPhotoSeconds ?? 0) - (single.seconds ?? 0)) < 1e-9,
                    "per-photo estimate changed with count")
        try require(pair.exceedsMinute, "4GB 48MP full should exceed the per-photo deadline")
        try require((pair.perPhotoSeconds ?? 0) > MobileExportDurationPolicy.minuteThreshold,
                    "4GB 48MP full per-photo estimate should be over a minute")
        try require(pair.recommendedLongEdge == 4096,
                    "two 48MP full photos should recommend 4096, got \(String(describing: pair.recommendedLongEdge))")
        try require((pair.recommendedSeconds ?? .infinity) < 60,
                    "two-photo 4096 recommendation should be under a minute")
        let pair4096 = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: 4096,
            count: 2, physicalMemory: compactMemory)
        try require(!pair4096.exceedsMinute,
                    "two 48MP 4096 exports should stay under one minute")
    }

    /// The one-minute deadline is per photo. A performance-tier batch whose
    /// total is over a minute must keep full resolution when each photo fits.
    static func performanceBatchKeepsFullResolution() throws {
        let single = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 1, physicalMemory: performanceMemory)
        let batch = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 10, physicalMemory: performanceMemory)
        try require((batch.seconds ?? 0) > MobileExportDurationPolicy.minuteThreshold,
                    "ten 48MP full photos should total over a minute")
        try require(!batch.exceedsMinute,
                    "ten 48MP full photos should not trip the per-photo deadline")
        try require(batch.recommendedLongEdge == nil,
                    "ten 48MP full photos should keep full resolution")
        try require(abs((batch.perPhotoSeconds ?? 0) - (single.perPhotoSeconds ?? 0)) < 1e-9,
                    "per-photo estimate changed with batch count")

        // A compact device still lowers because one photo alone is over 60 s.
        let compactPair = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 2, physicalMemory: compactMemory)
        try require(compactPair.exceedsMinute,
                    "two 48MP full photos on a 4GB device should overflow the per-photo deadline")
        try require(compactPair.recommendedLongEdge == 4096,
                    "4GB 48MP full should still recommend 4096")
    }

    static func unknownDimensionsAreExplicit() throws {
        for (pixels, edge) in [(nil, edge48), (pixels48, nil), (0, edge48), (pixels48, 0)] as [(Int?, Int?)] {
            let estimate = MobileExportDurationPolicy.estimate(
                maxPixelCount: pixels, sourceLongEdge: edge, longEdge: nil,
                count: 1, physicalMemory: compactMemory)
            try require(!estimate.isKnown && estimate.seconds == nil,
                        "unknown dimensions produced a known estimate")
            try require(!estimate.exceedsMinute && estimate.recommendedLongEdge == nil,
                        "unknown dimensions produced a warning/default")
        }
    }

    static func deviceTiersAndFormatFactor() throws {
        try require(MobileExportDurationPolicy.tier(physicalMemory: compactMemory) == .compact,
                    "4GB was not compact")
        try require(MobileExportDurationPolicy.tier(physicalMemory: balancedMemory) == .balanced,
                    "6GB was not balanced")
        try require(MobileExportDurationPolicy.tier(physicalMemory: performanceMemory) == .performance,
                    "12GB was not performance")
        try require(MobileExportDurationPolicy.tier(physicalMemory: performanceMemory,
                                                   availableMemory: 1_000_000_000) == .compact,
                    "low available memory did not fall back to compact")
        let plain = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 1, physicalMemory: compactMemory, formatFactor: 1)
        let tiff = MobileExportDurationPolicy.estimate(
            maxPixelCount: pixels48, sourceLongEdge: edge48, longEdge: nil,
            count: 1, physicalMemory: compactMemory, formatFactor: 1.12)
        try require((tiff.seconds ?? 0) > (plain.seconds ?? 0), "format factor did not raise the estimate")
    }

    static func durationTextIsHumanReadable() throws {
        try require(MobileExportDurationPolicy.durationText(0) == "0 秒", "zero duration text")
        try require(MobileExportDurationPolicy.durationText(36.4) == "36 秒", "seconds duration text")
        try require(MobileExportDurationPolicy.durationText(60) == "1 分钟", "exact minute duration text")
        try require(MobileExportDurationPolicy.durationText(61) == "1 分 1 秒", "minute plus seconds text")
        try require(MobileExportDurationPolicy.durationText(160.3) == "2 分 40 秒", "long duration text")
    }

    static func thresholdAndCandidatesAreStable() throws {
        try require(MobileExportDurationPolicy.minuteThreshold == 60, "minute threshold changed")
        try require(MobileExportDurationPolicy.candidateLongEdges == [4096, 2048, 1080],
                    "size candidates changed")
    }

    static func run() throws {
        try compactFullResolutionMustBeLowered()
        try compactSixtyMegapixelMustBeLowered()
        try compact4096IsFast()
        try performanceFullResolutionStaysDefault()
        try performance102FullStaysDefault()
        try smallPhotoKeepsFullResolution()
        try batchUsesTotalDuration()
        try performanceBatchKeepsFullResolution()
        try unknownDimensionsAreExplicit()
        try deviceTiersAndFormatFactor()
        try durationTextIsHumanReadable()
        try thresholdAndCandidatesAreStable()
    }
}

#if MOBILE_EXPORT_ESTIMATE_REGRESSION
@main enum MobileExportEstimateRegression {
    static func main() {
        do {
            try ExportEstimateCases.run()
            print("Export estimate PASS: compact 48/60MP defaults, performance 48/102MP, 4096, per-photo batch deadline, unknown sizes and tiers")
        } catch {
            print("Export estimate FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class MobileExportEstimateRegression: XCTestCase {
    func testCompactDefaults() throws {
        try ExportEstimateCases.compactFullResolutionMustBeLowered()
        try ExportEstimateCases.compactSixtyMegapixelMustBeLowered()
        try ExportEstimateCases.compact4096IsFast()
    }
    func testPerformanceDefaults() throws {
        try ExportEstimateCases.performanceFullResolutionStaysDefault()
        try ExportEstimateCases.performance102FullStaysDefault()
    }
    func testSmallBatchUnknownAndText() throws {
        try ExportEstimateCases.smallPhotoKeepsFullResolution()
        try ExportEstimateCases.batchUsesTotalDuration()
        try ExportEstimateCases.performanceBatchKeepsFullResolution()
        try ExportEstimateCases.unknownDimensionsAreExplicit()
        try ExportEstimateCases.deviceTiersAndFormatFactor()
        try ExportEstimateCases.durationTextIsHumanReadable()
        try ExportEstimateCases.thresholdAndCandidatesAreStable()
    }
}
#endif
