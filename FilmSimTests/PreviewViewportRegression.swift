// Display-only viewport geometry, no Metal or app database required:
// xcrun swiftc -D PREVIEW_VIEWPORT_REGRESSION -parse-as-library \
//   -strict-concurrency=complete -warnings-as-errors \
//   -module-cache-path /tmp/filmsim-viewport-module-cache \
//   'FilmSim/Model/MobilePreviewViewport.swift' \
//   'FilmSimTests/PreviewViewportRegression.swift' \
//   -o /tmp/filmsim-preview-viewport-check
// /tmp/filmsim-preview-viewport-check
import Foundation
import CoreGraphics
#if !PREVIEW_VIEWPORT_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct PreviewViewportFailure: Error, CustomStringConvertible { let description: String }

private enum PreviewViewportCases {
    private static let image = CGSize(width:4000,height:3000)
    private static let viewport = CGSize(width:400,height:600)
    private static let center = CGPoint(x:200,y:300)
    private static func require(_ condition: @autoclosure () -> Bool,_ message: String) throws {
        if !condition() { throw PreviewViewportFailure(description:message) }
    }
    private static func close(_ lhs: CGFloat,_ rhs: CGFloat,_ message: String) throws {
        try require(lhs.isFinite && rhs.isFinite && abs(lhs-rhs)<0.00000001,message+" (\(lhs) != \(rhs))")
    }
    private static func same(_ lhs: CGPoint,_ rhs: CGPoint,_ message: String) throws {
        try close(lhs.x,rhs.x,message+" x"); try close(lhs.y,rhs.y,message+" y")
    }

    static func fittedAspectAndLimits() throws {
        let fit = MobilePreviewViewport.fittedSize(imageSize:image,viewportSize:viewport)
        try close(fit.width,400,"Landscape fit width"); try close(fit.height,300,"Landscape fit height")
        let portrait = MobilePreviewViewport.fittedSize(imageSize:CGSize(width:3000,height:4000),viewportSize:viewport)
        try close(portrait.width,400,"Portrait fit width"); try close(portrait.height,1600/3,"Portrait fit height")
        var value = MobilePreviewViewport()
        try same(value.limits(imageSize:image,viewportSize:viewport),.zero,"Fit must not pan")
        value.setScale(2,anchor:center,imageSize:image,viewportSize:viewport)
        try same(value.limits(imageSize:image,viewportSize:viewport),CGPoint(x:200,y:0),"Letterboxed axis cannot pan before filling")
        value.setScale(3,anchor:center,imageSize:image,viewportSize:viewport)
        try same(value.limits(imageSize:image,viewportSize:viewport),CGPoint(x:400,y:150),"Scaled display limits")
    }

    static func anchorPreservesSourcePoint() throws {
        var value = MobilePreviewViewport()
        let touch = CGPoint(x:250,y:300)
        value.setScale(2,anchor:touch,imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:-50,y:0),"Off-center zoom did not stay under the touch")
        value.pan(by:CGPoint(x:60,y:0),imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:10,y:0),"Pan did not add viewport-point translation")
        let nextTouch = CGPoint(x:100,y:280)
        let before = CGPoint(x:(nextTouch.x-center.x-value.offset.x)/value.scale,
                             y:(nextTouch.y-center.y-value.offset.y)/value.scale)
        value.setScale(3,anchor:nextTouch,imageSize:image,viewportSize:viewport)
        let after = CGPoint(x:(nextTouch.x-center.x-value.offset.x)/value.scale,
                            y:(nextTouch.y-center.y-value.offset.y)/value.scale)
        try same(before,after,"Source point moved while zooming around an admissible anchor")
        try same(value.offset,CGPoint(x:65,y:10),"Anchored zoom with pre-existing pan")
        value.setScale(2,anchor:nextTouch,imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:10,y:0),"Anchor round trip drifted")
    }

    static func panningClampsAndFitRecenters() throws {
        var value = MobilePreviewViewport()
        value.pan(by:CGPoint(x:10000,y:-10000),imageSize:image,viewportSize:viewport)
        try same(value.offset,.zero,"Fit image moved into letterbox margins")
        value.setScale(3,anchor:center,imageSize:image,viewportSize:viewport)
        value.pan(by:CGPoint(x:10000,y:-10000),imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:400,y:-150),"Positive/negative boundary clamp")
        value.pan(by:CGPoint(x:-10000,y:10000),imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:-400,y:150),"Opposite boundary clamp")
        value.setScale(100,anchor:center,imageSize:image,viewportSize:viewport)
        try close(value.scale,8,"Maximum zoom must be 8x")
        value.setScale(-1,anchor:center,imageSize:image,viewportSize:viewport)
        try close(value.scale,1,"Minimum zoom must fit")
        try same(value.offset,.zero,"Pinching to fit did not recenter")
        value.setScale(4,anchor:center,imageSize:image,viewportSize:viewport)
        value.pan(by:CGPoint(x:100,y:50),imageSize:image,viewportSize:viewport)
        value.reset()
        try close(value.scale,1,"Reset zoom"); try same(value.offset,.zero,"Reset offset")
    }

    static func resizingKeepsZoomAndClampsOldOffset() throws {
        var value = MobilePreviewViewport()
        value.setScale(4,anchor:center,imageSize:image,viewportSize:viewport)
        value.pan(by:CGPoint(x:500,y:250),imageSize:image,viewportSize:viewport)
        value.constrain(imageSize:image,viewportSize:CGSize(width:600,height:400))
        try close(value.scale,4,"Resize reset zoom")
        try same(value.offset,CGPoint(x:500,y:250),"Resize lost an offset still within limits")
        value.constrain(imageSize:image,viewportSize:CGSize(width:100,height:100))
        try close(value.scale,4,"Small resize reset zoom")
        try same(value.offset,CGPoint(x:150,y:100),"Resize failed to clamp old offset")
    }

    static func invalidGeometryRemainsFinite() throws {
        var value = MobilePreviewViewport()
        value.setScale(3,anchor:center,imageSize:image,viewportSize:viewport)
        value.pan(by:CGPoint(x:20,y:30),imageSize:image,viewportSize:viewport)
        value.setScale(.nan,anchor:center,imageSize:image,viewportSize:viewport)
        value.pan(by:CGPoint(x:CGFloat.infinity,y:0),imageSize:image,viewportSize:viewport)
        try close(value.scale,3,"Invalid gesture changed zoom")
        try same(value.offset,CGPoint(x:20,y:30),"Invalid gesture changed offset")
        value.setScale(4,anchor:CGPoint(x:CGFloat.nan,y:CGFloat.infinity),imageSize:image,viewportSize:viewport)
        try same(value.offset,CGPoint(x:80.0/3.0,y:40),"Invalid anchor did not fall back to viewport center")
        for invalid in [CGSize.zero,CGSize(width:-1,height:20),CGSize(width:CGFloat.nan,height:20),CGSize(width:20,height:CGFloat.infinity)] {
            try require(MobilePreviewViewport.fittedSize(imageSize:invalid,viewportSize:viewport) == .zero,"Invalid image was fitted")
            value.constrain(imageSize:image,viewportSize:invalid)
            try close(value.scale,1,"Invalid viewport did not reset zoom")
            try same(value.offset,.zero,"Invalid viewport did not reset offset")
        }
    }

    static func run() throws {
        try fittedAspectAndLimits(); try anchorPreservesSourcePoint(); try panningClampsAndFitRecenters()
        try resizingKeepsZoomAndClampsOldOffset(); try invalidGeometryRemainsFinite()
    }
}

#if PREVIEW_VIEWPORT_REGRESSION
@main enum PreviewViewportRegression {
    static func main() {
        do {
            try PreviewViewportCases.run()
            print("Preview viewport PASS: aspect fit, 1...8x zoom, anchored source invariance, pan boundaries, resize and invalid-geometry handling")
        } catch { print("Preview viewport FAIL: \(error)"); exit(1) }
    }
}
#else
final class PreviewViewportRegression: XCTestCase {
    func testFittedAspectAndLimits() throws { try PreviewViewportCases.fittedAspectAndLimits() }
    func testAnchorPreservesSourcePoint() throws { try PreviewViewportCases.anchorPreservesSourcePoint() }
    func testPanningClampsAndFitRecenters() throws { try PreviewViewportCases.panningClampsAndFitRecenters() }
    func testResizingKeepsZoomAndClampsOldOffset() throws { try PreviewViewportCases.resizingKeepsZoomAndClampsOldOffset() }
    func testInvalidGeometryRemainsFinite() throws { try PreviewViewportCases.invalidGeometryRemainsFinite() }
}
#endif
