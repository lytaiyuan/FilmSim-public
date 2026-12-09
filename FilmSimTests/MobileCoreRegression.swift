// CPU-only regression gate. From the repository root (no Metal/XCTest needed):
//
// clang++ -std=c++20 -O0 -Iengine/include -Iengine/src -Iengine/src/core \
//   engine/tests/dump_json.cpp engine/src/core/*.cpp -o /tmp/spektra-mobile-schema
// /tmp/spektra-mobile-schema engine/resources > /tmp/spektra-mobile-schema.json
// swiftc -swift-version 5 -module-cache-path /tmp/SpektraCoreSwiftCache \
//   'FilmSim/Model/MobileExposure.swift' \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Rendering/MobileMemoryPolicy.swift' \
//   'FilmSim/Storage/MobileLibrary.swift' \
//   'FilmSim/Storage/MobileLibraryDeletion.swift' \
//   'FilmSim/Storage/MobileCaptureStore.swift' \
//   'FilmSim/Storage/MobileThumbnailStore.swift' \
//   'FilmSim/Storage/MobilePhotoLibrarySaver.swift' \
//   'FilmSimTests/MobileCoreRegression.swift' \
//   -o /tmp/spektra-mobile-core
// /tmp/spektra-mobile-core /tmp/spektra-mobile-schema.json
//
// Compiles the real production models, not test copies. The schema comes from
// the current C++ source rather than a second list of wire keys in this test.
import Foundation
import CoreFoundation

private enum RegressionFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let text): text } }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw RegressionFailure.failed(message) }
}

private func object(_ edit: MobileEdit, date: Date?, catalog: [MobileStock], striped: Bool = false) throws -> [String: Any] {
    let json = try edit.wire(capturedAt: date, catalog: catalog, striped: striped,
                            filmExposureEV: MobileExposure.rawDefaultEV)
    guard let result = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
        throw RegressionFailure.failed("wire is not an object")
    }
    return result
}

private let catalog = [
    MobileStock(id: "kodak_portra_400", name: "Portra 400", isFilm: true, isMonochrome: false, isPositive: false, targetPrint: nil),
    MobileStock(id: "kodak_tri_x_400", name: "Tri-X 400", isFilm: true, isMonochrome: true, isPositive: false, targetPrint: "ilford_multigrade_iv_rc"),
    MobileStock(id: "fujifilm_provia_100f", name: "Provia 100F", isFilm: true, isMonochrome: false, isPositive: true, targetPrint: nil)
]

private func curves() throws {
    for channel in CurveChannel.allCases {
        for index in 0...2048 {
            let x = Double(index) / 2048
            let y = ToneCurves.identity.sample(channel, at: x)
            try expect(y.isFinite && abs(y - x) < 1e-12, "identity curve moved \(channel) at \(x)")
        }
    }
    let monotone: [[CurvePoint]] = [
        [.init(x: 0, y: 0.1), .init(x: 0.1, y: 0.11), .init(x: 0.4, y: 0.7), .init(x: 1, y: 0.9)],
        [.init(x: 0, y: 1), .init(x: 0.1, y: 0.9), .init(x: 0.6, y: 0.1), .init(x: 1, y: 0)],
        [.init(x: 0, y: 0.3), .init(x: 0.3, y: 0.3), .init(x: 0.8, y: 0.3), .init(x: 1, y: 0.3)]
    ]
    for points in monotone {
        let increasing = points.last!.y >= points.first!.y
        var previous = ToneCurves.sample(points: points, at: 0)
        for index in 1...4096 {
            let value = ToneCurves.sample(points: points, at: Double(index) / 4096)
            try expect(value.isFinite && value >= 0 && value <= 1, "curve escaped its finite output range")
            try expect(increasing ? value >= previous - 1e-12 : value <= previous + 1e-12,
                       "shape-preserving interpolation introduced a reversal")
            previous = value
        }
    }
    let malformed: [[CurvePoint]] = [[], [.init(x: 0.5, y: 0.7)],
        [.init(x: .nan, y: 0), .init(x: 1, y: .infinity)],
        [.init(x: 1, y: 1), .init(x: 0.5, y: 0.6), .init(x: 0.5, y: 0.2),
         .init(x: 0.500000001, y: 0.4), .init(x: 0, y: 0)]]
    for points in malformed {
        for index in -10...110 {
            let value = ToneCurves.sample(points: points, at: Double(index) / 100)
            try expect(value.isFinite && value >= 0 && value <= 1, "invalid/duplicate control points produced NaN")
        }
    }
}

private func pasteAndDates() throws -> [[String: Any]] {
    var source = MobileEdit()
    source.filmStock = "kodak_tri_x_400"; source.printStock = "ilford_multigrade_iv_rc"
    source.filmExposure = 2; source.autoExposureMethod = "protect_highlights"
    source.cameraTemperature = 2800; source.cameraTint = -20; source.cameraAsShot = false
    source.edgeEnabled = false; source.edgeFrame = 99; source.edgeFormat = "135_xpan"
    source.dateEnabled = false; source.dateUseShot = false; source.dateStyle = "dots"
    source.dateDate = Date(timeIntervalSince1970: 0); source.dateLeft = true
    source.cropAspect = "1:1"; source.quarterTurns = 3; source.flipHorizontal = true
    source.postExposure = 0.7; source.saturation = 0.2; source.vignette = 0.3; source.curves = .soft
    let dates = [Date(timeIntervalSince1970: 1_600_000_000), Date(timeIntervalSince1970: 1_700_000_000)]
    var outputs: [[String: Any]] = []
    for (index, date) in dates.enumerated() {
        var edit = MobileEdit()
        edit.cameraTemperature = 6200; edit.cameraTint = 13; edit.cameraAsShot = true
        edit.filmExposure = -0.3; edit.autoExposureMethod = "center"
        edit.edgeEnabled = true; edit.edgeFrame = index + 2; edit.edgeFormat = "120_645"
        edit.edgeHoles = false; edit.dateEnabled = true; edit.dateUseShot = true
        edit.dateDate = Date(timeIntervalSince1970: 123); edit.dateStyle = "dmy"; edit.dateSize = 0.05
        edit.cropAspect = "4:5"; edit.quarterTurns = 1; edit.flipVertical = true
        let before = edit
        var photo = MobilePhoto(id: UUID(), filename: "target-\(index).NEF", relativeSource: "Originals/target-\(index).nef",
                                width: 4000, height: 6000, isRAW: true, edit: edit, capturedAt: date)
        photo.edit.paste(source, groups: EditGroup.defaults)
        let after = photo.edit
        try expect(after.cameraTemperature == before.cameraTemperature && after.cameraTint == before.cameraTint &&
                   after.cameraAsShot == before.cameraAsShot && after.filmExposure == before.filmExposure &&
                   after.autoExposureMethod == before.autoExposureMethod, "default paste changed target input settings")
        try expect(after.edgeEnabled == before.edgeEnabled && after.edgeFormat == before.edgeFormat &&
                   after.edgeFrame == before.edgeFrame && after.edgeHoles == before.edgeHoles, "default paste changed target film edge")
        try expect(after.dateEnabled == before.dateEnabled && after.dateUseShot == before.dateUseShot &&
                   after.dateDate == before.dateDate && after.dateStyle == before.dateStyle &&
                   after.dateLeft == before.dateLeft && after.dateSize == before.dateSize, "default paste changed target date back")
        try expect(after.cropAspect == before.cropAspect && after.quarterTurns == before.quarterTurns &&
                   after.flipHorizontal == before.flipHorizontal && after.flipVertical == before.flipVertical,
                   "default paste changed target crop or orientation")
        try expect(after.filmStock == source.filmStock && after.printStock == source.printStock &&
                   after.curves == source.curves && after.postExposure == source.postExposure &&
                   after.saturation == source.saturation && after.vignette == source.vignette,
                   "default paste omitted selected look groups")
        let roundTrip = try JSONDecoder().decode(MobilePhoto.self, from: JSONEncoder().encode(photo))
        try expect(roundTrip == photo && roundTrip.capturedAt == date, "library coding lost per-photo edit/date")
        outputs.append(try object(after, date: photo.capturedAt, catalog: catalog, striped: true))

        // Even an explicit date-group paste keeps 'use shot date' as a rule;
        // it must resolve against each destination instead of freezing source text.
        var shotRule = source; shotRule.dateEnabled = true; shotRule.dateUseShot = true
        photo.edit.paste(shotRule, groups: [.date])
        outputs.append(try object(photo.edit, date: photo.capturedAt, catalog: catalog))
    }
    try expect(outputs[0]["date_imprint_text"] as? String != outputs[2]["date_imprint_text"] as? String,
               "batch date wire reused another target's capture date")
    try expect(outputs[1]["date_imprint_text"] as? String != outputs[3]["date_imprint_text"] as? String,
               "explicit shot-date paste froze the source date")
    return outputs
}

private func budgets() throws {
    let wide = MobileMemoryPolicy.plan(width: 4000, height: 3000, raw: true, edge: false, format: .tiff, available: .max)
    let jpeg = MobileMemoryPolicy.plan(width: 4000, height: 3000, raw: true, edge: false, format: .jpeg, available: .max)
    try expect(wide.requiredBytes == jpeg.requiredBytes, "scanline JPEG should not reserve a full decoded output bitmap")
    let admitted = MobileMemoryPolicy.plan(width: 4000, height: 3000, raw: true, edge: false, format: .tiff, available: wide.requiredBytes)
    let denied = MobileMemoryPolicy.plan(width: 4000, height: 3000, raw: true, edge: false, format: .jpeg, available: wide.requiredBytes-1)
    try MobileMemoryPolicy.require(admitted)
    try expect(!denied.isAdmitted, "insufficient phase budget should be refused")
    do { try MobileMemoryPolicy.require(denied); throw RegressionFailure.failed("insufficient-memory gate did not throw") }
    catch is MobileFailure {}
    let edge = MobileMemoryPolicy.plan(width: 4000, height: 3000, raw: true, edge: true, format: .tiff, available: .max)
    try expect(edge.requiredBytes >= wide.requiredBytes && edge.diskBytes > wide.diskBytes, "film edge expansion was not budgeted")
    let providedDNG = MobileMemoryPolicy.plan(width: 8064, height: 6048, raw: true, edge: true,
        format: .jpeg, available: UInt64(3.2*1_073_741_824))
    try expect(providedDNG.isAdmitted, "48MP disk-backed export still uses the old 11GB estimate")
    // A 48 MP ProRAW preview and its cache package must fit a 4 GB iPhone 12.
    // Measured iPhone 12 decoder peaks: 176 MB at 1536 px, 208 MB for the full
    // frame. The old whole-frame 48 B/px estimate refused both caches and the
    // editor preview.
    let preview48 = MobileMemoryPolicy.plan(width: 1152, height: 1536, raw: true, edge: false,
        format: .tiff, available: 2_036_000_000, originalWidth: 6048, originalHeight: 8064,
        reducedDecode: true)
    try expect(preview48.isAdmitted, "48MP 1536 px preview was refused on a 4GB device budget")
    try expect(preview48.requiredBytes <= 1_050_000_000, "48MP scaled decode kept the whole-frame estimate")
    let reducedExport48 = MobileMemoryPolicy.plan(width: 4096, height: 3072, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000, originalWidth: 6048, originalHeight: 8064,
        reducedDecode: true)
    try expect(reducedExport48.isAdmitted, "48MP 4096 px export was refused on a 4GB device budget")
    let full48 = MobileMemoryPolicy.plan(width: 6048, height: 8064, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000, originalWidth: 6048, originalHeight: 8064,
        fileBackedExport: true)
    try expect(full48.isAdmitted, "48MP full-resolution export was refused on a 4GB device budget")
    let full48Unreduced = MobileMemoryPolicy.plan(width: 6048, height: 8064, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000)
    try expect(!full48Unreduced.isAdmitted, "unreduced 48MP export lost its whole-frame budget")
    let full60 = MobileMemoryPolicy.plan(width: 9504, height: 6336, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000, originalWidth: 9504, originalHeight: 6336,
        fileBackedExport: true)
    try expect(full60.isAdmitted, "60MP full-resolution export was refused on a 4GB device budget")
    let full102 = MobileMemoryPolicy.plan(width: 11648, height: 8736, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000, originalWidth: 11648, originalHeight: 8736,
        fileBackedExport: true)
    try expect(!full102.isAdmitted, "102MP full export was admitted on a 4GB device budget")
    let full102Wide = MobileMemoryPolicy.plan(width: 11648, height: 8736, raw: true, edge: false,
        format: .jpeg, available: UInt64(3.28*1_073_741_824), originalWidth: 11648, originalHeight: 8736,
        fileBackedExport: true)
    try expect(full102Wide.isAdmitted, "102MP full export was refused on a 3.28 GiB budget")
    let preview102 = MobileMemoryPolicy.plan(width: 1536, height: 1153, raw: true, edge: false,
        format: .tiff, available: 2_036_000_000, originalWidth: 11648, originalHeight: 8736,
        reducedDecode: true)
    try expect(preview102.isAdmitted, "102MP 1536 px preview was refused on a 4GB device budget")
    let export4096_102 = MobileMemoryPolicy.plan(width: 4096, height: 3072, raw: true, edge: false,
        format: .jpeg, available: 2_036_000_000, originalWidth: 11648, originalHeight: 8736,
        reducedDecode: true)
    try expect(export4096_102.isAdmitted, "102MP 4096 px export was refused on a 4GB device budget")
    let small = MobileMemoryPolicy.plan(width: 1024, height: 768, raw: true, edge: false, format: .tiff, available: .max)
    let retainedDecode = MobileMemoryPolicy.plan(width: 1024, height: 768, raw: true, edge: false, format: .tiff,
                                                available: .max, originalWidth: 8000, originalHeight: 6000,
                                                reducedDecode: true)
    try expect(retainedDecode.requiredBytes > small.requiredBytes && retainedDecode.diskBytes == small.diskBytes,
               "reduced export lost its scaled RAW decode budget")
    let zero = MobileMemoryPolicy.plan(width: 0, height: 3000, raw: false, edge: false, format: .tiff, available: 1 << 30)
    try expect(!zero.isAdmitted, "zero-width plan was admitted")
    let overflow = MobileMemoryPolicy.plan(width: Int.max, height: Int.max, raw: true, edge: true, format: .jpeg, available: .max)
    try expect(!overflow.isAdmitted, "invalid/overflow sentinel was admitted with UInt64.max available")
    let negative = MobileMemoryPolicy.plan(width: -1, height: 1, raw: false, edge: false, format: .png, available: .max)
    try expect(!negative.isAdmitted, "negative dimension was admitted")
}

private func schema(_ wires: [[String: Any]], path: String) throws {
    guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any],
          let schema = root["schema"] as? [String: Any], let fields = schema["fields"] as? [[String: Any]] else {
        throw RegressionFailure.failed("expected dump_json output with schema.fields")
    }
    var byName: [String: [String: Any]] = [:]
    for field in fields { if let name = field["name"] as? String { byName[name] = field } }
    for wire in wires {
        for (name, value) in wire {
            guard let field = byName[name], let type = field["type"] as? String else {
                throw RegressionFailure.failed("unknown engine wire key: \(name)")
            }
            if type == "str" { try expect(value is String, "wire string type mismatch: \(name)") }
            else {
                guard let number = value as? NSNumber else { throw RegressionFailure.failed("wire numeric/bool type mismatch: \(name)") }
                let boolean = CFGetTypeID(number) == CFBooleanGetTypeID()
                try expect(type == "bool" ? boolean : !boolean, "JSON bool/number mismatch: \(name)")
                if type == "int" { try expect(number.doubleValue.rounded() == number.doubleValue, "nonintegral wire integer: \(name)") }
                if type != "bool" { try expect(number.doubleValue.isFinite, "nonfinite wire number: \(name)") }
                if let range = field["range"] as? [Double], range.count == 2 {
                    try expect(number.doubleValue >= range[0] && number.doubleValue <= range[1], "wire value outside engine range: \(name)")
                }
            }
        }
    }
}

@main enum MobileCoreRegression {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw RegressionFailure.failed("usage: spektra-mobile-core /tmp/spektra-mobile-schema.json")
        }
        try curves()
        print("PASS curves: identity, monotonicity, invalid and duplicate points")
        var wires = try pasteAndDates()
        wires.append(try object(MobileEdit(), date: nil, catalog: catalog, striped: true))
        var positive = MobileEdit(); positive.filmStock = "fujifilm_provia_100f"
        let positiveWire = try object(positive, date: nil, catalog: catalog)
        try expect(positiveWire["scan_film"] as? Bool == true, "positive film was not scanned directly")
        wires.append(positiveWire)
        try schema(wires, path: CommandLine.arguments[1])
        print("PASS batch copy, per-photo dates, library coding and current C++ schema")
        try budgets()
        print("PASS memory: TIFF/JPEG admission, rejection, expansion and overflow")
    }
}
