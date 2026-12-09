import Foundation

/// A live preview histogram for the camera guides. The samples come from the
/// processed viewfinder frames, so this describes what the camera preview
/// currently shows (including exposure and white balance), not the developed
/// film. Four channels of 64 bins are enough for the small overlay and keep
/// the per-frame payload tiny.
struct MobileCameraLiveHistogram: Sendable, Equatable {
    static let binCount = 64
    static let channelCount = 4
    static let binTotal = binCount * channelCount

    let bins: [UInt32]
    let sampleCount: Int

    init?(bins: [UInt32], sampleCount: Int) {
        guard bins.count == Self.binTotal, sampleCount > 0,
              bins.contains(where: { $0 > 0 }) else { return nil }
        self.bins = bins
        self.sampleCount = sampleCount
    }

    var red: ArraySlice<UInt32> { bins[0..<Self.binCount] }
    var green: ArraySlice<UInt32> { bins[Self.binCount..<(2 * Self.binCount)] }
    var blue: ArraySlice<UInt32> { bins[(2 * Self.binCount)..<(3 * Self.binCount)] }
    var luma: ArraySlice<UInt32> { bins[(3 * Self.binCount)..<Self.binTotal] }

    /// The tallest channel fixes the drawing scale, so a saturated channel does
    /// not flatten the others.
    var maximumBin: UInt32 {
        bins.max() ?? 0
    }
}

enum MobileCameraHistogramSampler {
    /// Samples a sparse but uniform grid from an 8-bit BGRA preview buffer.
    /// The delegate never copies the pixel buffer; it reads only a few thousand
    /// bytes per accepted frame, which keeps the live histogram inexpensive.
    ///
    /// `cropFraction` is the visible fraction of the frame after the camera's
    /// non-destructive framing crop (1 / framingZoomFactor). The sample grid is
    /// centred so the histogram follows what the viewfinder actually shows.
    static func histogram(baseAddress: UnsafePointer<UInt8>, rowBytes: Int,
                          width: Int, height: Int,
                          cropFraction: Double = 1) -> MobileCameraLiveHistogram? {
        guard width > 0, height > 0, width <= Int.max / 4,
              rowBytes >= width * 4, height <= Int.max / rowBytes else { return nil }
        let fraction = cropFraction.isFinite ? min(1, max(0.05, cropFraction)) : 1
        let cropWidth = min(width, max(1, Int((Double(width) * fraction).rounded())))
        let cropHeight = min(height, max(1, Int((Double(height) * fraction).rounded())))
        let originX = (width - cropWidth) / 2
        let originY = (height - cropHeight) / 2
        let step = max(1, min(cropWidth, cropHeight) / 96)
        var bins = [UInt32](repeating: 0, count: MobileCameraLiveHistogram.binTotal)
        var samples = 0
        var y = originY + step / 2
        while y < originY + cropHeight {
            let row = y * rowBytes
            var x = originX + step / 2
            while x < originX + cropWidth {
                let offset = row + x * 4
                let blue = Int(baseAddress[offset])
                let green = Int(baseAddress[offset + 1])
                let red = Int(baseAddress[offset + 2])
                let luma = (54 * red + 183 * green + 19 * blue) >> 8
                bins[red >> 2] += 1
                bins[MobileCameraLiveHistogram.binCount + (green >> 2)] += 1
                bins[2 * MobileCameraLiveHistogram.binCount + (blue >> 2)] += 1
                bins[3 * MobileCameraLiveHistogram.binCount + (luma >> 2)] += 1
                samples += 1
                x += step
            }
            y += step
        }
        guard samples > 0, let histogram = MobileCameraLiveHistogram(bins: bins, sampleCount: samples) else {
            return nil
        }
        return histogram
    }
}
