import Foundation

struct CurvePoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

enum CurveChannel: String, CaseIterable, Identifiable, Sendable {
    case rgb, red, green, blue
    var id: String { rawValue }
}

struct ToneCurves: Codable, Equatable, Sendable {
    var rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var red = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var green = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var blue = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    static let identity = ToneCurves()
    static var soft: ToneCurves {
        var value = Self()
        value.rgb = [.init(x: 0, y: 0), .init(x: 0.25, y: 0.20), .init(x: 0.75, y: 0.80), .init(x: 1, y: 1)]
        return value
    }
    static var fade: ToneCurves {
        var value = Self()
        value.rgb = [.init(x: 0, y: 0.08), .init(x: 0.3, y: 0.29), .init(x: 0.75, y: 0.77), .init(x: 1, y: 0.96)]
        return value
    }
    subscript(_ channel: CurveChannel) -> [CurvePoint] {
        get { switch channel { case .rgb: rgb; case .red: red; case .green: green; case .blue: blue } }
        set { switch channel { case .rgb: rgb = newValue; case .red: red = newValue; case .green: green = newValue; case .blue: blue = newValue } }
    }
    func sample(_ channel: CurveChannel, at x: Double) -> Double { Self.sample(points: self[channel], at: x) }

    /// Shape-preserving Hermite interpolation. The canvas and export build the same LUT.
    static func sample(points: [CurvePoint], at x: Double) -> Double {
        let sorted = points.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
        var p: [CurvePoint] = []
        for v in sorted where p.last.map({ v.x - $0.x > 0.00001 }) ?? true { p.append(v) }
        guard p.count > 1 else { return min(1, max(0, x)) }
        if x <= p[0].x { return min(1, max(0, p[0].y)) }
        if x >= p.last!.x { return min(1, max(0, p.last!.y)) }
        let h = (0..<p.count-1).map { p[$0+1].x - p[$0].x }
        let d = (0..<p.count-1).map { (p[$0+1].y - p[$0].y) / h[$0] }
        var m = Array(repeating: 0.0, count: p.count)
        if p.count == 2 { m = [d[0], d[0]] }
        else {
            for i in 1..<p.count-1 where d[i-1] * d[i] > 0 {
                let w1 = 2*h[i]+h[i-1], w2 = h[i]+2*h[i-1]
                m[i] = (w1+w2)/(w1/d[i-1]+w2/d[i])
            }
            func endpoint(_ a: Double, _ b: Double, _ da: Double, _ db: Double) -> Double {
                let v = ((2*a+b)*da-a*db)/(a+b)
                if v*da <= 0 { return 0 }
                return da*db < 0 && abs(v) > abs(3*da) ? 3*da : v
            }
            m[0] = endpoint(h[0], h[1], d[0], d[1])
            let n = h.count
            m[n] = endpoint(h[n-1], h[n-2], d[n-1], d[n-2])
        }
        let i = (0..<h.count).first { x <= p[$0+1].x }!
        let t = (x-p[i].x)/h[i], t2 = t*t, t3 = t*t*t
        return min(1, max(0, (2*t3-3*t2+1)*p[i].y + (t3-2*t2+t)*h[i]*m[i] + (-2*t3+3*t2)*p[i+1].y + (t3-t2)*h[i]*m[i+1]))
    }
}

enum EditGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case film, input, print, edge, date, light, color, curves, crop, effects
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .film: "胶片"; case .input: "输入"; case .print: "印相"; case .edge: "片边"; case .date: "日期后背"
        case .light: "光线"; case .color: "色彩"; case .curves: "曲线"; case .crop: "裁剪与画框"; case .effects: "效果"
        }
    }
    static let defaults: Set<Self> = [.film, .print, .light, .color, .curves, .effects]
}

struct MobileEdit: Codable, Equatable, Sendable {
    var filmStock = "kodak_portra_400"
    var printStock = "kodak_portra_endura"
    /// Legacy content-metering choice, kept only so older library JSON keeps
    /// decoding; the develop path no longer meters.
    var autoExposureMethod = "balanced"
    var filmExposure = 0.0
    var filmFormatMM = 35.0
    var grainActive = true
    var grainAmount = 1.0
    var halationActive = true
    var halationAmount = 1.0
    var glareActive = true
    var glareAmount = 1.0
    var printExposureEV = 0.0
    var filterY = 0.0
    var filterM = 0.0
    var cameraTemperature = 5500.0
    var cameraTint = 0.0
    var cameraAsShot = true
    var edgeEnabled = false
    var edgeFormat = "135_full"
    var edgeHoles = true
    var edgeFrame = 1
    var edgeMode = "strip"
    var edgeGate = "auto"
    var edgeCameraSeed = 1
    var edgeFrameSeed = 1
    var edgeFog = 1.0
    var edgeLeaks = 0.0
    var edgeCarrier = "none"
    var edgeGateOrientation = "auto"
    var edgeCropX = 0.0
    var edgeCropY = 0.0
    var edgeCropWidth = 1.0
    var edgeCropHeight = 1.0
    var edgeRotationDegrees = 0.0
    var edgeQuarterTurns = 0
    var edgeFlipHorizontal = false
    var edgeFlipVertical = false
    var dateEnabled = false
    var dateUseShot = true
    var dateDate = Date()
    var dateStyle = "ymd"
    var dateLeft = false
    var dateSize = 0.03
    var postExposure = 0.0
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var temperature = 0.0
    var tint = 0.0
    var saturation = 0.0
    var vibrance = 0.0
    var vignette = 0.0
    var cropAspect = "original"
    var cropX = 0.0
    var cropY = 0.0
    var cropWidth = 1.0
    var cropHeight = 1.0
    var rotationDegrees = 0.0
    var quarterTurns = 0
    var flipHorizontal = false
    var flipVertical = false
    var curves = ToneCurves.identity
    /// Mount, caption and personal signature. nil means this photo never had a
    /// picture frame; an explicit disabled settings object keeps the user's
    /// choices for re-enabling. Engine wire input and output geometry never
    /// read this value.
    var pictureFrame: MobileFrameSettings?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case filmStock, printStock, autoExposureMethod, filmExposure, filmFormatMM, grainActive, grainAmount
        case halationActive, halationAmount, glareActive, glareAmount, printExposureEV, filterY, filterM
        case cameraTemperature, cameraTint, cameraAsShot, edgeEnabled, edgeFormat, edgeHoles, edgeFrame
        case edgeMode, edgeGate, edgeCameraSeed, edgeFrameSeed, edgeFog, edgeLeaks, edgeCarrier
        case edgeGateOrientation, edgeCropX, edgeCropY, edgeCropWidth, edgeCropHeight, edgeRotationDegrees, edgeQuarterTurns
        case edgeFlipHorizontal, edgeFlipVertical, dateEnabled, dateUseShot, dateDate, dateStyle, dateLeft
        case dateSize, postExposure, contrast, highlights, shadows, temperature, tint
        case saturation, vibrance, vignette, cropAspect, cropX, cropY, cropWidth
        case cropHeight, rotationDegrees, quarterTurns, flipHorizontal, flipVertical, curves
        case pictureFrame
    }

    // Missing fields keep defaults when opening photos saved by older FilmSim builds.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filmStock = try c.decodeIfPresent(String.self, forKey: .filmStock) ?? filmStock
        printStock = try c.decodeIfPresent(String.self, forKey: .printStock) ?? printStock
        autoExposureMethod = try c.decodeIfPresent(String.self, forKey: .autoExposureMethod) ?? autoExposureMethod
        filmExposure = try c.decodeIfPresent(Double.self, forKey: .filmExposure) ?? filmExposure
        filmFormatMM = try c.decodeIfPresent(Double.self, forKey: .filmFormatMM) ?? filmFormatMM
        grainActive = try c.decodeIfPresent(Bool.self, forKey: .grainActive) ?? grainActive
        grainAmount = try c.decodeIfPresent(Double.self, forKey: .grainAmount) ?? grainAmount
        halationActive = try c.decodeIfPresent(Bool.self, forKey: .halationActive) ?? halationActive
        halationAmount = try c.decodeIfPresent(Double.self, forKey: .halationAmount) ?? halationAmount
        glareActive = try c.decodeIfPresent(Bool.self, forKey: .glareActive) ?? glareActive
        glareAmount = try c.decodeIfPresent(Double.self, forKey: .glareAmount) ?? glareAmount
        printExposureEV = try c.decodeIfPresent(Double.self, forKey: .printExposureEV) ?? printExposureEV
        filterY = try c.decodeIfPresent(Double.self, forKey: .filterY) ?? filterY
        filterM = try c.decodeIfPresent(Double.self, forKey: .filterM) ?? filterM
        cameraTemperature = try c.decodeIfPresent(Double.self, forKey: .cameraTemperature) ?? cameraTemperature
        cameraTint = try c.decodeIfPresent(Double.self, forKey: .cameraTint) ?? cameraTint
        cameraAsShot = try c.decodeIfPresent(Bool.self, forKey: .cameraAsShot) ?? cameraAsShot
        edgeEnabled = try c.decodeIfPresent(Bool.self, forKey: .edgeEnabled) ?? edgeEnabled
        edgeFormat = try c.decodeIfPresent(String.self, forKey: .edgeFormat) ?? edgeFormat
        edgeHoles = try c.decodeIfPresent(Bool.self, forKey: .edgeHoles) ?? edgeHoles
        edgeFrame = try c.decodeIfPresent(Int.self, forKey: .edgeFrame) ?? edgeFrame
        edgeMode = try c.decodeIfPresent(String.self, forKey: .edgeMode) ?? edgeMode
        edgeGate = try c.decodeIfPresent(String.self, forKey: .edgeGate) ?? edgeGate
        edgeCameraSeed = try c.decodeIfPresent(Int.self, forKey: .edgeCameraSeed) ?? edgeCameraSeed
        edgeFrameSeed = try c.decodeIfPresent(Int.self, forKey: .edgeFrameSeed) ?? edgeFrameSeed
        edgeFog = try c.decodeIfPresent(Double.self, forKey: .edgeFog) ?? edgeFog
        edgeLeaks = try c.decodeIfPresent(Double.self, forKey: .edgeLeaks) ?? edgeLeaks
        edgeCarrier = try c.decodeIfPresent(String.self, forKey: .edgeCarrier) ?? edgeCarrier
        edgeGateOrientation = try c.decodeIfPresent(String.self, forKey: .edgeGateOrientation) ?? edgeGateOrientation
        edgeCropX = try c.decodeIfPresent(Double.self, forKey: .edgeCropX) ?? edgeCropX
        edgeCropY = try c.decodeIfPresent(Double.self, forKey: .edgeCropY) ?? edgeCropY
        edgeCropWidth = try c.decodeIfPresent(Double.self, forKey: .edgeCropWidth) ?? edgeCropWidth
        edgeCropHeight = try c.decodeIfPresent(Double.self, forKey: .edgeCropHeight) ?? edgeCropHeight
        edgeRotationDegrees = try c.decodeIfPresent(Double.self, forKey: .edgeRotationDegrees) ?? edgeRotationDegrees
        edgeQuarterTurns = try c.decodeIfPresent(Int.self, forKey: .edgeQuarterTurns) ?? edgeQuarterTurns
        edgeFlipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .edgeFlipHorizontal) ?? edgeFlipHorizontal
        edgeFlipVertical = try c.decodeIfPresent(Bool.self, forKey: .edgeFlipVertical) ?? edgeFlipVertical
        dateEnabled = try c.decodeIfPresent(Bool.self, forKey: .dateEnabled) ?? dateEnabled
        dateUseShot = try c.decodeIfPresent(Bool.self, forKey: .dateUseShot) ?? dateUseShot
        dateDate = try c.decodeIfPresent(Date.self, forKey: .dateDate) ?? dateDate
        dateStyle = try c.decodeIfPresent(String.self, forKey: .dateStyle) ?? dateStyle
        dateLeft = try c.decodeIfPresent(Bool.self, forKey: .dateLeft) ?? dateLeft
        dateSize = try c.decodeIfPresent(Double.self, forKey: .dateSize) ?? dateSize
        postExposure = try c.decodeIfPresent(Double.self, forKey: .postExposure) ?? postExposure
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? contrast
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? highlights
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? shadows
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? temperature
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? tint
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? saturation
        vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? vibrance
        vignette = try c.decodeIfPresent(Double.self, forKey: .vignette) ?? vignette
        cropAspect = try c.decodeIfPresent(String.self, forKey: .cropAspect) ?? cropAspect
        cropX = try c.decodeIfPresent(Double.self, forKey: .cropX) ?? cropX
        cropY = try c.decodeIfPresent(Double.self, forKey: .cropY) ?? cropY
        cropWidth = try c.decodeIfPresent(Double.self, forKey: .cropWidth) ?? cropWidth
        cropHeight = try c.decodeIfPresent(Double.self, forKey: .cropHeight) ?? cropHeight
        rotationDegrees = try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? rotationDegrees
        quarterTurns = try c.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? quarterTurns
        flipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? flipHorizontal
        flipVertical = try c.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? flipVertical
        curves = try c.decodeIfPresent(ToneCurves.self, forKey: .curves) ?? curves
        // A damaged mount must not make the whole library unreadable. The
        // frame is isolated to nil; edge, date, grading and crop decode above.
        pictureFrame = ((try? c.decodeIfPresent(MobileFrameSettings.self, forKey: .pictureFrame)) ?? nil)
        if !c.contains(.edgeFrameSeed) { edgeFrameSeed = max(1, edgeFrame) }
    }

    mutating func paste(_ from: Self, groups: Set<EditGroup>) {
        if groups.contains(.film) {
            filmStock = from.filmStock; filmFormatMM = from.filmFormatMM
            grainActive = from.grainActive; grainAmount = from.grainAmount
            halationActive = from.halationActive; halationAmount = from.halationAmount
        }
        if groups.contains(.input) {
            cameraTemperature = from.cameraTemperature; cameraTint = from.cameraTint; cameraAsShot = from.cameraAsShot
            autoExposureMethod = from.autoExposureMethod; filmExposure = from.filmExposure
        }
        if groups.contains(.print) {
            printStock = from.printStock; printExposureEV = from.printExposureEV
            filterY = from.filterY; filterM = from.filterM; glareActive = from.glareActive; glareAmount = from.glareAmount
        }
        if groups.contains(.edge) {
            edgeEnabled = from.edgeEnabled; edgeFormat = from.edgeFormat; edgeHoles = from.edgeHoles; edgeFrame = from.edgeFrame
            edgeMode = from.edgeMode; edgeGate = from.edgeGate; edgeCameraSeed = from.edgeCameraSeed
            edgeFrameSeed = from.edgeFrameSeed; edgeFog = from.edgeFog; edgeLeaks = from.edgeLeaks
            edgeCarrier = from.edgeCarrier; edgeGateOrientation = from.edgeGateOrientation
            edgeCropX = from.edgeCropX; edgeCropY = from.edgeCropY
            edgeCropWidth = from.edgeCropWidth; edgeCropHeight = from.edgeCropHeight
            edgeRotationDegrees = from.edgeRotationDegrees; edgeQuarterTurns = from.edgeQuarterTurns
            edgeFlipHorizontal = from.edgeFlipHorizontal; edgeFlipVertical = from.edgeFlipVertical
        }
        if groups.contains(.date) {
            dateEnabled = from.dateEnabled; dateUseShot = from.dateUseShot; dateDate = from.dateDate
            dateStyle = from.dateStyle; dateLeft = from.dateLeft; dateSize = from.dateSize
        }
        if groups.contains(.light) { postExposure = from.postExposure; contrast = from.contrast; highlights = from.highlights; shadows = from.shadows }
        if groups.contains(.color) { temperature = from.temperature; tint = from.tint; saturation = from.saturation; vibrance = from.vibrance }
        if groups.contains(.curves) { curves = from.curves }
        if groups.contains(.crop) {
            cropAspect = from.cropAspect; cropX = from.cropX; cropY = from.cropY
            cropWidth = from.cropWidth; cropHeight = from.cropHeight; rotationDegrees = from.rotationDegrees
            quarterTurns = from.quarterTurns; flipHorizontal = from.flipHorizontal; flipVertical = from.flipVertical
        }
        if groups.contains(.effects) { vignette = from.vignette }
    }

    /// Paste with the mount selection. Mount choices are merged into the
    /// target's existing settings; pasting text or a signature never turns a
    /// frame on by itself.
    mutating func paste(_ from: Self, selection: MobileCopySelection) {
        paste(from, groups: selection.groups)
        guard let source = from.pictureFrame else { return }
        if selection.frameStyle || selection.frameText || selection.signature {
            var target = pictureFrame ?? MobileFrameSettings()
            if selection.frameStyle {
                target.enabled = source.enabled
                if MobileFrameCatalog.preset(id: source.presetID) != nil {
                    target.presetID = source.presetID
                }
                target.margins = source.margins
                target.acrylicBacking = source.acrylicBacking
                target.sealPreset = source.sealPreset
                target.sealFont = source.sealFont
                target.sealStyle = source.sealStyle
                target.sealScale = source.sealScale
            }
            if selection.frameText {
                target.sharedText = source.sharedText
                target.templateText = source.templateText
                target.switches = source.switches
            }
            if selection.signature {
                target.signature = source.signature
            }
            target.clamp()
            pictureFrame = target
        }
    }

    /// A copy without the mount. Used for preview base identities and crop
    /// sources; never written back to the photo.
    var withoutPictureFrame: Self {
        var value = self
        value.pictureFrame = nil
        return value
    }

    var isFrameEnabled: Bool { pictureFrame?.enabled == true }

    /// The uncut finished canvas still includes the already framed film gate.
    var withoutOutputGeometry: MobileEdit {
        var value = self
        value.cropAspect = "original"
        value.cropX = 0; value.cropY = 0; value.cropWidth = 1; value.cropHeight = 1
        value.rotationDegrees = 0; value.quarterTurns = 0
        value.flipHorizontal = false; value.flipVertical = false
        return value
    }

    var gateAspect: Double? {
        guard edgeEnabled else { return nil }
        switch edgeFormat {
        case "135_half": return 24.0/18
        case "135_xpan": return 65.0/24
        case "120_645": return 56.0/41.5
        case "120_6x6": return 1
        case "120_6x7": return 69.5/56
        case "120_6x8": return 76.0/56
        case "120_6x9": return 84.0/56
        case "120_6x12": return 112.0/56
        case "120_6x17": return 168.0/56
        default: return 1.5
        }
    }

    func orientedGateAspect(turnedPortrait: Bool) -> Double? {
        guard let gateAspect else { return nil }
        switch edgeGateOrientation {
        case "landscape": return gateAspect
        case "portrait": return 1/gateAspect
        default: return turnedPortrait ? 1/gateAspect : gateAspect
        }
    }

    /// Scene framing is decoded before the physical film/gate. It shares the
    /// output geometry's affine mapping, but never crops the already made edge.
    var gateFramingEdit: Self {
        var result = self
        result.edgeEnabled = false
        result.cropAspect = "original"
        result.cropX = edgeCropX; result.cropY = edgeCropY
        result.cropWidth = edgeCropWidth; result.cropHeight = edgeCropHeight
        result.rotationDegrees = edgeRotationDegrees; result.quarterTurns = edgeQuarterTurns
        result.flipHorizontal = edgeFlipHorizontal; result.flipVertical = edgeFlipVertical
        return result
    }

    /// The same measured edge-name resolver used by the desktop host. The
    /// engine draws the layout but does not invent the manufacturer's name.
    static func edgeText(for stock: MobileStock?, gauge: String = "135") -> String {
        guard let stock else { return "" }
        let names: [String: (String, String)] = [
            "kodak_gold_200": ("KODAK GB 200-7", "KODAK 200"),
            "kodak_portra_800": ("KODAK PORTRA 800-3", "KODAK PORTRA 800"),
            "kodak_portra_800_push1": ("KODAK PORTRA 800-3", "KODAK PORTRA 800"),
            "kodak_portra_800_push2": ("KODAK PORTRA 800-3", "KODAK PORTRA 800"),
            "kodak_ultramax_400": ("KODAK GC 400", "KODAK GC 400"),
            "kodak_ektachrome_100": ("KODAK E100", "KODAK E100"),
            "fujifilm_c200": ("FUJI 200", "FUJI 200"),
            "fujifilm_xtra_400": ("S-400", "FUJI S-400"),
            "fujifilm_pro_400h": ("PRO400H", "FUJI PRO400H"),
            "fujifilm_provia_100f": ("FUJI RDPIII", "FUJI RDPIII"),
            "fujifilm_velvia_100": ("RVP100", "FUJI RVP100"),
            "kodak_vision3_50d": ("EASTMAN 5203", "EASTMAN 5203"),
            "kodak_vision3_250d": ("EASTMAN 5207", "EASTMAN 5207"),
            "kodak_vision3_200t": ("EASTMAN 5213", "EASTMAN 5213"),
            "kodak_vision3_500t": ("EASTMAN 5219", "EASTMAN 5219"),
            "cinestill_800t": ("CINESTILL 800T", "CINESTILL 800T"),
            "kodak_tri_x_400": ("KODAK 400TX", "KODAK 400TX"),
            "kodak_tmax_100": ("KODAK 100TMX", "KODAK 100TMX"),
            "fujifilm_neopan_acros_100_ii": ("FUJI 100 ACROS II", "FUJI 100 ACROS II"),
            "ilford_hp5_plus_400": ("ILFORD HP5 PLUS", "ILFORD HP5 PLUS")
        ]
        if let name = names[stock.id] { return gauge == "120" ? name.1 : name.0 }
        let name = stock.name.prefix { $0 != "(" }
        return name.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// `filmExposureEV` is the calibrated pre-film exposure for this photo's
    /// source kind (RAW or an already rendered HEIC/JPEG). The develop never
    /// meters; every render states the exposure explicitly.
    func wire(capturedAt: Date?, catalog: [MobileStock], striped: Bool = false,
              timeZone: TimeZone = .current, filmExposureEV: Double) throws -> String {
        let mono = catalog.first { $0.id == filmStock }?.isMonochrome ?? false
        let positive = catalog.first { $0.id == filmStock }?.isPositive ?? false
        let ownGrain: Double = switch filmStock {
        case "kodak_tri_x_400": 1.70; case "ilford_hp5_plus_400": 1.49
        case "kodak_tmax_100": 0.74; case "fujifilm_neopan_acros_100_ii": 0.64; default: 1
        }
        var p: [String: Any] = [
            "film_stock": filmStock, "print_stock": printStock,
            "auto_exposure": false, "film_exposure_ev": filmExposureEV,
            "exposure_compensation_ev": filmExposure,
            "film_format_mm": filmFormatMM, "grain_active": grainActive,
            "grain_amount": min(2, max(0, grainAmount*ownGrain)), "grain_sublayers_active": !mono && grainActive,
            "halation_active": halationActive, "halation_amount": halationAmount,
            "print_exposure": pow(2, -printExposureEV), "y_filter_shift": filterY, "m_filter_shift": filterM,
            "filter_shift_scale": 40.0, "glare_active": glareActive, "glare_amount": glareAmount,
            "scan_film": positive, "extended_dynamic_range": false,
            "overscan_active": edgeEnabled, "date_imprint_active": dateEnabled && (!dateUseShot || capturedAt != nil),
            "preview_long_edge": 1536, "striped": striped && !edgeEnabled, "strip_rows": 128
        ]
        if mono { p["c_filter_neutral"] = 0; p["m_filter_neutral"] = 0; p["y_filter_neutral"] = 68 }
        if edgeEnabled {
            p["overscan_format"] = edgeFormat == "135_full" ? "135" : edgeFormat
            p["overscan_holes"] = edgeHoles ? "white" : "black"
            p["overscan_mode"] = edgeMode
            p["overscan_gate"] = edgeGate
            p["overscan_camera_seed"] = max(0, min(Int(Int32.max), edgeCameraSeed))
            p["overscan_frame_seed"] = max(0, min(Int(Int32.max), edgeFrameSeed))
            p["overscan_frame_number"] = max(0, min(99, edgeFrame))
            p["overscan_fog"] = min(4, max(0, edgeFog))
            p["overscan_leaks"] = min(4, max(0, edgeLeaks))
            p["overscan_carrier"] = edgeCarrier
            p["overscan_edge_text"] = Self.edgeText(for: catalog.first { $0.id == filmStock },
                                                   gauge: edgeFormat.hasPrefix("120") ? "120" : "135")
        }
        if dateEnabled && (!dateUseShot || capturedAt != nil) {
            let date = dateUseShot ? (capturedAt ?? dateDate) : dateDate
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            let y = (c.year ?? 2026)%100, m = c.month ?? 1, d = c.day ?? 1
            p["date_imprint_text"] = dateStyle == "dmy" ? String(format: "%02d %02d '%02d", d,m,y) : String(format: "'%02d %02d %02d", y,m,d)
            p["date_imprint_style"] = dateStyle == "dots" ? "dots" : "lcd"
            p["date_imprint_size"] = min(3, max(0.4, dateSize/0.03))
            p["date_imprint_corner"] = dateLeft ? "bl" : "br"
            p["date_imprint_placement"] = "frame"
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]), as: UTF8.self)
    }
}

struct MobileStock: Identifiable, Sendable {
    let id: String
    let name: String
    let isFilm: Bool
    let isMonochrome: Bool
    let isPositive: Bool
    let targetPrint: String?
    /// Catalog use is independent of stock names: future motion stocks must
    /// appear in the motion category without extending an ID allowlist.
    let use: String

    init(id: String, name: String, isFilm: Bool, isMonochrome: Bool,
         isPositive: Bool, targetPrint: String?, use: String = "still") {
        self.id = id; self.name = name; self.isFilm = isFilm
        self.isMonochrome = isMonochrome; self.isPositive = isPositive
        self.targetPrint = targetPrint; self.use = use
    }

    static func load() -> [Self] {
        guard let url = Bundle.main.url(forResource: "StockCatalog", withExtension: "json", subdirectory: "SpektraResources"),
              let data = try? Data(contentsOf: url), let stocks = try? decode(data) else { return [] }
        return stocks
    }

    static func decode(_ data: Data) throws -> [Self] {
        struct Row: Decodable {
            let id: String; let name: String; let stage: String; let type: String?
            let monochrome: Bool?; let targetPrint: String?; let use: String?
        }
        struct Catalog: Decodable { let stocks: [Row] }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        return catalog.stocks.map {
            .init(id: $0.id, name: $0.name, isFilm: $0.stage == "filming",
                  isMonochrome: $0.monochrome ?? false, isPositive: $0.type == "positive",
                  targetPrint: $0.targetPrint, use: $0.use ?? "still")
        }
    }
}

enum MobileFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let value): value } }
}

enum MobileExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, heif, png, tiff
    var id: String { rawValue }
    var displayName: String { switch self { case .jpeg: "JPEG"; case .heif: "HEIF"; case .png: "PNG"; case .tiff: "TIFF" } }
}
enum MobileColorSpace: String, CaseIterable, Identifiable, Sendable {
    case sRGB, displayP3, proPhoto
    var id: String { rawValue }
    var displayName: String { switch self { case .sRGB: "sRGB"; case .displayP3: "Display P3"; case .proPhoto: "ProPhoto RGB" } }
}
struct MobileExportOptions: Sendable {
    var format: MobileExportFormat = .jpeg
    var colorSpace: MobileColorSpace = .sRGB
    var quality = 0.92
    var longEdge: Int? = nil
    var bitDepth = 8
}

// MARK: - Copy selection

/// Copy-settings payload. Groups keep the existing edit copy behaviour; the
/// three mount options are independent and default to off, so a mount or a
/// private signature is never copied unless the user asks for it.
struct MobileCopySelection: Equatable, Sendable {
    var groups: Set<EditGroup>
    var frameStyle: Bool
    var frameText: Bool
    var signature: Bool

    init(groups: Set<EditGroup> = [], frameStyle: Bool = false,
         frameText: Bool = false, signature: Bool = false) {
        self.groups = groups
        self.frameStyle = frameStyle
        self.frameText = frameText
        self.signature = signature
    }

    var isEmpty: Bool { groups.isEmpty && !frameStyle && !frameText && !signature }

    var count: Int {
        groups.count + (frameStyle ? 1 : 0) + (frameText ? 1 : 0) + (signature ? 1 : 0)
    }

    static let none = MobileCopySelection()
}
