#if MOBILE_GEOMETRY_REGRESSION
import Foundation
import CoreGraphics

private func require(_ value: @autoclosure () -> Bool, _ text: String) {
    if !value() { print("FAIL geometry:",text); exit(1) }
}
private func close(_ a: Double, _ b: Double, _ epsilon: Double = 0.0000001) -> Bool { abs(a-b) < epsilon }

@main enum MobileGeometryRegression {
    static func main() {
        let identity = MobileGeometry.plan(width: 6000,height: 4000)
        require(identity.width == 6000 && identity.height == 4000 && identity.legacy, "identity dimensions/legacy")
        require(identity.sourceFromOutput.isIdentity, "identity affine")
        let square = MobileGeometry.plan(width: 6000,height: 4000,aspect: 1)
        require(square.width == 4000 && square.height == 4000, "old square crop")
        let oldPortrait = MobileGeometry.plan(width: 6000,height: 4000,aspect: 0.8,quarterTurns: 1)
        require(oldPortrait.width == 4000 && oldPortrait.height == 5000, "old rotated ratio")

        let rect = CGRect(x: 0.125,y: 0.25,width: 0.5,height: 0.5)
        let crop = MobileGeometry.plan(width: 6000,height: 4000,crop: rect)
        require(crop.width == 3000 && crop.height == 2000 && !crop.legacy, "explicit crop dimensions")
        let first = crop.sourcePoint(x: 0,y: 0)
        require(close(first.x,750) && close(first.y,1000), "off-center crop must select source region")
        let flipped = MobileGeometry.plan(width: 6000,height: 4000,crop: rect,flipHorizontal: true)
        require(close(flipped.sourcePoint(x: 0,y: 0).x,5249), "crop must address the flipped visual canvas")

        let free = MobileGeometry.normalizedCrop(rect,canvasAspect: 1.5)
        require(free == rect, "original/free must preserve an explicit rectangle")
        let locked = MobileGeometry.normalizedCrop(rect,aspect: 4.0/5,canvasAspect: 1.5)
        require(close(locked.width*1.5/locked.height,0.8), "locked ratio")
        let invalid = MobileGeometry.normalizedCrop(CGRect(x: -4,y: 8,width: 3,height: 2),canvasAspect: 1.5)
        require(invalid == CGRect(x: 0,y: 0,width: 1,height: 1), "crop bounds clamp")

        // A valid choice can extend past the inscribed canvas on one photo
        // and land beyond the actual source when pasted to another aspect.
        let outerSelection = CGRect(x: 0.45,y: 1.2,width: 0.1,height: 0.2)
        let original = MobileGeometry.plan(width: 6000,height: 4000,crop: outerSelection,rotationDegrees: 45)
        let pasted = MobileGeometry.plan(width: 4000,height: 6000,crop: outerSelection,rotationDegrees: 45)
        let unit = CGRect(x: 0,y: 0,width: 1,height: 1)
        let pastedSource = unit.applying(pasted.sourceUVFromOutputUV)
        require(close(original.cropRect.minY, outerSelection.minY), "valid crop outside the inscribed canvas moved")
        require(close(pasted.cropRect.width, outerSelection.width) && close(pasted.cropRect.height, outerSelection.height),
                "pasting across source aspects resized the selection")
        require(unit.insetBy(dx: -1e-9, dy: -1e-9).contains(pastedSource),
                "pasting across source aspects produced repeated-edge pixels")
        let archived = MobileGeometry.plan(width: 6000,height: 4000,crop: CGRect(x: 0.6,y: 0,width: 0.6,height: 1))
        require(close(archived.cropRect.maxX, 1) && close(archived.cropRect.width, 0.6), "archived crop crossed the photo edge")

        var cases = 0
        for degrees in [-45.0,-17.3,0,0.25,31.7,45] {
            for turns in 0..<4 {
                for flags in 0..<4 {
                    let plan = MobileGeometry.plan(width: 6000,height: 4000,crop: rect,
                        rotationDegrees: degrees,quarterTurns: turns,
                        flipHorizontal: flags&1 != 0,flipVertical: flags&2 != 0)
                    let full = MobileGeometry.plan(width: 6000,height: 4000,rotationDegrees: degrees,quarterTurns: turns)
                    for x in [0.0,Double(full.width-1)] { for y in [0.0,Double(full.height-1)] {
                        let source = full.sourcePoint(x:x,y:y)
                        require(source.x >= -0.500001 && source.x <= 5999.500001 && source.y >= -0.500001 && source.y <= 3999.500001,
                                "automatic inscribing left a black triangle")
                    } }
                    let x = Double(plan.width)*0.37, y = Double(plan.height)*0.62
                    let source = plan.sourcePoint(x:x,y:y)
                    let ci = CGPoint(x: source.x+0.5,y: 4000-source.y-0.5).applying(plan.sourceToOutputForCoreImage)
                    require(close(ci.x,x+0.5) && close(ci.y,Double(plan.height)-y-0.5), "CI coordinate system/inverse")
                    let region = plan.sourceRegion(x: 0,y: 0,width: min(512,plan.width),height: min(64,plan.height))
                    for ox in stride(from: 0,to: min(512,plan.width),by: 17) {
                        for oy in stride(from: 0,to: min(64,plan.height),by: 7) {
                            let p = plan.sourcePoint(x:Double(ox),y:Double(oy))
                            let sx = min(5999,max(0,floor(p.x))), sy = min(3999,max(0,floor(p.y)))
                            require(region.contains(CGPoint(x:sx,y:sy)), "ROI omitted bilinear input")
                        }
                    }
                    cases += 1
                }
            }
        }
        let large = MobileGeometry.plan(width: 6000,height: 4000,crop: rect,rotationDegrees: 23.7,quarterTurns: 1,flipHorizontal: true)
        let wide = MobileGeometry.plan(width: 8430,height: 7786,rotationDegrees: 37.5)
        let oneRow = wide.sourceRegion(x:0,y:wide.height/2,width:wide.width,height:1)
        require(oneRow.width*oneRow.height*8 > 16*1024*1024,
                "Fixture must expose why arbitrary rotations require horizontal window subdivision")
        let preview = MobileGeometry.plan(width: 1500,height: 1000,crop: rect,rotationDegrees: 23.7,quarterTurns: 1,flipHorizontal: true)
        let a = large.sourcePoint(x:Double(large.width)*0.31-0.5,y:Double(large.height)*0.69-0.5)
        let b = preview.sourcePoint(x:Double(preview.width)*0.31-0.5,y:Double(preview.height)*0.69-0.5)
        require(close((a.x+0.5)/6000,(b.x+0.5)/1500) && close((a.y+0.5)/4000,(b.y+0.5)/1000), "preview/full normalized agreement")
        cropEditorAgreesWithOutput()
        rotatedCrossAspectCropsReachTheSourceEdges()
        print("Geometry PASS:",cases,"rotation/quarter/flip cases, off-center/free/locked crop, no black triangles, CI inverse, ROI and preview/full mapping")
    }

    private static func cropEditorAgreesWithOutput() {
        let width = 6000, height = 4000
        for turns in 0..<4 {
            let upright = CropGeometry(sourceWidth: width, sourceHeight: height, turns: turns, angle: 0)
            require(upright.committedCrop(.fullFrame) == CropDraft.fullFrame.frame,
                    "quarter turn lost part of a full crop")
            for angle in [-43.7, 0, 20] {
                let geometry = CropGeometry(sourceWidth: width, sourceHeight: height, turns: turns, angle: angle)
                for flags in 0..<4 {
                    var draft = CropDraft(frame: CGRect(x: 0.21, y: 0.17, width: 0.53, height: 0.42),
                                          angle: angle, turns: turns, flipH: flags&1 != 0, flipV: flags&2 != 0,
                                          zoom: 2.4, pan: CGSize(width: 0.4, height: -0.48))
                    draft.pan = geometry.clampedPan(draft)
                    require(geometry.frameInsideImage(draft), "drag left the selected box outside the photo")
                    let committed = geometry.committedCrop(draft)
                    let plan = MobileGeometry.plan(width: width, height: height, crop: committed,
                                                   rotationDegrees: angle, quarterTurns: turns,
                                                   flipHorizontal: draft.flipH, flipVertical: draft.flipV)
                    let turned = geometry.turned(draft, clockwise: true)
                    let turnedGeometry = CropGeometry(sourceWidth: width, sourceHeight: height,
                                                      turns: turned.turns, angle: angle)
                    for u in [0.0, 0.23, 1.0] { for v in [0.0, 0.63, 1.0] {
                        let position = CGPoint(x: draft.frame.minX + u*draft.frame.width,
                                               y: draft.frame.minY + v*draft.frame.height)
                        let visible = geometry.sourcePoint(position, draft: draft)
                        let saved = plan.sourcePoint(x: u*Double(plan.width)-0.5, y: v*Double(plan.height)-0.5)
                        require(close(visible.x, (saved.x+0.5)/Double(width)) &&
                                close(visible.y, (saved.y+0.5)/Double(height)),
                                "crop editor and saved output selected different pixels at angle \(angle), turn \(turns), flips \(flags)")
                        require((-0.000001...1.000001).contains(visible.x) && (-0.000001...1.000001).contains(visible.y),
                                "crop included pixels outside the source")
                        let rotated = turnedGeometry.sourcePoint(CGPoint(x: 1-position.y, y: position.x), draft: turned)
                        require(close(rotated.x, visible.x) && close(rotated.y, visible.y),
                                "turning an already mirrored crop changed its selected pixels")
                    } }
                    let savedDraft = CropDraft(frame: committed, angle: angle, turns: turns,
                                               flipH: draft.flipH, flipV: draft.flipV)
                    let reopened = geometry.committedCrop(geometry.fittedToViewport(savedDraft,
                        in: geometry.frameBounds(in: CGSize(width: 390, height: 590))))
                    require(close(reopened.minX, committed.minX) && close(reopened.minY, committed.minY) &&
                            close(reopened.width, committed.width) && close(reopened.height, committed.height),
                            "opening and saving the crop changed its region")
                }
            }
        }
        let geometry = CropGeometry(sourceWidth: width, sourceHeight: height, turns: 0, angle: 0)
        var full = CropDraft.fullFrame
        full.pan = CGSize(width: 0.3, height: -0.3)
        full.pan = geometry.clampedPan(full)
        require(close(full.pan.width, 0) && close(full.pan.height, 0) && close(geometry.committedCrop(full).width, 1),
                "dragging a full frame at 1× accidentally zoomed the picture")

        let anchor = CGPoint(x: 0.31, y: 0.73)
        let magnified = geometry.magnified(.fullFrame, magnification: 1.75, anchor: anchor)
        let anchored = geometry.sourcePoint(anchor, draft: magnified)
        require(close(anchored.x, anchor.x) && close(anchored.y, anchor.y),
                "pinch at a valid anchor shifted the photo under the fingers")

        let minimum = CGSize(width: 44/400.0, height: 44/(400.0/1.5))
        let ratio = (4.0/5)/1.5
        var locked = CropDraft(frame: CropGeometry.unit, ratio: .fourFive)
        locked.frame = geometry.fittedFrame(normalizedRatio: ratio, draft: locked, in: CropGeometry.unit)
        let smallest = geometry.dragged(locked, handle: .bottomRight, delta: CGSize(width: -1, height: -1),
                                       minimum: minimum, in: CropGeometry.unit)
        require(close(smallest.width/smallest.height, ratio), "minimum-size corner drag broke aspect lock")
        require(smallest.width+1e-9 >= minimum.width && smallest.height+1e-9 >= minimum.height,
                "corner drag ignored the minimum touch size")
        let extreme = geometry.fittedFrame(normalizedRatio: 99/1.5, draft: .fullFrame, in: CropGeometry.unit)
        require(close(extreme.width/extreme.height, 99/1.5), "extreme custom ratio did not fit within the canvas")
        let restored = MobileGeometry.aspect(CropRatio.custom.stored(aspect: 1.0/99))
        require(restored.map { close($0, 1.0/99, 0.000000000001) } == true, "custom ratio changed during persistence")
        print("Crop editor PASS: 48 draft/output mappings with real bounds, reopen round trips, 1× pan and ratio constraints")
    }

    private static func rotatedCrossAspectCropsReachTheSourceEdges() {
        let viewport = CGSize(width: 390, height: 590)
        for (width, height, ratio) in [(6000, 4000, CropRatio.twoThree), (4000, 6000, .threeTwo)] {
            for angle in [-15.9, 15.9] {
                let unrotated = CropGeometry(sourceWidth: width, sourceHeight: height, turns: 0, angle: 0)
                let geometry = CropGeometry(sourceWidth: width, sourceHeight: height, turns: 0, angle: angle)
                let bounds = geometry.frameBounds(in: viewport)
                var draft = CropDraft(frame: CropGeometry.unit, ratio: ratio, angle: angle)
                let aspect = ratio.value!
                let normalizedRatio = aspect/geometry.turnedAspect
                draft.frame = unrotated.fittedFrame(normalizedRatio: normalizedRatio, draft: draft, in: CropGeometry.unit)
                let previous = draft.frame
                let horizontal = width < height
                draft.frame = geometry.dragged(draft, handle: horizontal ? .right : .bottom,
                    delta: CGSize(width: 1, height: 1), minimum: CGSize(width: 0.05, height: 0.05), in: bounds)
                require((horizontal ? draft.frame.width : draft.frame.height) > 1.05,
                        "a cross-aspect handle stopped at the inscribed canvas")
                require(close(horizontal ? draft.frame.minX : draft.frame.minY, horizontal ? previous.minX : previous.minY),
                        "resizing moved the opposite edge")
                require(geometry.frameInsideImage(draft), "cross-aspect handle reached outside the photo")

                draft.frame = CropGeometry.unit
                draft.frame = geometry.fittedFrame(normalizedRatio: normalizedRatio, draft: draft, in: bounds)
                let radians = angle*Double.pi/180
                let c = abs(cos(radians)), s = abs(sin(radians))
                let maxHeight = min(Double(width)/(c*aspect+s), Double(height)/(s*aspect+c))
                let crop = geometry.committedCrop(draft)
                let plan = MobileGeometry.plan(width: width, height: height, crop: crop, aspect: aspect, rotationDegrees: angle)
                require(abs(Double(plan.height)-maxHeight) <= 0.5 && abs(Double(plan.width)-maxHeight*aspect) <= 0.5,
                        "output clipped a valid crop beyond the inscribed canvas")
                let reopened = geometry.fittedToViewport(CropDraft(frame: plan.cropRect, ratio: ratio, angle: angle), in: bounds)
                require(reopened.frame.width > 1 || reopened.frame.height > 1, "reopening lost the expanded frame")
                require(geometry.frameInsideImage(reopened), "the expanded crop exposed a source edge")
                let straight = unrotated.constrained(reopened, in: unrotated.frameBounds(in: viewport))
                require(unrotated.frameInsideImage(straight) && close(straight.frame.width/straight.frame.height, normalizedRatio),
                        "straightening an expanded crop lost its locked ratio or coverage")
            }
        }
        print("Rotated crop PASS: both aspect directions at ±15.9°, expanded handles, source coverage, exact output and reopen")
    }
}
#endif
