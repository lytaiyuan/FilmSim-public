// Foundation-only production-wire gate, from the repository root:
// xcrun swiftc -D FILM_EDGE_TEXT_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-edge-text-cache -warnings-as-errors \
//   'FilmSim/Model/MobileExposure.swift' \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSimTests/MobileFilmEdgeTextRegression.swift' \
//   -o /tmp/filmsim-edge-text-check
// /tmp/filmsim-edge-text-check
#if FILM_EDGE_TEXT_REGRESSION
import Foundation

private struct EdgeTextFailure: Error { let message: String }
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw EdgeTextFailure(message: message) }
}

@main private enum MobileFilmEdgeTextRegression {
    static func main() {
        do { try run(); print("PASS film edge text: production wire, stock/gauge names, fallback, off and missing stock") }
        catch { print("FAIL film edge text:", (error as? EdgeTextFailure)?.message ?? String(describing: error)); exit(1) }
    }

    static func run() throws {
        func stock(_ id: String, _ name: String) -> MobileStock {
            MobileStock(id: id, name: name, isFilm: true, isMonochrome: false,
                        isPositive: false, targetPrint: nil)
        }
        func wire(_ id: String, _ name: String, _ format: String = "135_full", enabled: Bool = true,
                  includeStock: Bool = true) throws -> [String: Any] {
            var edit = MobileEdit(); edit.filmStock = id; edit.edgeEnabled = enabled; edit.edgeFormat = format
            let json = try edit.wire(capturedAt: nil, catalog: includeStock ? [stock(id, name)] : [], filmExposureEV: MobileExposure.rawDefaultEV)
            return try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        }
        let cine = try wire("cinestill_800t", "CineStill 800T")
        try require(cine["overscan_edge_text"] as? String == "CINESTILL 800T", "CineStill edge name never reached the engine")
        for format in ["135_half", "135_xpan", "120_645", "120_6x6", "120_6x7", "120_6x8", "120_6x9", "120_6x12", "120_6x17"] {
            let output = try wire("cinestill_800t", "CineStill 800T", format)
            try require(output["overscan_edge_text"] as? String == "CINESTILL 800T", "CineStill name missing for \(format)")
        }
        for (id, name, small, medium) in [
            ("kodak_gold_200", "Kodak Gold 200", "KODAK GB 200-7", "KODAK 200"),
            ("kodak_portra_800_push1", "Kodak Portra 800 (Push 1)", "KODAK PORTRA 800-3", "KODAK PORTRA 800"),
            ("fujifilm_xtra_400", "Fujifilm X-Tra 400", "S-400", "FUJI S-400"),
            ("fujifilm_pro_400h", "Fujifilm Pro 400H", "PRO400H", "FUJI PRO400H"),
            ("kodak_tri_x_400", "Kodak Tri-X 400", "KODAK 400TX", "KODAK 400TX"),
            ("ilford_hp5_plus_400", "Ilford HP5 Plus 400", "ILFORD HP5 PLUS", "ILFORD HP5 PLUS")
        ] {
            let smallWire = try wire(id, name)
            let halfWire = try wire(id, name, "135_half")
            let panoramicWire = try wire(id, name, "135_xpan")
            let mediumWire = try wire(id, name, "120_6x6")
            try require(smallWire["overscan_edge_text"] as? String == small, "Wrong 135 edge name for \(id)")
            try require(halfWire["overscan_edge_text"] as? String == small && panoramicWire["overscan_edge_text"] as? String == small,
                        "Half-frame/XPan used 120 naming for \(id)")
            try require(mediumWire["overscan_edge_text"] as? String == medium, "Wrong 120 edge name for \(id)")
        }
        let fallback = try wire("kodak_portra_400", "Kodak Portra 400 (Push 1)")
        try require(fallback["overscan_edge_text"] as? String == "KODAK PORTRA 400", "Fallback retained parentheses or omitted the name")
        let off = try wire("cinestill_800t", "CineStill 800T", enabled: false)
        try require(off["overscan_edge_text"] == nil, "Disabled edge emitted exposure text")
        let missing = try wire("unknown", "", includeStock: false)
        try require(missing["overscan_edge_text"] as? String == "", "Missing stock invented an edge name")
    }
}
#endif
