import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

enum SealError: Error, LocalizedError {
    case invalid, font, missing(String), limit
    var errorDescription: String? {
        switch self {
        case .invalid: return "请检查一至六字汉字印文、分列和参数。"
        case .font: return "字体文件与指定字体不符。"
        case .missing(let s): return "所选字体缺字「" + s + "」，可手动改用文楷或换字。"
        case .limit: return "无法创建或写入指定尺寸的印章。"
        }
    }
}
struct SealEngine {
    private let seal: CTFont, kai: CTFont
    let sealPostScriptName: String
    init(sealURL: URL, kaiURL: URL,
         sealPostScriptName: String = "KaiyuanSmallSealCompat-Regular") throws {
        func read(_ url: URL, _ name: String) throws -> CTFont {
            guard let source = CGDataProvider(url: url as CFURL), let font = CGFont(source),
                  font.postScriptName as String? == name else { throw SealError.font }
            return CTFontCreateWithGraphicsFont(font, 1000, nil, nil)
        }
        seal = try read(sealURL, sealPostScriptName)
        kai = try read(kaiURL,"LXGWWenKai-Regular")
        self.sealPostScriptName = sealPostScriptName
    }

    /// The seal only ever prints Han characters. When the user's form is
    /// missing from the selected face, try its simplified/traditional
    /// counterpart so common simplified input can use the traditional glyph
    /// that the face actually contains.
    func hasGlyph(_ character: Character, face: SealDesign.Face) -> Bool {
        let font = face == .seal ? seal : kai
        let codes = Array(String(character).utf16)
        guard !codes.isEmpty else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: codes.count)
        guard CTFontGetGlyphsForCharacters(font, codes, &glyphs, codes.count) else {
            return false
        }
        return glyphs.contains { $0 != 0 }
    }

    func resolvedText(_ text: String, face: SealDesign.Face) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for character in text {
            if hasGlyph(character, face: face) {
                output.append(character)
                continue
            }
            var replacement = character
            for variant in Self.scriptVariants(character) where hasGlyph(variant, face: face) {
                replacement = variant
                break
            }
            output.append(replacement)
        }
        return output
    }

    private static func scriptVariants(_ character: Character) -> [Character] {
        let source = String(character)
        var variants: [Character] = []
        for name in ["Simplified-Traditional", "Traditional-Simplified"] {
            guard let converted = source.applyingTransform(StringTransform(name), reverse: false),
                  converted != source,
                  converted.count == 1,
                  let variant = converted.first,
                  !variants.contains(variant) else { continue }
            variants.append(variant)
        }
        return variants
    }
    struct Result {
        let image: CGImage
        let cells: [CGRect] // top-left design coordinates in output pixels
        let escaped: [Int] // zero-based character indices needing review
        func png() throws -> Data {
            let data = NSMutableData()
            guard let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1,nil) else { throw SealError.limit }
            CGImageDestinationAddImage(dst,image,nil)
            guard CGImageDestinationFinalize(dst) else { throw SealError.limit }
            return data as Data
        }
    }
    func render(_ d: SealDesign, pixels: Int = 640) throws -> Result {
        guard (96...2048).contains(pixels) else { throw SealError.limit }
        let letters = Array(d.text), n = letters.count
        let opts = SealDesign.choices(n)
        let cols = d.columns.isEmpty ? (opts.first ?? []) : d.columns
        guard d.version == 1, opts.contains(cols),
              letters.allSatisfy({ $0.unicodeScalars.count == 1 && $0.unicodeScalars.first!.properties.isIdeographic }),
              d.aspect == 0 || (0.45...2.2).contains(d.aspect),
              (0.03...0.16).contains(d.margin), (0...0.1).contains(d.gap),
              (0...0.09).contains(d.border), (0...0.045).contains(d.weight),
              [d.wear,d.edgeSpread,d.glyphSpread,d.inkVariation].allSatisfy({ (0...1).contains($0) }) else { throw SealError.invalid }
        var missing = "", paths = [CGPath]()
        for ch in letters {
            let f = d.face == .seal ? seal : kai
            let codes = Array(String(ch).utf16)
            var ids = [CGGlyph](repeating: 0, count: codes.count)
            CTFontGetGlyphsForCharacters(f,codes,&ids,codes.count)
            guard let id = ids.first(where: {$0 != 0}), let path = CTFontCreatePathForGlyph(f,id,nil),
                  !path.boundingBoxOfPath.isEmpty else { missing.append(ch); continue }
            paths.append(path)
        }
        guard missing.isEmpty else { throw SealError.missing(missing) }
        let round = d.shape == .oval || d.shape == .circle
        let auto: Double = cols == [2] ? 0.58 : cols == [3,3] ? 0.79 : cols == [1,1,1] ? 1.5 : n == 5 ? 0.83 : n == 6 ? 1.16 : 1
        let ratio = d.shape == .circle ? 1 : d.aspect == 0 ? auto : d.aspect
        let w = Int((Double(pixels)*min(1,ratio)).rounded()), h = Int((Double(pixels)/max(1,ratio)).rounded())
        let W = Double(w), H = Double(h), m = min(W,H), edge = m * 0.026
        let box = CGRect(x:edge,y:edge,width:W-2*edge,height:H-2*edge)
        func outline(_ inset: Double) -> CGPath {
            let b = box.insetBy(dx:inset,dy:inset)
            if round { return CGPath(ellipseIn:b,transform:nil) }
            let radius = d.shape == .rounded ? max(0,m*0.16-inset) : max(0,m*0.047-inset)
            return CGPath(roundedRect:b,cornerWidth:radius,cornerHeight:radius,transform:nil)
        }
        func mask() throws -> CGContext {
            guard let g = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { throw SealError.limit }
            g.setFillColor(gray:0,alpha:1); g.fill(CGRect(x:0,y:0,width:w,height:h))
            g.setFillColor(gray:1,alpha:1); g.setStrokeColor(gray:1,alpha:1)
            g.translateBy(x:0,y:H);g.scaleBy(x:1,y:-1)
            return g
        }
        let frame = try mask(), lettersMask = try mask()
        frame.addPath(outline(0))
        frame.addPath(outline(m*d.border))
        if d.cut == .intaglio { frame.addPath(outline(m*d.border*1.95)) }
        frame.drawPath(using:.eoFill)
        let pad = m*(d.margin+(d.cut == .relief ? d.border : d.border*1.95))
        let area = box.insetBy(dx:pad,dy:pad)
        let inner = round ? area.insetBy(dx:area.width*0.129,dy:area.height*0.121) : area
        let gap = d.gap*m, net = inner.width-Double(cols.count-1)*gap
        var x = inner.maxX, cells = [CGRect](), escaped = [Int]()
        for rows in cols {
            let cw = net * (n == 5 && cols.count == 2 ? (rows == 2 ? 0.52 : 0.48) : 1/Double(cols.count))
            let ch = (inner.height-Double(rows-1)*gap)/Double(rows)
            guard cw > 1, ch > 1 else { throw SealError.invalid }
            for j in 0..<rows {
                let i = cells.count, p = paths[i], bounds = p.boundingBoxOfPath
                let cell = CGRect(x:x-cw,y:inner.minY+Double(j)*(ch+gap),width:cw,height:ch)
                cells.append(cell)
                let bold = max(0,d.weight)*min(cw,ch)
                let sx = (cw*0.96-bold)/bounds.width, sy = (ch*0.96-bold)/bounds.height
                let isKai = d.face == .kai
                var t = CGAffineTransform(translationX:cell.midX,y:cell.midY)

                    .scaledBy(x:min(sx,sy*(isKai ? 1.3 : 4)),y: -min(sy,sx*(isKai ? 1.5 : 3)))
                    .translatedBy(x:-bounds.midX,y:-bounds.midY)
                guard let fitted = p.copy(using:&t) else { throw SealError.invalid }
                if !cell.contains(fitted.boundingBoxOfPath.insetBy(dx:-bold/2,dy:-bold/2)) { escaped.append(i) }
                lettersMask.addPath(fitted);lettersMask.setLineJoin(.round);lettersMask.setLineWidth(bold)
                lettersMask.drawPath(using:bold > 0 ? .fillStroke : .fill)
            }
            x -= cw+gap
        }
        guard let fp = frame.data?.assumingMemoryBound(to:UInt8.self),
              let lp = lettersMask.data?.assumingMemoryBound(to:UInt8.self),
              let cs = CGColorSpace(name:CGColorSpace.sRGB),
              let out = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:cs,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let dest = out.data?.assumingMemoryBound(to:UInt8.self) else { throw SealError.limit }
        let red = Int(d.rgb >> 16 & 255), green = Int(d.rgb >> 8 & 255), blue = Int(d.rgb & 255)
        func noise(_ x: Int, _ y: Int, _ salt: UInt32) -> Double {
            var v = UInt32(x) &* 0x9E3779B9 ^ UInt32(y) &* 0x85EBCA6B ^ salt ^ d.seed
            v ^= v >> 16; v &*= 0x7feb352d; v ^= v >> 15;v &*= 0x846ca68b;v ^= v >> 16
            return Double(v)/4294967296
        }
        let cr = m*0.0045
        for y in 0..<h {
            if y % 32 == 0 { try Task.checkCancellation() }
            for x in 0..<w {
                let u = Int(Double(x)*1024/m), v = Int(Double(y)*1024/m)
                let dx = noise(u/3,v/3,81)-0.5, dy = noise(u/3,v/3,159)-0.5
                func index(_ amp:Double) -> Int {
                    let xx = x + Int((dx*cr*amp*4).rounded()), yy = y + Int((dy*cr*amp*4).rounded())
                    return max(0,min(h-1,yy))*w+max(0,min(w-1,xx))
                }
                let f = Int(fp[index(d.edgeSpread)]), l = Int(lp[index(d.glyphSpread)])
                let mask = d.cut == .intaglio ? f*(255-l)/255 : max(f,l)
                var a = Double(mask)
                if mask > 0 {
                    let pressure = noise(u/13,v/13,37)
                    let fleck = noise(u,v,42)
                    let xx = Double(u%41)-7-27*noise(u/41,v/41,99)
                    let yy = Double(v%41)-7-27*noise(u/41,v/41,121)
                    if noise(u/41,v/41,192) < d.wear*0.16 && xx*xx+yy*yy < 8+52*pressure { a *= 0.035 }
                    if fleck < d.wear*0.014 { a *= 0.24 }
                    a *= 1-d.inkVariation*(0.28*noise(u,v,77)+0.12*pressure)
                }
                let alpha = Int(a.rounded()), pos = 4*(y*w+x)
                dest[pos] = UInt8(red*alpha/255);dest[pos+1] = UInt8(green*alpha/255)
                dest[pos+2] = UInt8(blue*alpha/255);dest[pos+3] = UInt8(alpha)
            }
        }
        guard let image = out.makeImage() else { throw SealError.limit }
        withExtendedLifetime((frame,lettersMask)) {}
        return Result(image:image,cells:cells,escaped:escaped)
    }
}

// Immutable font handles and thread-safe NSCache shared by previews and strip exports.
final class MobileSealRenderer: @unchecked Sendable {
    static let shared = MobileSealRenderer()
    final class Stamp: Sendable {
        let image: CGImage
        let usesKai: Bool
        /// PostScript name of the face that actually produced this stamp.
        let fontName: String
        init(_ image: CGImage, usesKai: Bool, fontName: String) {
            self.image = image
            self.usesKai = usesKai
            self.fontName = fontName
        }
    }

    private let cache = NSCache<NSString, Stamp>()
    private let engine: SealEngine?
    /// The previous seal face (Kaiyuan), kept only as a glyph-level fallback
    /// when the default ChongXi face is missing a character.
    private let fallbackSealEngine: SealEngine?

    private init() {
        cache.totalCostLimit = 24 * 1024 * 1024
        func url(_ name: String, _ ext: String) -> URL {
            return Bundle.main.url(forResource: name, withExtension: ext)
                ?? Bundle.main.bundleURL.appendingPathComponent("\(name).\(ext)")
        }
        let kaiURL = url("LXGWWenKai-Regular", "ttf")
        let legacySeal = try? SealEngine(sealURL: url("KaiyuanSmallSealCompat-Regular", "ttf"),
                                         kaiURL: kaiURL)
        // Default: 崇羲篆體. If the bundled font is unavailable or cannot be
        // read, keep the previous Kaiyuan seal face rather than failing.
        let chongxiURL = Bundle.main.url(forResource: "ChongXiSmallSeal",
                                        withExtension: "otf")
            ?? url("ChongXiSmallSeal", "otf")
        if let chongxi = try? SealEngine(sealURL: chongxiURL,
                                         kaiURL: kaiURL,
                                         sealPostScriptName: "ChongXiSmallSeal") {
            engine = chongxi
            fallbackSealEngine = legacySeal
        } else {
            engine = legacySeal
            fallbackSealEngine = nil
        }
    }

    func stamp(_ text: String, _ style: SealDesign.Style) throws -> Stamp {
        guard let engine else { throw SealError.font }
        let key = "\(style.rawValue)/\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image: CGImage
        let fontName: String
        var usedKai = false
        do {
            let primary = SealDesign(engine.resolvedText(text, face: .seal), style: style)
            image = try engine.render(primary, pixels: 768).image
            fontName = engine.sealPostScriptName
        } catch SealError.missing {
            if let fallbackSealEngine {
                let fallback = SealDesign(fallbackSealEngine.resolvedText(text, face: .seal),
                                          style: style)
                if let rendered = try? fallbackSealEngine.render(fallback, pixels: 768) {
                    image = rendered.image
                    fontName = fallbackSealEngine.sealPostScriptName
                    let stamp = Stamp(image, usesKai: false, fontName: fontName)
                    cache.setObject(stamp, forKey: key, cost: image.bytesPerRow * image.height)
                    return stamp
                }
            }
            var kai = SealDesign(engine.resolvedText(text, face: .kai), style: style)
            kai.face = .kai
            image = try engine.render(kai, pixels: 768).image
            fontName = "LXGWWenKai-Regular"
            usedKai = true
        }
        let stamp = Stamp(image, usesKai: usedKai, fontName: fontName)
        cache.setObject(stamp, forKey: key, cost: image.bytesPerRow * image.height)
        return stamp
    }
}
