import CoreGraphics
import Foundation

// MARK: - Design-space layout

/// One mount's geometry on the 1000-unit-wide design grid. Text, signature and
/// material positions are all resolved here before any pixel size is chosen,
/// so line breaks and relative placement never depend on the export size.
struct MobileFrameDesignLayout: Equatable, Sendable {
    let preset: MobileFramePreset
    let marginPercent: Int
    /// Photo size in design units. Width is always 1000.
    let photoSize: CGSize
    let photoRect: CGRect
    let canvasSize: CGSize
    let rail: Double
    /// Left/right card width between rail and photo.
    let side: Double
    /// Top card height between rail and photo.
    let head: Double
    /// Bottom card height below the photo, before extra bottom space.
    let foot: Double
    /// Full bottom inset from photo to canvas edge: rail + foot + extraBottom.
    let bottomInset: Double
    let extraRight: Double
    let extraBottom: Double

    var marginFactor: Double { Double(marginPercent) / 100 }

    /// Bottom band between the photo and the inner rail edge. Caption and
    /// signature baselines are measured from the photo's bottom edge inside
    /// this band.
    var cardFoot: Double { foot }

    /// The inside of the outer rail: the mat area that decorations may cover.
    var matRect: CGRect {
        CGRect(x: rail, y: rail,
               width: canvasSize.width - rail * 2,
               height: canvasSize.height - rail * 2)
    }

    static func photoDesignSize(pixelWidth: Int, pixelHeight: Int) -> CGSize {
        guard pixelWidth > 0, pixelHeight > 0 else { return CGSize(width: 1000, height: 1000) }
        return CGSize(width: 1000, height: 1000 * Double(pixelHeight) / Double(pixelWidth))
    }

    static func design(preset: MobileFramePreset, marginPercent: Int,
                       photoDesignSize: CGSize, extraBottom: Double = 0) -> MobileFrameDesignLayout {
        let percent = MobileFrameSettings.normalizedMargin(marginPercent)
        let k = Double(percent) / 100
        let rail = Double(preset.railWidth)
        let side = rail + Double(preset.sideMargin) * k
        let head = rail + Double(preset.topMargin) * k
        let foot = Double(preset.bottomMargin) * k
        let extraRight = Double(preset.extraRightDesign)
        let extra = max(0, extraBottom.isFinite ? extraBottom : 0)
        let bottom = rail + foot + extra
        let width = 1000 + side * 2 + extraRight
        let height = photoDesignSize.height + head + bottom
        return MobileFrameDesignLayout(
            preset: preset, marginPercent: percent,
            photoSize: CGSize(width: 1000, height: photoDesignSize.height),
            photoRect: CGRect(x: side, y: head, width: 1000, height: photoDesignSize.height),
            canvasSize: CGSize(width: width, height: height),
            rail: rail, side: side, head: head, foot: foot,
            bottomInset: bottom, extraRight: extraRight, extraBottom: extra)
    }
}

// MARK: - Pixel layout

/// Outer canvas and inner photo rectangles in output pixels, top-left origin,
/// right/bottom open. Integer rounding happens only here, once per edge, and
/// the inner photo size is always the caller's actual rendered size.
struct MobileFramePixelLayout: Equatable, Sendable {
    let canvasWidth: Int
    let canvasHeight: Int
    let photoX: Int
    let photoY: Int
    let photoWidth: Int
    let photoHeight: Int
    /// Output pixels per design unit. Exactly photoWidth / 1000.
    let scale: Double

    var photoRect: CGRect {
        CGRect(x: photoX, y: photoY, width: photoWidth, height: photoHeight)
    }

    init(design: MobileFrameDesignLayout, photoWidth: Int, photoHeight: Int) {
        let innerWidth = max(1, photoWidth)
        let innerHeight = max(1, photoHeight)
        let u = Double(innerWidth) / 1000
        let left = Int((design.side * u).rounded())
        let right = Int(((design.side + design.extraRight) * u).rounded())
        let top = Int((design.head * u).rounded())
        let bottom = Int(((design.rail + design.foot + design.extraBottom) * u).rounded())
        self.scale = u
        self.photoX = left
        self.photoY = top
        self.photoWidth = innerWidth
        self.photoHeight = innerHeight
        self.canvasWidth = left + innerWidth + right
        self.canvasHeight = top + innerHeight + bottom
    }

    /// Maps a design-space x to canvas pixels relative to the photo origin.
    func pixelX(_ designX: Double) -> Double {
        (designX - 0) * scale
    }

    /// Maps design-space y (origin at the canvas top) to canvas pixels.
    func pixelY(_ designY: Double) -> Double { designY * scale }

    /// Maps a design-space rect's width/height to pixels.
    func pixelSize(_ designSize: Double) -> Double { designSize * scale }

    var outerLongEdge: Int { max(canvasWidth, canvasHeight) }
}

// MARK: - Long-edge solving

enum MobileFrameLayoutSolver {
    struct Solution: Equatable, Sendable {
        let requestedInnerLongEdge: Int
        let innerWidth: Int
        let innerHeight: Int
        let pixelLayout: MobileFramePixelLayout
    }

    /// Finds the largest inner long edge whose finished, framed canvas still
    /// fits the output limit. The caller supplies the same post-processing
    /// dimension function the renderer will use for that inner edge, so crop,
    /// rotation and integer rounding are all included in the decision.
    ///
    /// - Parameters:
    ///   - nativeLongEdge: the unframed finished photo's native long edge.
    ///   - limit: the finished canvas long-edge limit.
    ///   - designLayout: the mount geometry, already carrying extra bottom space.
    ///   - innerDimensions: maps a requested inner long edge to the actual
    ///     post-processed inner photo size. Returns nil when the request is
    ///     invalid for that photo.
    static func solve(nativeLongEdge: Int, limit: Int, designLayout: MobileFrameDesignLayout,
                      innerDimensions: (Int) -> (width: Int, height: Int)?) -> Solution? {
        guard nativeLongEdge > 0, limit > 0 else { return nil }
        let upperBound = min(limit, nativeLongEdge)
        guard upperBound >= 1 else { return nil }

        var best: Solution?
        var low = 1
        var high = upperBound
        while low <= high {
            let middle = low + (high - low) / 2
            guard let dimensions = innerDimensions(middle),
                  dimensions.width > 0, dimensions.height > 0 else {
                high = middle - 1
                continue
            }
            let pixel = MobileFramePixelLayout(design: designLayout,
                                               photoWidth: dimensions.width, photoHeight: dimensions.height)
            if pixel.outerLongEdge <= limit {
                best = Solution(requestedInnerLongEdge: middle, innerWidth: dimensions.width,
                                innerHeight: dimensions.height, pixelLayout: pixel)
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        guard var solution = best else { return nil }
        // Rounding can make the fit non-monotonic by one pixel. Walk upward
        // while the next larger request still fits; never report a size whose
        // finished canvas exceeds the limit.
        var candidate = solution.requestedInnerLongEdge
        var ceiling = min(limit, nativeLongEdge)
        while candidate < ceiling {
            let next = candidate + 1
            guard let dimensions = innerDimensions(next),
                  dimensions.width > 0, dimensions.height > 0 else { break }
            let pixel = MobileFramePixelLayout(design: designLayout,
                                               photoWidth: dimensions.width, photoHeight: dimensions.height)
            guard pixel.outerLongEdge <= limit else { break }
            solution = Solution(requestedInnerLongEdge: next, innerWidth: dimensions.width,
                                innerHeight: dimensions.height, pixelLayout: pixel)
            candidate = next
        }
        ceiling = 0
        return solution
    }

    /// Fits a preview whose framed canvas must fit a display long edge. The
    /// returned photo size is the inner preview render size.
    static func previewInnerSize(designLayout: MobileFrameDesignLayout, limit: Int,
                                 nativePhotoWidth: Int, nativePhotoHeight: Int) -> (width: Int, height: Int) {
        guard nativePhotoWidth > 0, nativePhotoHeight > 0, limit > 0 else {
            return (max(1, nativePhotoWidth), max(1, nativePhotoHeight))
        }
        let nativeLongEdge = max(nativePhotoWidth, nativePhotoHeight)
        let aspect = Double(nativePhotoWidth) / Double(nativePhotoHeight)
        let inner: (Int) -> (width: Int, height: Int)? = { edge in
            let clamped = max(1, edge)
            let long = min(clamped, nativeLongEdge)
            let width: Int
            let height: Int
            if aspect >= 1 {
                width = long
                height = max(1, Int((Double(long) / aspect).rounded()))
            } else {
                height = long
                width = max(1, Int((Double(long) * aspect).rounded()))
            }
            return (min(width, nativePhotoWidth), min(height, nativePhotoHeight))
        }
        if let solution = solve(nativeLongEdge: nativeLongEdge, limit: limit,
                                designLayout: designLayout, innerDimensions: inner) {
            return (solution.innerWidth, solution.innerHeight)
        }
        return (inner(min(limit, nativeLongEdge))?.width ?? 1, inner(min(limit, nativeLongEdge))?.height ?? 1)
    }
}
