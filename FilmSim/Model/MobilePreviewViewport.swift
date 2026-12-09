import Foundation
import CoreGraphics

/// Display-only geometry. It never changes an edit or requests photo rendering.
struct MobilePreviewViewport {
    private(set) var scale: CGFloat = 1
    private(set) var offset: CGPoint = .zero

    mutating func reset() { scale = 1; offset = .zero }

    static func fittedSize(imageSize: CGSize, viewportSize: CGSize) -> CGSize {
        guard valid(imageSize), valid(viewportSize) else { return .zero }
        let factor = min(viewportSize.width/imageSize.width, viewportSize.height/imageSize.height)
        guard factor.isFinite, factor > 0 else { return .zero }
        let fitted = CGSize(width: imageSize.width*factor, height: imageSize.height*factor)
        return valid(fitted) ? fitted : .zero
    }

    func limits(imageSize: CGSize, viewportSize: CGSize) -> CGPoint {
        let fitted = Self.fittedSize(imageSize: imageSize, viewportSize: viewportSize)
        let boundedScale = scale.isFinite ? min(8,max(1,scale)) : 1
        guard fitted != .zero, boundedScale > 1 else { return .zero }
        func limit(_ fit: CGFloat,_ viewport: CGFloat) -> CGFloat {
            let result = (fit*boundedScale-viewport)/2
            return result.isFinite ? max(0,result) : .greatestFiniteMagnitude
        }
        return CGPoint(x: limit(fitted.width,viewportSize.width), y: limit(fitted.height,viewportSize.height))
    }

    mutating func constrain(imageSize: CGSize, viewportSize: CGSize) {
        guard Self.fittedSize(imageSize: imageSize,viewportSize: viewportSize) != .zero else { reset(); return }
        scale = scale.isFinite ? min(8,max(1,scale)) : 1
        let bound = limits(imageSize: imageSize,viewportSize: viewportSize)
        offset = CGPoint(x: offset.x.isFinite ? min(bound.x,max(-bound.x,offset.x)) : 0,
                         y: offset.y.isFinite ? min(bound.y,max(-bound.y,offset.y)) : 0)
    }

    /// Anchor is a point in the viewport. Preserve the source point below it
    /// until an image edge reaches the viewport's panning boundary.
    mutating func setScale(_ value: CGFloat, anchor: CGPoint, imageSize: CGSize, viewportSize: CGSize) {
        constrain(imageSize: imageSize,viewportSize: viewportSize)
        guard value.isFinite, Self.fittedSize(imageSize: imageSize,viewportSize: viewportSize) != .zero else { return }
        let next = min(8,max(1,value)), ratio = next/scale
        let center = CGPoint(x: viewportSize.width/2,y: viewportSize.height/2)
        let touch = anchor.x.isFinite && anchor.y.isFinite ? anchor : center
        let nextOffset = CGPoint(x: (touch.x-center.x)*(1-ratio)+offset.x*ratio,
                                 y: (touch.y-center.y)*(1-ratio)+offset.y*ratio)
        scale = next
        let bound = limits(imageSize: imageSize,viewportSize: viewportSize)
        offset = CGPoint(x: min(bound.x,max(-bound.x,nextOffset.x)),y: min(bound.y,max(-bound.y,nextOffset.y)))
        constrain(imageSize: imageSize,viewportSize: viewportSize)
    }

    mutating func pan(by delta: CGPoint, imageSize: CGSize, viewportSize: CGSize) {
        constrain(imageSize: imageSize,viewportSize: viewportSize)
        guard delta.x.isFinite, delta.y.isFinite else { return }
        let bound = limits(imageSize: imageSize,viewportSize: viewportSize)
        offset = CGPoint(x: min(bound.x,max(-bound.x,offset.x+delta.x)),
                         y: min(bound.y,max(-bound.y,offset.y+delta.y)))
    }

    private static func valid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}
