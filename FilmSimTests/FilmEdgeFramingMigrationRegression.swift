// CPU-only gate, using the production model/geometry:
// xcrun swiftc -D FILM_EDGE_FRAMING_MIGRATION_REGRESSION \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Model/MobileGeometry.swift' \
//   'FilmSimTests/FilmEdgeFramingMigrationRegression.swift' \
//   -module-cache-path /tmp/FilmSimGeometryModuleCache -o /tmp/filmsim-edge-framing-migration
// /tmp/filmsim-edge-framing-migration
#if FILM_EDGE_FRAMING_MIGRATION_REGRESSION
import Foundation
import CoreGraphics

private func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { print("FAIL edge migration:",message); exit(1) }
}
private func same(_ a: Double, _ b: Double) -> Bool { abs(a-b) < 0.0000000001 }

@main enum FilmEdgeFramingMigrationRegression {
    static func main() {
        var screenshot = MobileEdit()
        screenshot.cropX = 0.09278350515463923; screenshot.cropY = 0.109106529209622
        screenshot.cropWidth = 0.79495990836197; screenshot.cropHeight = screenshot.cropWidth
        screenshot.postExposure = 0.37; screenshot.edgeFog = 1.7
        screenshot.edgeCropX = 0.3; screenshot.edgeCropWidth = 0.4
        let migrated = MobileGeometry.enablingFilmEdge(edit:screenshot,sourceWidth:6048,sourceHeight:8064)
        require(migrated.edgeEnabled && same(migrated.edgeCropX,screenshot.cropX) && same(migrated.edgeCropY,screenshot.cropY) &&
            same(migrated.edgeCropWidth,screenshot.cropWidth) && same(migrated.edgeCropHeight,screenshot.cropHeight),
            "actual portrait screenshot crop must become source framing")
        require(migrated.edgeGateOrientation == "portrait", "portrait visible direction must survive")
        require(migrated.postExposure == screenshot.postExposure && migrated.edgeFog == screenshot.edgeFog,
                "non-geometric settings changed")
        let film = MobileGeometry.plan(width:7786,height:8430,edit:migrated,longEdge:nil)
        require(film.width == 7786 && film.height == 8430 && film.sourceFromOutput.isIdentity,
                "new film canvas must remain complete, including both perforation rows and codes")
        let sourceBefore = MobileGeometry.plan(width:6048,height:8064,edit:screenshot,longEdge:nil)
        let sourceAfter = MobileGeometry.plan(width:6048,height:8064,edit:migrated.gateFramingEdit,longEdge:nil)
        require(sourceBefore.width == sourceAfter.width && sourceBefore.height == sourceAfter.height &&
                sourceBefore.sourceFromOutput == sourceAfter.sourceFromOutput,"visible source selection was lost")

        for aspect in ["4:5","16:9","1:1"] { for turns in 0..<4 { for flags in 0..<4 {
            var edit = MobileEdit(); edit.cropAspect = aspect; edit.quarterTurns = turns
            edit.flipHorizontal = flags&1 != 0; edit.flipVertical = flags&2 != 0
            edit.rotationDegrees = turns&1 == 0 ? 13.7 : -21.4
            let plan = MobileGeometry.plan(width:6000,height:4000,edit:edit,longEdge:nil)
            let value = MobileGeometry.enablingFilmEdge(edit:edit,sourceWidth:6000,sourceHeight:4000)
            require(value.edgeCropX == plan.cropRect.minX && value.edgeCropY == plan.cropRect.minY &&
                    value.edgeCropWidth == plan.cropRect.width && value.edgeCropHeight == plan.cropRect.height,
                    "preset's effective crop must migrate, not its unadjusted input rect")
            require(value.edgeQuarterTurns == turns && value.edgeRotationDegrees == edit.rotationDegrees &&
                    value.edgeFlipHorizontal == edit.flipHorizontal && value.edgeFlipVertical == edit.flipVertical,
                    "rotation/flip intent was discarded")
            require(value.cropAspect == "original" && value.cropX == 0 && value.cropY == 0 && value.cropWidth == 1 &&
                    value.cropHeight == 1 && value.quarterTurns == 0 && value.rotationDegrees == 0 &&
                    !value.flipHorizontal && !value.flipVertical,"post geometry was not reset")
        } } }

        var oldSource = MobileEdit(); oldSource.edgeCropX = 0.17; oldSource.edgeCropY = 0.23
        oldSource.edgeCropWidth = 0.6; oldSource.edgeCropHeight = 0.5; oldSource.edgeRotationDegrees = 12
        oldSource.edgeQuarterTurns = 3; oldSource.edgeFlipHorizontal = true; oldSource.edgeGateOrientation = "portrait"
        var expected = oldSource; expected.edgeEnabled = true
        require(MobileGeometry.enablingFilmEdge(edit:oldSource,sourceWidth:6000,sourceHeight:4000) == expected,
                "off/on without post edits must restore existing source framing")
        oldSource.cropAspect = "free"; expected = oldSource; expected.edgeEnabled = true
        require(MobileGeometry.enablingFilmEdge(edit:oldSource,sourceWidth:6000,sourceHeight:4000) == expected,
                "full free canvas is still identity")
        var alreadyEnabled = screenshot; alreadyEnabled.edgeEnabled = true
        require(MobileGeometry.enablingFilmEdge(edit:alreadyEnabled,sourceWidth:6048,sourceHeight:8064) == alreadyEnabled,
                "intentional post crop on an already enabled edge must not migrate again")
        print("Film-edge migration PASS: actual portrait crop, effective presets, turns/flips, hidden-source restore and already-enabled preservation")
    }
}
#endif
