import CoreGraphics
import Foundation

/// One ratio choice in the crop editor. Numeric ratios are width:height in
/// pixels; `original` follows the source's own aspect and adapts to a quarter
/// turn, `free` leaves the frame unconstrained and `custom` carries a user
/// value.
enum CropRatio: String, CaseIterable, Identifiable, Sendable {
    case free, original, oneOne, fourThree, threeFour, sixteenNine, nineSixteen
    case threeTwo, twoThree, fiveFour, fourFive, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: "自由"
        case .original: "原始"
        case .oneOne: "1:1"
        case .fourThree: "4:3"
        case .threeFour: "3:4"
        case .sixteenNine: "16:9"
        case .nineSixteen: "9:16"
        case .threeTwo: "3:2"
        case .twoThree: "2:3"
        case .fiveFour: "5:4"
        case .fourFive: "4:5"
        case .custom: "自定"
        }
    }

    /// Pixel width/height, nil when the ratio is not numeric.
    var value: Double? {
        switch self {
        case .free, .original, .custom: nil
        case .oneOne: 1
        case .fourThree: 4.0/3
        case .threeFour: 3.0/4
        case .sixteenNine: 16.0/9
        case .nineSixteen: 9.0/16
        case .threeTwo: 3.0/2
        case .twoThree: 2.0/3
        case .fiveFour: 5.0/4
        case .fourFive: 4.0/5
        }
    }

    /// The same ratio with width and height exchanged, when there is one.
    var swapped: CropRatio {
        switch self {
        case .fourThree: .threeFour
        case .threeFour: .fourThree
        case .sixteenNine: .nineSixteen
        case .nineSixteen: .sixteenNine
        case .threeTwo: .twoThree
        case .twoThree: .threeTwo
        case .fiveFour: .fourFive
        case .fourFive: .fiveFour
        default: self
        }
    }

    var canSwap: Bool { swapped != self }

    /// The persisted `cropAspect` value, using `W/H` for a custom ratio.
    func stored(aspect custom: Double?) -> String {
        switch self {
        case .free: return "free"
        case .original: return "original"
        case .custom:
            guard let custom, custom.isFinite, custom > 0 else { return "free" }
            let pair = Self.customComponents(custom)
            // Older readers already accept W/H. Keep it distinct from preset W:H.
            return "\(pair.width)/\(pair.height)"
        default:
            return title
        }
    }

    static func customComponents(_ aspect: Double) -> (width: String, height: String) {
        for height in 1...99 {
            let width = (aspect*Double(height)).rounded()
            if width >= 1, width <= 99, width/Double(height) == aspect {
                return (String(Int(width)), String(height))
            }
        }
        return (String(aspect), "1")
    }
}

/// The editable state of the crop tool. Everything here is a *model* value:
/// the preview is drawn from it and the committed edit is computed from it, so
/// both share one definition of the geometry.
struct CropDraft: Equatable, Sendable {
    /// Crop frame in canvas-normalised coordinates, y down. The rotated
    /// photograph can extend beyond the reference canvas on every side.
    var frame: CGRect
    var ratio: CropRatio = .free
    /// Pixel width/height for `.custom`.
    var customRatio: Double?
    /// Fine rotation, -45…45 degrees.
    var angle: Double = 0
    /// Clockwise quarter turns, 0…3.
    var turns: Int = 0
    var flipH = false
    var flipV = false
    /// Image zoom relative to the fitted placement, 1…4.
    var zoom: Double = 1
    /// Image translation from the canvas centre in canvas-normalised units.
    var pan: CGSize = .zero

    static let fullFrame = CropDraft(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    /// Machine readable state for the UI tests.
    var diagnosticValue: String {
        let frame = [Double(self.frame.minX), Double(self.frame.minY),
                     Double(self.frame.width), Double(self.frame.height)]
            .map { String(format: "%.4f", $0) }.joined(separator: ",")
        return "frame=\(frame);angle=\(String(format: "%.1f", angle));turns=\(turns);" +
            "flipH=\(flipH ? 1 : 0);flipV=\(flipV ? 1 : 0);" +
            "ratio=\(ratio.rawValue);custom=\(customRatio.map { String(format: "%.4f", $0) } ?? "nil");" +
            "zoom=\(String(format: "%.2f", zoom));pan=\(String(format: "%.3f", pan.width)),\(String(format: "%.3f", pan.height))"
    }
}

/// Projects the editor's viewport onto the same rotated canvas used by preview
/// and export. Canvas, viewport and source coordinates are all top-left UVs.
struct CropGeometry: Sendable {
    private let plan: MobileGeometry.Plan
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let handleInset: CGFloat = 22

    init(sourceWidth: Int, sourceHeight: Int, turns: Int, angle: Double) {
        plan = MobileGeometry.plan(width: sourceWidth, height: sourceHeight,
                                   rotationDegrees: angle, quarterTurns: turns)
    }

    var turns: Int { plan.quarterTurns }
    var angle: Double { plan.rotationDegrees }
    var turnedAspect: CGFloat { plan.canvasWidth/plan.canvasHeight }

    /// Canvas-normalised width/height for the locked ratio, if any.
    func canvasRatio(_ draft: CropDraft) -> CGFloat? {
        switch draft.ratio {
        case .free: return nil
        case .original: return 1
        case .custom:
            guard let custom = draft.customRatio, custom.isFinite, custom > 0 else { return nil }
            return custom/turnedAspect
        default: return draft.ratio.value.map { $0/turnedAspect }
        }
    }

    private func canvasFromViewport(_ draft: CropDraft) -> CGAffineTransform {
        let scale = 1/min(4, max(1, CGFloat(draft.zoom)))
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: 0.5-(0.5+draft.pan.width)*scale,
                                 ty: 0.5-(0.5+draft.pan.height)*scale)
    }

    private func sourceFromViewport(_ draft: CropDraft) -> CGAffineTransform {
        let mirror = CGAffineTransform(a: draft.flipH ? -1 : 1, b: 0, c: 0, d: draft.flipV ? -1 : 1,
                                       tx: draft.flipH ? 1 : 0, ty: draft.flipV ? 1 : 0)
        return canvasFromViewport(draft).concatenating(mirror).concatenating(plan.sourceUVFromOutputUV)
    }

    func sourcePoint(_ point: CGPoint, draft: CropDraft) -> CGPoint {
        point.applying(sourceFromViewport(draft))
    }

    /// Map an image stretched to the canvas's point dimensions back to its
    /// actual projected footprint. SwiftUI and the crop math use this inverse.
    func pictureTransform(_ draft: CropDraft, in size: CGSize) -> CGAffineTransform {
        guard size.width > 0, size.height > 0 else { return .identity }
        return CGAffineTransform(scaleX: 1/size.width, y: 1/size.height)
            .concatenating(sourceFromViewport(draft).inverted())
            .concatenating(CGAffineTransform(scaleX: size.width, y: size.height))
    }

    func committedCrop(_ draft: CropDraft) -> CGRect {
        draft.frame.applying(canvasFromViewport(draft))
    }

    /// Constrain translation at the current zoom by clamping the frame's
    /// bounding box in source coordinates, including rotation and mirrors.
    func clampedPan(_ draft: CropDraft) -> CGSize {
        let fitted = MobileGeometry.cropInsideSource(draft.frame, sourceFromCropSpace: sourceFromViewport(draft))
        return CGSize(width: draft.pan.width+(draft.frame.midX-fitted.midX),
                      height: draft.pan.height+(draft.frame.midY-fitted.midY))
    }

    /// A new angle can make the old crop too large even at its best position.
    /// Fit it while keeping the zoom and aspect, then bring it on screen.
    func constrained(_ draft: CropDraft, in bounds: CGRect) -> CropDraft {
        let fitted = MobileGeometry.cropInsideSource(draft.frame, sourceFromCropSpace: sourceFromViewport(draft))
        var next = draft
        next.frame.size = fitted.size
        next.frame.origin = CGPoint(x: draft.frame.midX-fitted.width/2, y: draft.frame.midY-fitted.height/2)
        next.pan = CGSize(width: draft.pan.width+draft.frame.midX-fitted.midX,
                          height: draft.pan.height+draft.frame.midY-fitted.midY)
        return fittedToViewport(next, in: bounds)
    }

    /// Window changes and quarter turns can put a zoomed selection offscreen.
    /// Reposition or reduce its display scale while preserving the saved crop.
    func fittedToViewport(_ draft: CropDraft, in bounds: CGRect) -> CropDraft {
        guard !bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(draft.frame) else { return draft }
        let crop = committedCrop(draft)
        var next = draft
        next.zoom = max(1, min(draft.zoom, bounds.width/crop.width, bounds.height/crop.height))
        let width = crop.width*next.zoom, height = crop.height*next.zoom
        let x = min(bounds.maxX-width, max(bounds.minX, draft.frame.midX-width/2))
        let y = min(bounds.maxY-height, max(bounds.minY, draft.frame.midY-height/2))
        next.frame = CGRect(x: x, y: y, width: width, height: height)
        next.pan = CGSize(width: next.frame.midX-0.5-(crop.midX-0.5)*next.zoom,
                          height: next.frame.midY-0.5-(crop.midY-0.5)*next.zoom)
        return next
    }

    func frameInsideImage(_ draft: CropDraft) -> Bool {
        let bounds = draft.frame.applying(sourceFromViewport(draft))
        return Self.unit.insetBy(dx: -1e-9, dy: -1e-9).contains(bounds)
    }

    /// Zoom about a point already expressed in canvas-normalised coordinates.
    func magnified(_ start: CropDraft, magnification: CGFloat, anchor: CGPoint) -> CropDraft {
        var draft = start
        let projected = start.frame.applying(sourceFromViewport(start))
        let minimumZoom = max(1, start.zoom*max(projected.width, projected.height))
        draft.zoom = min(4, max(minimumZoom, start.zoom*magnification))
        let scale = draft.zoom/start.zoom
        draft.pan = CGSize(width: anchor.x-0.5 + scale*(0.5+start.pan.width-anchor.x),
                           height: anchor.y-0.5 + scale*(0.5+start.pan.height-anchor.y))
        draft.pan = clampedPan(draft)
        return draft
    }

    var rotatedPhotoBounds: CGRect {
        Self.unit.applying(plan.sourceUVFromOutputUV.inverted())
    }

    /// Fit the rotated photograph, expressing the scale in reference canvas
    /// points so the editor can display and select pixels beyond that canvas.
    func canvasRect(in size: CGSize) -> CGRect {
        let footprint = rotatedPhotoBounds
        let available = CGSize(width: max(0, size.width-2*Self.handleInset),
                               height: max(0, size.height-2*Self.handleInset))
        let height = min(available.width/(turnedAspect*footprint.width), available.height/footprint.height)
        let width = height*turnedAspect
        return CGRect(x: (size.width-width)/2, y: (size.height-height)/2, width: width, height: height)
    }

    func frameBounds(in size: CGSize) -> CGRect {
        let canvas = canvasRect(in: size)
        guard canvas.width > 0, canvas.height > 0 else { return rotatedPhotoBounds }
        return CGRect(x: (Self.handleInset-canvas.minX)/canvas.width,
                      y: (Self.handleInset-canvas.minY)/canvas.height,
                      width: (size.width-2*Self.handleInset)/canvas.width,
                      height: (size.height-2*Self.handleInset)/canvas.height)
    }

    func frameRect(_ draft: CropDraft, in canvas: CGRect) -> CGRect {
        CGRect(x: canvas.minX + draft.frame.minX*canvas.width,
               y: canvas.minY + draft.frame.minY*canvas.height,
               width: draft.frame.width*canvas.width,
               height: draft.frame.height*canvas.height)
    }

    /// The largest rectangle at the requested ratio, centred on the frame and
    /// constrained by the source's four edges and the touch-safe viewport.
    func fittedFrame(normalizedRatio ratio: CGFloat, draft: CropDraft, in bounds: CGRect) -> CGRect {
        let center = CGPoint(x: draft.frame.midX, y: draft.frame.midY)
        let maxWidth = 2*min(center.x-bounds.minX, bounds.maxX-center.x)
        let maxHeight = 2*min(center.y-bounds.minY, bounds.maxY-center.y)
        let map = sourceFromViewport(draft)
        let sourceCenter = center.applying(map)
        let sourceWidth = 2*min(sourceCenter.x, 1-sourceCenter.x)
        let sourceHeight = 2*min(sourceCenter.y, 1-sourceCenter.y)
        let height = min(maxHeight, maxWidth/ratio,
                         sourceWidth/(abs(map.a)*ratio+abs(map.c)),
                         sourceHeight/(abs(map.b)*ratio+abs(map.d)))
        guard height > 0 else { return draft.frame }
        let width = height*ratio
        return CGRect(x: center.x-width/2, y: center.y-height/2, width: width, height: height)
    }

    /// Resize from an anchored opposite edge or corner. A locked rectangle
    /// uses a single span, so the minimum and boundary cannot change its ratio.
    func dragged(_ draft: CropDraft, handle: CropHandle, delta: CGSize, minimum: CGSize, in bounds: CGRect) -> CGRect {
        let frame = draft.frame
        let dx = handle.horizontal, dy = handle.vertical
        let anchorX = dx < 0 ? frame.maxX : frame.minX
        let anchorY = dy < 0 ? frame.maxY : frame.minY
        let maxWidth = dx == 0 ? 2*min(frame.midX-bounds.minX, bounds.maxX-frame.midX)
                               : (dx < 0 ? anchorX-bounds.minX : bounds.maxX-anchorX)
        let maxHeight = dy == 0 ? 2*min(frame.midY-bounds.minY, bounds.maxY-frame.midY)
                                : (dy < 0 ? anchorY-bounds.minY : bounds.maxY-anchorY)
        let changeX = dx*delta.width, changeY = dy*delta.height

        let width: CGFloat, height: CGFloat
        if let ratio = canvasRatio(draft), ratio.isFinite, ratio > 0 {
            let targetHeight: CGFloat
            if dx == 0 {
                targetHeight = frame.height+changeY
            } else if dy == 0 {
                targetHeight = (frame.width+changeX)/ratio
            } else {
                // Project the pointer motion onto the locked corner in screen units.
                let pixelRatio = ratio*turnedAspect
                let projected = (pixelRatio*changeX*turnedAspect+changeY)/(1+pixelRatio*pixelRatio)
                targetHeight = frame.height+projected
            }
            let maxSpan = min(maxWidth/ratio, maxHeight)
            let minSpan = min(maxSpan, max(minimum.width/ratio, minimum.height, 0.0001/min(1, ratio)))
            height = min(maxSpan, max(minSpan, targetHeight))
            width = height*ratio
        } else {
            width = dx == 0 ? frame.width : min(maxWidth, max(minimum.width, frame.width+changeX))
            height = dy == 0 ? frame.height : min(maxHeight, max(minimum.height, frame.height+changeY))
        }
        let x = dx == 0 ? frame.midX-width/2 : (dx < 0 ? anchorX-width : anchorX)
        let y = dy == 0 ? frame.midY-height/2 : (dy < 0 ? anchorY-height : anchorY)
        let proposed = CGRect(x: x, y: y, width: width, height: height)
        let map = sourceFromViewport(draft)
        // Each corner moves along a straight segment. Stop at the first
        // source edge it meets so the image and opposite handle stay put.
        let corners: [CropHandle] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        var fraction: CGFloat = 1
        for corner in corners {
            let start = corner.position(in: frame).applying(map)
            let end = corner.position(in: proposed).applying(map)
            if end.x < 0 { fraction = min(fraction, start.x/(start.x-end.x)) }
            if end.x > 1 { fraction = min(fraction, (1-start.x)/(end.x-start.x)) }
            if end.y < 0 { fraction = min(fraction, start.y/(start.y-end.y)) }
            if end.y > 1 { fraction = min(fraction, (1-start.y)/(end.y-start.y)) }
        }
        guard fraction < 1 else { return proposed }
        let t = max(0, fraction)
        return CGRect(x: frame.minX+(proposed.minX-frame.minX)*t, y: frame.minY+(proposed.minY-frame.minY)*t,
                      width: frame.width+(proposed.width-frame.width)*t, height: frame.height+(proposed.height-frame.height)*t)
    }

    /// Rotate both the viewport framing and the image pose, preserving the
    /// selected region even when one axis was already mirrored.
    func turned(_ draft: CropDraft, clockwise: Bool) -> CropDraft {
        var result = draft
        let frame = draft.frame
        if clockwise {
            result.frame = CGRect(x: 1-frame.maxY, y: frame.minX, width: frame.height, height: frame.width)
            result.pan = CGSize(width: -draft.pan.height, height: draft.pan.width)
        } else {
            result.frame = CGRect(x: frame.minY, y: 1-frame.maxX, width: frame.height, height: frame.width)
            result.pan = CGSize(width: draft.pan.height, height: -draft.pan.width)
        }
        result.turns = (draft.turns+(clockwise ? 1 : 3)) % 4
        result.flipH = draft.flipV
        result.flipV = draft.flipH
        result.ratio = draft.ratio.swapped
        if let custom = draft.customRatio, draft.ratio == .custom { result.customRatio = 1/custom }
        return result
    }

    func flipped(_ draft: CropDraft, horizontal: Bool) -> CropDraft {
        var result = draft
        if horizontal {
            result.frame.origin.x = 1-draft.frame.maxX
            result.pan.width = -draft.pan.width
            result.flipH.toggle()
        } else {
            result.frame.origin.y = 1-draft.frame.maxY
            result.pan.height = -draft.pan.height
            result.flipV.toggle()
        }
        return result
    }
}

enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var horizontal: CGFloat {
        switch self {
        case .topLeft, .left, .bottomLeft: -1
        case .topRight, .right, .bottomRight: 1
        case .top, .bottom: 0
        }
    }

    var vertical: CGFloat {
        switch self {
        case .topLeft, .top, .topRight: -1
        case .bottomLeft, .bottom, .bottomRight: 1
        case .left, .right: 0
        }
    }

    func position(in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.midX+horizontal*frame.width/2, y: frame.midY+vertical*frame.height/2)
    }
}
