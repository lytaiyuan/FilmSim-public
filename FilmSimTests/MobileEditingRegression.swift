// swiftc -D EDITING_REGRESSION -parse-as-library \
//   'FilmSim/Model/MobileExposure.swift' \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSimTests/MobileEditingRegression.swift' -o /tmp/filmsim-editing-check
// /tmp/filmsim-editing-check
#if EDITING_REGRESSION
import Foundation
import CoreGraphics

private struct EditingFailure: Error { let message: String }
private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw EditingFailure(message: message) }
}
private func close(_ a: Double, _ b: Double) -> Bool { abs(a-b) < 0.000001 }

@main enum MobileEditingRegression {
    static func main() throws {
        var source = MobileEdit()
        source.edgeEnabled = true; source.edgeFrame = 8; source.edgeMode = "filed"
        source.edgeGate = "eared"; source.edgeCameraSeed = 31; source.edgeFrameSeed = 97
        source.edgeFog = 2.75; source.edgeLeaks = 1.5; source.edgeCarrier = "open"
        source.edgeGateOrientation = "portrait"
        source.edgeCropX = 0.2; source.edgeCropY = 0.1; source.edgeCropWidth = 0.4; source.edgeCropHeight = 0.6
        source.edgeRotationDegrees = -13.25; source.edgeQuarterTurns = 3
        source.edgeFlipHorizontal = true; source.edgeFlipVertical = true
        source.cropAspect = "free"; source.cropX = 0.3; source.cropY = 0.2
        source.cropWidth = 0.5; source.cropHeight = 0.4; source.rotationDegrees = 17.5
        source.quarterTurns = 1; source.flipHorizontal = true; source.flipVertical = true
        let data = try JSONEncoder().encode(source)
        let restored = try JSONDecoder().decode(MobileEdit.self, from: data)
        try check(restored == source, "geometry/edge values failed round trip")
        var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let added = ["edgeMode","edgeGate","edgeCameraSeed","edgeFrameSeed","edgeFog","edgeLeaks","edgeCarrier",
            "edgeGateOrientation","edgeCropX","edgeCropY","edgeCropWidth","edgeCropHeight","edgeRotationDegrees",
            "edgeQuarterTurns","edgeFlipHorizontal","edgeFlipVertical","cropX","cropY","cropWidth","cropHeight","rotationDegrees"]
        for key in added { legacy.removeValue(forKey: key) }
        legacy["cropAspect"] = "1:1"
        let migrated = try JSONDecoder().decode(MobileEdit.self, from: JSONSerialization.data(withJSONObject: legacy))
        try check(migrated.edgeFrameSeed == 8 && migrated.edgeCameraSeed == 1 && migrated.edgeFog == 1 && migrated.edgeLeaks == 0,
                  "old photo's seeded film appearance changed during migration")
        try check(migrated.cropX == 0 && migrated.cropWidth == 1 && migrated.rotationDegrees == 0 && migrated.quarterTurns == 1,
                  "legacy geometry fields were lost")
        var target = MobileEdit(); target.paste(source, groups: [.edge])
        try check(target.gateFramingEdit.cropX == source.edgeCropX && target.edgeFrameSeed == 97 && target.edgeFog == 2.75,
                  "batch edge copy omitted framing/seed/light")
        try check(target.cropX == 0 && target.rotationDegrees == 0, "edge copy changed output crop")
        var cropTarget = MobileEdit(); cropTarget.paste(source, groups: [.crop])
        try check(cropTarget.cropAspect == source.cropAspect && cropTarget.cropX == source.cropX &&
                  cropTarget.cropY == source.cropY && cropTarget.cropWidth == source.cropWidth &&
                  cropTarget.cropHeight == source.cropHeight && cropTarget.rotationDegrees == source.rotationDegrees &&
                  cropTarget.quarterTurns == source.quarterTurns && cropTarget.flipHorizontal == source.flipHorizontal &&
                  cropTarget.flipVertical == source.flipVertical,
                  "batch crop copy omitted finished geometry")
        try check(!cropTarget.edgeEnabled && cropTarget.edgeCropWidth == 1, "crop copy changed gate framing")
        let cropSource = source.withoutOutputGeometry
        try check(cropSource.edgeEnabled && cropSource.gateFramingEdit == source.gateFramingEdit,
                  "opening the finished crop reset stored film-gate framing")
        try check(cropSource.cropX == 0 && cropSource.cropWidth == 1 && cropSource.rotationDegrees == 0 &&
                  cropSource.quarterTurns == 0 && !cropSource.flipHorizontal && !cropSource.flipVertical,
                  "finished crop source retained output geometry")
        try check(cropSource.orientedGateAspect(turnedPortrait: false) == 2.0/3,
                  "forced portrait gate did not override a landscape frame")
        let wire = try JSONSerialization.jsonObject(with: Data(source.wire(capturedAt: nil, catalog: [], filmExposureEV: MobileExposure.rawDefaultEV).utf8)) as! [String: Any]
        for (key, expected) in ["overscan_fog":2.75, "overscan_leaks":1.5,
                                "overscan_camera_seed":31.0, "overscan_frame_seed":97.0, "overscan_frame_number":8.0] {
            try check((wire[key] as? NSNumber)?.doubleValue == expected, "film edge wire did not receive \(key)")
        }
        try check(wire["overscan_gate"] as? String == "eared" && wire["overscan_mode"] as? String == "filed" &&
                  wire["overscan_carrier"] as? String == "open", "gate/scan controls are disconnected from wire")

        print("PASS editing: legacy migration, crop source, edge wire, scoped batch copy")
    }
}
#endif
