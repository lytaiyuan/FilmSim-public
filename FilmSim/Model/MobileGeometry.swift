import Foundation
import CoreGraphics

/// Geometry of the finished canvas, including its film edge/date. Coordinates
/// are top-left pixel edges. Crop coordinates belong to the visible canvas
/// after rotation/automatic inscribing/flips, matching the uncropped preview.
enum MobileGeometry {
    struct Plan: Sendable {
        let width: Int
        let height: Int
        let sourceWidth: Int
        let sourceHeight: Int
        let canvasWidth: Double
        let canvasHeight: Double
        let quarterTurns: Int
        let rotationDegrees: Double
        let cropRect: CGRect
        let sourceFromOutput: CGAffineTransform
        /// sourceUV.x = m0*u + m1*v + m2; sourceUV.y = m3*u + m4*v + m5.
        let normalizedAffine: [Float]
        let legacy: Bool
        let legacyCropX: Double
        let legacyCropY: Double

        var outputSize: CGSize { CGSize(width: width, height: height) }
        var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }
        /// Top-left normalized output edges to normalized source edges in Double precision.
        var sourceUVFromOutputUV: CGAffineTransform {
            CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height))
                .concatenating(sourceFromOutput)
                .concatenating(CGAffineTransform(scaleX: 1/CGFloat(sourceWidth), y: 1/CGFloat(sourceHeight)))
        }
        /// Core Image has a bottom-left origin. Invert the output→source map
        /// after changing both coordinate systems; do not rotate twice in CI.
        var sourceToOutputForCoreImage: CGAffineTransform {
            let m = sourceFromOutput
            return CGAffineTransform(a: m.a, b: -m.b, c: -m.c, d: m.d,
                tx: m.c*CGFloat(height)+m.tx,
                ty: CGFloat(sourceHeight)-m.d*CGFloat(height)-m.ty).inverted()
        }
        /// Pixel-center index mapping, for ROI and geometry assertions.
        func sourcePoint(x: Double, y: Double) -> CGPoint {
            let edge = CGPoint(x: x+0.5, y: y+0.5).applying(sourceFromOutput)
            return CGPoint(x: edge.x-0.5, y: edge.y-0.5)
        }
        func sourceRegion(x: Int, y: Int, width: Int, height: Int) -> CGRect {
            let corners = [sourcePoint(x: Double(x), y: Double(y)),
                sourcePoint(x: Double(x+width-1), y: Double(y)),
                sourcePoint(x: Double(x), y: Double(y+height-1)),
                sourcePoint(x: Double(x+width-1), y: Double(y+height-1))]
            // Bilinear support plus two pixels for Float arithmetic in MSL.
            let x0 = max(0, min(sourceWidth-1, Int(floor(corners.map(\.x).min()!))-2))
            let y0 = max(0, min(sourceHeight-1, Int(floor(corners.map(\.y).min()!))-2))
            let x1 = max(x0+1, min(sourceWidth, Int(ceil(corners.map(\.x).max()!))+3))
            let y1 = max(y0+1, min(sourceHeight, Int(ceil(corners.map(\.y).max()!))+3))
            return CGRect(x: x0, y: y0, width: x1-x0, height: y1-y0)
        }
    }

    static func aspect(_ value: String) -> Double? {
        let values = value.split { $0 == ":" || $0 == "/" }.compactMap { Double($0) }
        guard values.count == 2, values[0].isFinite, values[1].isFinite,
              values[0] > 0, values[1] > 0 else { return nil }
        return values[0]/values[1]
    }

    /// Enabling an edge must frame the scene, not crop the newly made film.
    /// Use the oriented original dimensions, never a physical scan's canvas.
    /// Hidden edge framing was inactive while the edge was off: a visible post
    /// selection replaces it; an unedited post view restores it unchanged.
    static func enablingFilmEdge(edit: MobileEdit, sourceWidth: Int, sourceHeight: Int) -> MobileEdit {
        guard !edit.edgeEnabled else { return edit }
        var result = edit
        result.edgeEnabled = true
        let hasRatio = aspect(edit.cropAspect).map { $0.isFinite && $0 > 0 } ?? false
        let hasPostGeometry = hasRatio ||
            edit.cropX != 0 || edit.cropY != 0 || edit.cropWidth != 1 || edit.cropHeight != 1 ||
            (edit.rotationDegrees.isFinite && edit.rotationDegrees != 0) ||
            edit.quarterTurns % 4 != 0 || edit.flipHorizontal || edit.flipVertical
        guard hasPostGeometry else { return result }
        var visible = edit
        visible.edgeEnabled = false
        let framing = plan(width: sourceWidth,height: sourceHeight,edit: visible,longEdge: nil)
        result.edgeCropX = framing.cropRect.minX; result.edgeCropY = framing.cropRect.minY
        result.edgeCropWidth = framing.cropRect.width; result.edgeCropHeight = framing.cropRect.height
        result.edgeRotationDegrees = edit.rotationDegrees; result.edgeQuarterTurns = edit.quarterTurns
        result.edgeFlipHorizontal = edit.flipHorizontal; result.edgeFlipVertical = edit.flipVertical
        result.edgeGateOrientation = framing.height > framing.width ? "portrait" : "landscape"
        result.cropAspect = "original"; result.cropX = 0; result.cropY = 0
        result.cropWidth = 1; result.cropHeight = 1; result.rotationDegrees = 0
        result.quarterTurns = 0; result.flipHorizontal = false; result.flipVertical = false
        return result
    }

    /// Fits a ratio inside a user rectangle while keeping its center, then
    /// limits it to the visual canvas. A nil ratio allows arbitrary free crop.
    static func normalizedCrop(_ rectangle: CGRect, aspect: Double? = nil,
                               canvasAspect: Double, clampsToCanvas: Bool = true) -> CGRect {
        let minimum = 0.0001
        guard rectangle.origin.x.isFinite, rectangle.origin.y.isFinite,
              rectangle.width.isFinite, rectangle.height.isFinite,
              rectangle.width > 0, rectangle.height > 0 else { return CGRect(x: 0,y: 0,width: 1,height: 1) }
        var w = max(minimum, Double(rectangle.width))
        var h = max(minimum, Double(rectangle.height))
        if clampsToCanvas { w = min(1, w); h = min(1, h) }
        let x = clampsToCanvas ? min(1-w, max(0, Double(rectangle.minX))) : Double(rectangle.minX)
        let y = clampsToCanvas ? min(1-h, max(0, Double(rectangle.minY))) : Double(rectangle.minY)
        let cx = x+w/2, cy = y+h/2
        if let aspect, aspect.isFinite, aspect > 0, canvasAspect.isFinite, canvasAspect > 0 {
            let normalized = aspect/canvasAspect
            if w/h > normalized { w = h*normalized } else { h = w/normalized }
        }
        if clampsToCanvas {
            return CGRect(x: min(1-w,max(0,cx-w/2)), y: min(1-h,max(0,cy-h/2)), width: w, height: h)
        }
        return CGRect(x: cx-w/2, y: cy-h/2, width: w, height: h)
    }

    /// Keep a crop inside the actual source. A crop can exceed the inscribed
    /// canvas in either dimension. Shrink it only if no translation can fit.
    static func cropInsideSource(_ crop: CGRect, sourceFromCropSpace: CGAffineTransform) -> CGRect {
        let bounds = crop.applying(sourceFromCropSpace)
        let span = max(1, bounds.width, bounds.height)
        let scale = span > 1+1e-12 ? 1/span : 1
        let halfWidth = min(0.5, bounds.width*scale/2)
        let halfHeight = min(0.5, bounds.height*scale/2)
        let center = CGPoint(x: min(1-halfWidth, max(halfWidth, bounds.midX)),
                             y: min(1-halfHeight, max(halfHeight, bounds.midY)))
        guard scale < 1 || abs(center.x-bounds.midX) > 1e-12 || abs(center.y-bounds.midY) > 1e-12 else { return crop }
        let projected = center.applying(sourceFromCropSpace.inverted())
        let width = crop.width*scale, height = crop.height*scale
        return CGRect(x: projected.x-width/2, y: projected.y-height/2, width: width, height: height)
    }

    static func plan(width: Int, height: Int, edit: MobileEdit, longEdge: Int?) -> Plan {
        plan(width: width, height: height,
            crop: CGRect(x: edit.cropX, y: edit.cropY, width: edit.cropWidth, height: edit.cropHeight),
            aspect: aspect(edit.cropAspect), rotationDegrees: edit.rotationDegrees,
            quarterTurns: edit.quarterTurns, flipHorizontal: edit.flipHorizontal,
            flipVertical: edit.flipVertical, longEdge: longEdge)
    }

    static func plan(width: Int, height: Int, crop: CGRect = CGRect(x: 0,y: 0,width: 1,height: 1),
                     aspect: Double? = nil, rotationDegrees: Double = 0, quarterTurns: Int = 0,
                     flipHorizontal: Bool = false, flipVertical: Bool = false,
                     longEdge: Int? = nil) -> Plan {
        let sw = max(1,width), sh = max(1,height), w = Double(sw), h = Double(sh)
        let turns = (quarterTurns % 4 + 4) % 4
        let lockedAspect = aspect.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let angle = rotationDegrees.isFinite ? min(45,max(-45,rotationDegrees)) : 0
        let radians = angle * .pi/180, c = cos(radians), s = sin(radians)
        let rw = turns % 2 == 1 ? h : w, rh = turns % 2 == 1 ? w : h
        // Keep the orthogonal canvas's aspect ratio. This is the largest
        // uniform zoom-out rectangle whose inverse-rotated corners stay inside
        // the source. No transparent triangles or edge stretching are needed.
        let inset = min(1, rw/(abs(c)*rw+abs(s)*rh), rh/(abs(s)*rw+abs(c)*rh))
        let cw = rw*inset, ch = rh*inset

        func source(_ x: Double, _ y: Double) -> CGPoint {
            let visualX = flipHorizontal ? 1-x : x
            let visualY = flipVertical ? 1-y : y
            let px = (visualX-0.5)*cw, py = (visualY-0.5)*ch
            let qx = c*px+s*py+rw/2, qy = -s*px+c*py+rh/2
            switch turns {
            case 1: return CGPoint(x: qy/w, y: 1-qx/h)
            case 2: return CGPoint(x: 1-qx/w, y: 1-qy/h)
            case 3: return CGPoint(x: 1-qy/w, y: qx/h)
            default: return CGPoint(x: qx/w, y: qy/h)
            }
        }

        // The crop may reach the rotated picture's corners beyond the
        // inscribed canvas. Pasted crops can encounter a different aspect.
        let user = normalizedCrop(crop, canvasAspect: cw/ch, clampsToCanvas: false)
        var rect = normalizedCrop(user, aspect: lockedAspect, canvasAspect: cw/ch, clampsToCanvas: false)
        let unit = CGRect(x: 0,y: 0,width: 1,height: 1)
        if !unit.contains(rect) {
            let origin = source(0,0), right = source(1,0), down = source(0,1)
            let map = CGAffineTransform(a: right.x-origin.x, b: right.y-origin.y,
                                        c: down.x-origin.x, d: down.y-origin.y, tx: origin.x, ty: origin.y)
            rect = cropInsideSource(rect, sourceFromCropSpace: map)
        }
        var croppedW = cw*Double(rect.width), croppedH = ch*Double(rect.height)
        let isLegacy = angle == 0 && user == unit
        var legacyX = 1.0, legacyY = 1.0
        if isLegacy {
            // Preserve the old archive path's arithmetic, including its exact
            // rounded output dimensions and the MSL quarter-turn branch.
            let sourceAspect = lockedAspect.map { turns % 2 == 1 ? 1/$0 : $0 } ?? w/h
            let oldW = min(w,h*sourceAspect), oldH = min(h,w/sourceAspect)
            legacyX = oldW/w; legacyY = oldH/h
            croppedW = turns % 2 == 1 ? oldH : oldW
            croppedH = turns % 2 == 1 ? oldW : oldH
        }
        let scale = longEdge.map { min(1,Double(max(1,$0))/max(croppedW,croppedH)) } ?? 1
        let outW = max(1,Int((croppedW*scale).rounded())), outH = max(1,Int((croppedH*scale).rounded()))
        let a = source(rect.minX,rect.minY), b = source(rect.maxX,rect.minY), d = source(rect.minX,rect.maxY)
        let coefficients = [Double(b.x-a.x),Double(d.x-a.x),Double(a.x),
                            Double(b.y-a.y),Double(d.y-a.y),Double(a.y)]
        let transform = CGAffineTransform(a: coefficients[0]*w/Double(outW),
            b: coefficients[3]*h/Double(outW), c: coefficients[1]*w/Double(outH),
            d: coefficients[4]*h/Double(outH), tx: coefficients[2]*w, ty: coefficients[5]*h)
        return Plan(width: outW,height: outH,sourceWidth: sw,sourceHeight: sh,
            canvasWidth: cw,canvasHeight: ch,quarterTurns: turns,rotationDegrees: angle,
            cropRect: rect,sourceFromOutput: transform,
            normalizedAffine: coefficients.map(Float.init),legacy: isLegacy,
            legacyCropX: legacyX,legacyCropY: legacyY)
    }
}
