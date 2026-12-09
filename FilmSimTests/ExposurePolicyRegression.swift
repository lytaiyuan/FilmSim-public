// Standalone gate for the product's one exposure policy: every render states
// the calibrated pre-film exposure for its source kind, and the engine never
// meters during a develop. From the repository root:
//
// swiftc -swift-version 5 -module-cache-path /tmp/FilmSimExposureCache \
//   FilmSim/Model/MobileExposure.swift FilmSim/Model/MobileSeal.swift \
//   FilmSim/Model/MobileFrameCatalog.swift FilmSim/Model/MobileFrameText.swift \
//   FilmSim/Model/MobileFrameLayout.swift FilmSim/Model/MobileFrameSettings.swift \
//   FilmSim/Model/MobileEdit.swift FilmSimTests/ExposurePolicyRegression.swift \
//   -o /tmp/filmsim-exposure-policy
// /tmp/filmsim-exposure-policy
import Foundation

private enum Failure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case let .failed(text): text } }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw Failure.failed(message) }
}

@main
enum ExposurePolicyRegression {
    static func wireObject(_ edit: MobileEdit, filmExposureEV: Double) throws -> [String: Any] {
        let text = try edit.wire(capturedAt: nil, catalog: [], filmExposureEV: filmExposureEV)
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw Failure.failed("wire is not a JSON object")
        }
        return object
    }

    static func main() throws {
        // 1. One calibrated constant per source kind. The RAW value is the
        //    measured film/print calibration, not a per-photo meter result.
        guard MobileExposure.rawDefaultEV == 1.3,
              MobileExposure.encodedDefaultEV == 0.4 else {
            throw Failure.failed("source-kind exposure defaults changed")
        }
        guard MobileExposure.defaultEV(isRAW: true) == 1.3,
              MobileExposure.defaultEV(isRAW: false) == 0.4 else {
            throw Failure.failed("defaultEV does not follow the source kind")
        }

        // 2. Every develop states the exposure explicitly and never asks the
        //    engine to meter: that is what makes the policy one path.
        var edit = MobileEdit()
        for (isRAW, expected) in [(true, 1.3), (false, 0.4)] {
            let wire = try wireObject(edit, filmExposureEV: MobileExposure.defaultEV(isRAW: isRAW))
            guard (wire["auto_exposure"] as? Bool) == false else {
                throw Failure.failed("develop must not request engine metering")
            }
            guard let ev = wire["film_exposure_ev"] as? Double, ev == expected else {
                throw Failure.failed("develop did not state the calibrated exposure")
            }
            guard wire["auto_exposure_method"] == nil else {
                throw Failure.failed("develop still sends the removed metering choice")
            }
        }

        // 3. A library record written before this policy still decodes: the
        //    old metering keys are ignored and the calibrated default applies.
        let old = Data(#"{"filmStock":"kodak_portra_400","printStock":"kodak_portra_endura","autoExposureMethod":"protect_highlights","filmExposure":-1.5,"grainActive":true,"glareActive":true,"cameraAsShot":true}"#.utf8)
        let decoded = try JSONDecoder().decode(MobileEdit.self, from: old)
        guard decoded.filmExposure == -1.5, decoded.filmStock == "kodak_portra_400" else {
            throw Failure.failed("old library record did not decode")
        }
        let oldWire = try wireObject(decoded, filmExposureEV: MobileExposure.defaultEV(isRAW: true))
        guard (oldWire["auto_exposure"] as? Bool) == false,
              (oldWire["film_exposure_ev"] as? Double) == 1.3 else {
            throw Failure.failed("old record did not take the calibrated exposure")
        }

        // 4. Film exposure compensation survives round-tripping.
        edit.filmExposure = -2.25
        let encoded = try JSONEncoder().encode(edit)
        let roundTripped = try JSONDecoder().decode(MobileEdit.self, from: encoded)
        guard roundTripped.filmExposure == -2.25 else {
            throw Failure.failed("film exposure compensation did not round-trip")
        }

        print("Exposure policy regression passed")
    }
}
