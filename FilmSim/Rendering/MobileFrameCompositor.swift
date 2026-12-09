import CoreGraphics
import CoreText
import Foundation

/// Native picture-frame compositor for the 20 FilmSim mounts.
///
/// The drawing program is a direct port of the design reference's paint()
/// routine into Core Graphics. Everything is expressed in design units on a
/// 1000-unit-wide finished photo and mapped to output pixels so that the photo
/// rectangle always lands exactly on MobileFramePixelLayout.photoRect.
///
/// The compositor is built for strip export: drawDecorations paints the
/// requested rows of the full canvas, and every effect it uses (patterns,
/// gradients, shadows, glyphs) is anchored in global design coordinates so
/// that 1-, 7-, 31- and 64-row strips are byte-identical to one full render.
/// Nothing in here allocates a canvas-sized intermediate image; the only
/// offscreen buffers are bounded shadow masks clamped to the requested rows.
///
/// All visible strings come from MobileFrameCompositionPlan; the drawing code
/// only owns material colours and geometry constants.
enum MobileFrameCompositor {

    // MARK: - Canvas contexts

    /// True when this platform can build a 16-bit-per-component RGBA bitmap
    /// context in sRGB. Verified on macOS; iOS answers are reported by the
    /// caller's regression run.
    static var supportsSixteenBitBitmapContext: Bool {
        SharedResources.shared.sixteenBitSupported
    }

    /// A top-left-origin (y down) RGBA bitmap context in sRGB, either 8 or 16
    /// bits per component. 16-bit requests return nil when unsupported; they
    /// never silently downgrade to 8 bits.
    static func makeContext(width: Int, height: Int, sixteenBit: Bool) -> CGContext? {
        guard width > 0, height > 0, width <= 65535, height <= 65535 else { return nil }
        guard !width.multipliedReportingOverflow(by: height).overflow else { return nil }
        let shared = SharedResources.shared
        let space = shared.colourSpace
        let context: CGContext?
        if sixteenBit {
            context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 16, bytesPerRow: 0,
                                space: space,
                                bitmapInfo: shared.sixteenBitBitmapInfo)
        } else {
            context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let context else { return nil }
        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        context.interpolationQuality = .high
        // Core Graphics bitmap contexts start with a bottom-left origin. Flip
        // once here so every caller works in top-left pixel coordinates.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        return context
    }

    // MARK: - Decoration drawing

    /// Draws every mount decoration that intersects rowRange, an absolute
    /// canvas row range. The context may be a strip of exactly rowRange.count
    /// rows or the full canvas (in which case rowRange is the whole canvas).
    ///
    /// Pixels inside pixel.photoRect are never touched. The inner photograph
    /// is written afterwards by the renderer (export) or drawInnerImage
    /// (preview and thumbnails).
    ///
    /// The context must come from makeContext (sRGB, premultiplied, the same
    /// bit depth). Strip rendering copies canonical tile pixels byte for byte,
    /// so a context in another colour space would skip Core Graphics colour
    /// conversion; convert the finished strip afterwards instead.
    static func drawDecorations(plan: MobileFrameCompositionPlan,
                                pixel: MobileFramePixelLayout,
                                signatureImage: CGImage?,
                                in context: CGContext,
                                rowRange: Range<Int>) {
        guard !rowRange.isEmpty, rowRange.lowerBound >= 0,
              rowRange.upperBound <= pixel.canvasHeight,
              rowRange.count == context.height,
              context.width == pixel.canvasWidth else { return }
        guard let destination = context.data else {
            // Foreign contexts without direct pixel access still render, at
            // the cost of the strip-seam guarantee; makeContext always
            // exposes its bitmap.
            drawDecorationTile(plan: plan, pixel: pixel, signatureImage: signatureImage,
                               in: context, rowRange: rowRange)
            return
        }
        guard let tileContext = makeContext(width: pixel.canvasWidth,
                                            height: Self.decorationTileHeight,
                                            sixteenBit: context.bitsPerComponent == 16),
              let tilePixels = tileContext.data else {
            drawDecorationTile(plan: plan, pixel: pixel, signatureImage: signatureImage,
                               in: context, rowRange: rowRange)
            return
        }
        // Canonical tiles keep every strip on the same rendering path: a
        // 1-, 7-, 31- and 64-row request draws the identical tile a full
        // canvas renders, so the bytes cannot depend on the request height.
        let bytesPerPixel = context.bitsPerComponent / 8 * 4
        let copyBytes = pixel.canvasWidth * bytesPerPixel
        let destinationRowBytes = context.bytesPerRow
        let tileRowBytes = tileContext.bytesPerRow
        var tileStart = (rowRange.lowerBound / Self.decorationTileHeight) * Self.decorationTileHeight
        while tileStart < rowRange.upperBound {
            let tileEnd = tileStart + Self.decorationTileHeight
            tileContext.clear(CGRect(x: 0, y: 0,
                                     width: pixel.canvasWidth,
                                     height: Self.decorationTileHeight))
            drawDecorationTile(plan: plan, pixel: pixel, signatureImage: signatureImage,
                               in: tileContext, rowRange: tileStart..<tileEnd)
            let copyStart = max(rowRange.lowerBound, tileStart)
            let copyEnd = min(rowRange.upperBound, tileEnd)
            if copyStart < copyEnd {
                for row in copyStart..<copyEnd {
                    memcpy(destination.advanced(by: (row - rowRange.lowerBound) * destinationRowBytes),
                           tilePixels.advanced(by: (row - tileStart) * tileRowBytes),
                           copyBytes)
                }
            }
            tileStart = tileEnd
        }
    }

    /// Rows rendered per canonical decoration tile. Fixed so that every
    /// caller, from a one-row probe to the full canvas, runs the same drawing
    /// pass for the same canvas rows.
    private static let decorationTileHeight = 64

    private static func drawDecorationTile(plan: MobileFrameCompositionPlan,
                                           pixel: MobileFramePixelLayout,
                                           signatureImage: CGImage?,
                                           in context: CGContext,
                                           rowRange: Range<Int>) {
        guard !rowRange.isEmpty, rowRange.lowerBound >= 0,
              rowRange.lowerBound < pixel.canvasHeight,
              rowRange.count == context.height,
              context.width == pixel.canvasWidth else { return }
        let surface = Surface(context: context, plan: plan, pixel: pixel, rowRange: rowRange)
        context.saveGState()
        defer { context.restoreGState() }
        surface.installCanvasClip()
        surface.paintBackground()
        surface.paintDecorations()
        surface.paintResolvedContent(signatureImage: signatureImage)
    }

    // MARK: - Inner photograph (preview and thumbnails only)

    /// Draws an already-developed inner photograph into pixel.photoRect.
    static func drawInnerImage(image: CGImage, plan: MobileFrameCompositionPlan,
                               pixel: MobileFramePixelLayout, in context: CGContext) {
        let width = CGFloat(pixel.photoWidth)
        let height = CGFloat(pixel.photoHeight)
        guard image.width > 0, image.height > 0, width > 0, height > 0 else { return }
        context.saveGState()
        context.interpolationQuality = .high
        // The context is y-down; a local counter-flip keeps the image upright.
        context.translateBy(x: CGFloat(pixel.photoX), y: CGFloat(pixel.photoY) + height)
        context.scaleBy(x: width / CGFloat(image.width), y: -height / CGFloat(image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.restoreGState()
    }

    // MARK: - Pixel packing

    /// Packs a finished strip into the export pixel layout.
    ///
    /// - rgba8: four bytes per pixel, R G B A, top-down.
    /// - rgb16LittleEndian: six bytes per pixel, R G B as 16-bit little-endian
    ///   samples with no alpha byte, matching ExportPixelLayout and ExportStrip.
    ///
    /// An 8-bit context widens samples by 257; a 16-bit context keeps its
    /// precision. Premultiplied decoration pixels are unpacked when alpha is
    /// partial so the strip always carries straight colour.
    static func packedRows(from context: CGContext, width: Int, rows: Int,
                           layout: ExportPixelLayout) -> Data? {
        guard width > 0, rows > 0, context.width == width, context.height == rows else { return nil }
        guard let base = context.data else { return nil }
        let bits = context.bitsPerComponent
        guard bits == 8 || bits == 16 else { return nil }
        let sourceBytesPerPixel = bits / 8 * 4
        let sourceRowBytes = context.bytesPerRow
        guard sourceRowBytes >= width * sourceBytesPerPixel else { return nil }
        let destinationRowBytes = width * layout.bytesPerPixel
        guard !destinationRowBytes.multipliedReportingOverflow(by: rows).overflow,
              !width.multipliedReportingOverflow(by: sourceBytesPerPixel).overflow else { return nil }
        let sourceIsLittleEndian = Self.sixteenBitReadsLittleEndian(context: context)
        var output = Data(count: destinationRowBytes * rows)
        let packed = output.withUnsafeMutableBytes { raw -> Bool in
            guard let destination = raw.baseAddress else { return false }
            for row in 0..<rows {
                let source = base.advanced(by: row * sourceRowBytes)
                let target = destination.advanced(by: row * destinationRowBytes)
                switch (layout, bits) {
                case (.rgba8, 8):
                    var sourceBytes = source.assumingMemoryBound(to: UInt8.self)
                    var targetBytes = target.assumingMemoryBound(to: UInt8.self)
                    for _ in 0..<width {
                        let alpha = sourceBytes[3]
                        targetBytes[0] = Self.unpremultiplied8(sourceBytes[0], alpha: alpha)
                        targetBytes[1] = Self.unpremultiplied8(sourceBytes[1], alpha: alpha)
                        targetBytes[2] = Self.unpremultiplied8(sourceBytes[2], alpha: alpha)
                        targetBytes[3] = alpha
                        sourceBytes += 4
                        targetBytes += 4
                    }
                case (.rgba8, 16):
                    var sourceSamples = source.assumingMemoryBound(to: UInt8.self)
                    var targetBytes = target.assumingMemoryBound(to: UInt8.self)
                    for _ in 0..<width {
                        let red = Self.read16(sourceSamples, 0, littleEndian: sourceIsLittleEndian)
                        let green = Self.read16(sourceSamples, 2, littleEndian: sourceIsLittleEndian)
                        let blue = Self.read16(sourceSamples, 4, littleEndian: sourceIsLittleEndian)
                        let alpha = Self.read16(sourceSamples, 6, littleEndian: sourceIsLittleEndian)
                        targetBytes[0] = UInt8(Self.unpremultiplied16(red, alpha: alpha) >> 8)
                        targetBytes[1] = UInt8(Self.unpremultiplied16(green, alpha: alpha) >> 8)
                        targetBytes[2] = UInt8(Self.unpremultiplied16(blue, alpha: alpha) >> 8)
                        targetBytes[3] = UInt8(alpha >> 8)
                        sourceSamples += 8
                        targetBytes += 4
                    }
                case (.rgb16LittleEndian, 8):
                    var sourceBytes = source.assumingMemoryBound(to: UInt8.self)
                    var targetBytes = target.assumingMemoryBound(to: UInt8.self)
                    for _ in 0..<width {
                        let alpha = sourceBytes[3]
                        let red = UInt32(Self.unpremultiplied8(sourceBytes[0], alpha: alpha)) * 257
                        let green = UInt32(Self.unpremultiplied8(sourceBytes[1], alpha: alpha)) * 257
                        let blue = UInt32(Self.unpremultiplied8(sourceBytes[2], alpha: alpha)) * 257
                        Self.write16(UInt16(red), targetBytes, 0)
                        Self.write16(UInt16(green), targetBytes, 2)
                        Self.write16(UInt16(blue), targetBytes, 4)
                        sourceBytes += 4
                        targetBytes += 6
                    }
                case (.rgb16LittleEndian, 16):
                    var sourceSamples = source.assumingMemoryBound(to: UInt8.self)
                    var targetBytes = target.assumingMemoryBound(to: UInt8.self)
                    for _ in 0..<width {
                        let red = Self.read16(sourceSamples, 0, littleEndian: sourceIsLittleEndian)
                        let green = Self.read16(sourceSamples, 2, littleEndian: sourceIsLittleEndian)
                        let blue = Self.read16(sourceSamples, 4, littleEndian: sourceIsLittleEndian)
                        let alpha = Self.read16(sourceSamples, 6, littleEndian: sourceIsLittleEndian)
                        Self.write16(Self.unpremultiplied16(red, alpha: alpha), targetBytes, 0)
                        Self.write16(Self.unpremultiplied16(green, alpha: alpha), targetBytes, 2)
                        Self.write16(Self.unpremultiplied16(blue, alpha: alpha), targetBytes, 4)
                        sourceSamples += 8
                        targetBytes += 6
                    }
                default:
                    return false
                }
            }
            return true
        }
        return packed ? output : nil
    }

    // MARK: - Sample helpers

    private static func read16(_ bytes: UnsafePointer<UInt8>, _ offset: Int,
                               littleEndian: Bool) -> UInt16 {
        if littleEndian {
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func write16(_ value: UInt16, _ bytes: UnsafeMutablePointer<UInt8>, _ offset: Int) {
        bytes[offset] = UInt8(value & 0xff)
        bytes[offset + 1] = UInt8(value >> 8)
    }

    private static func unpremultiplied8(_ value: UInt8, alpha: UInt8) -> UInt8 {
        if alpha == 0 || alpha == 255 { return value }
        let widened = UInt32(value) * 255
        let rounded = (widened + UInt32(alpha) / 2) / UInt32(alpha)
        return UInt8(min(255, rounded))
    }

    private static func unpremultiplied16(_ value: UInt16, alpha: UInt16) -> UInt16 {
        if alpha == 0 || alpha == 65535 { return value }
        let widened = UInt32(value) * 65535
        let rounded = (widened + UInt32(alpha) / 2) / UInt32(alpha)
        return UInt16(min(65535, rounded))
    }

    private static func sixteenBitReadsLittleEndian(context: CGContext) -> Bool {
        let mask = context.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        if mask == CGBitmapInfo.byteOrder16Little.rawValue { return true }
        if mask == CGBitmapInfo.byteOrder16Big.rawValue { return false }
        if mask == CGBitmapInfo.byteOrder32Little.rawValue { return true }
        if mask == CGBitmapInfo.byteOrder32Big.rawValue { return false }
        return SharedResources.shared.sixteenBitIsLittleEndian
    }

    // MARK: - Shared resources

    /// Immutable, process-wide resources. Core Graphics object references are
    /// only read after construction, which is why the unchecked conformance is
    /// safe: the resources are never mutated.
    fileprivate final class SharedResources: @unchecked Sendable {
        static let shared = SharedResources()

        let colourSpace: CGColorSpace
        let grainTile: CGImage
        let sixteenBitSupported: Bool
        let sixteenBitBitmapInfo: UInt32
        let sixteenBitIsLittleEndian: Bool

        private init() {
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            colourSpace = space
            grainTile = Self.makeGrainTile(colourSpace: space)

            // Probe the 16-bit format once. Apple platforms store 16-bit
            // samples big- or little-endian depending on the accepted flags,
            // so the probe records both support and ordering.
            var supported = false
            var info = CGImageAlphaInfo.premultipliedLast.rawValue
            var littleEndian = false
            if let probe = CGContext(data: nil, width: 1, height: 1,
                                     bitsPerComponent: 16, bytesPerRow: 0,
                                     space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                supported = true
                let mask = probe.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
                if mask == CGBitmapInfo.byteOrder16Little.rawValue {
                    littleEndian = true
                } else if mask == CGBitmapInfo.byteOrder16Big.rawValue {
                    littleEndian = false
                } else {
                    littleEndian = Self.probeDefaultEndianness(space: space)
                }
                if let ordered = CGContext(data: nil, width: 1, height: 1,
                                           bitsPerComponent: 16, bytesPerRow: 0,
                                           space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                               | CGBitmapInfo.byteOrder16Little.rawValue) {
                    info = ordered.bitmapInfo.rawValue
                    littleEndian = true
                }
            }
            sixteenBitSupported = supported
            sixteenBitBitmapInfo = info
            sixteenBitIsLittleEndian = littleEndian
        }

        /// Reads back one filled sample to learn the default 16-bit byte order
        /// when Core Graphics does not report an explicit order flag.
        private static func probeDefaultEndianness(space: CGColorSpace) -> Bool {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 8)
            defer { buffer.deallocate() }
            guard let context = CGContext(data: buffer, width: 1, height: 1,
                                          bitsPerComponent: 16, bytesPerRow: 8,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            // The green sample is 0x8000. Little-endian stores 00 80.
            return bytes[2] == 0 && bytes[3] == 0x80
        }

        private static func makeGrainTile(colourSpace: CGColorSpace) -> CGImage {
            // 220 x 220 grain as in the design reference; every pixel is a
            // deterministic LCG sample seeded with the design reference's 19.
            let side = 220
            guard let context = CGContext(data: nil, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: colourSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else {
                return placeholderImage(colourSpace: colourSpace)
            }
            var random = LinearCongruential(seed: 19)
            let rowBytes = context.bytesPerRow
            for y in 0..<side {
                let row = data.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in 0..<side {
                    let value = UInt8(clamping: Int((random.nextUnit() * 255).rounded()))
                    let offset = x * 4
                    row[offset] = value
                    row[offset + 1] = value
                    row[offset + 2] = value
                    row[offset + 3] = 255
                }
            }
            if let image = context.makeImage() { return image }
            return placeholderImage(colourSpace: colourSpace)
        }

        private static func placeholderImage(colourSpace: CGColorSpace) -> CGImage {
            let data = Data([0, 0, 0, 255])
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: 4, space: colourSpace,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else {
                // CGImage construction from constant valid data cannot fail;
                // the crash is unreachable but keeps the signature total.
                fatalError("unable to create placeholder image")
            }
            return image
        }
    }

    // MARK: - Deterministic randomness

    /// The design reference's linear congruential generator:
    /// seed = (1664525 * seed + 1013904223) mod 2^32, output seed / 2^32.
    fileprivate struct LinearCongruential {
        private var state: UInt32

        init(seed: Int) {
            state = UInt32(truncatingIfNeeded: seed)
        }

        init(seed: UInt32) {
            state = seed
        }

        mutating func nextUnit() -> Double {
            state = 1664525 &* state &+ 1013904223
            return Double(state) / 4294967296.0
        }

        mutating func next(in range: ClosedRange<Double>) -> Double {
            range.lowerBound + (range.upperBound - range.lowerBound) * nextUnit()
        }
    }

    // MARK: - Surface

    /// One decoration pass over a strip of the finished canvas.
    fileprivate struct Surface {
        let context: CGContext
        let plan: MobileFrameCompositionPlan
        let pixel: MobileFramePixelLayout
        let rowRange: Range<Int>

        var design: MobileFrameDesignLayout { plan.design }
        var preset: MobileFramePreset { plan.preset }
        var treatment: MobileFrameTreatment { plan.preset.painting }

        var scale: CGFloat { CGFloat(pixel.scale) }
        var canvasWidth: CGFloat { CGFloat(pixel.canvasWidth) }
        var canvasHeight: CGFloat { CGFloat(pixel.canvasHeight) }
        var photo: CGRect { design.photoRect }
        var photoWidth: CGFloat { CGFloat(design.photoSize.width) }
        var photoHeight: CGFloat { CGFloat(design.photoSize.height) }
        var rail: CGFloat { CGFloat(max(0, design.rail)) }
        var foot: CGFloat { CGFloat(max(0, design.foot)) }
        var simplified: Bool { max(pixel.canvasWidth, pixel.canvasHeight) < 500 }
        var designCanvasWidth: CGFloat { CGFloat(design.canvasSize.width) }
        var designCanvasHeight: CGFloat { CGFloat(design.canvasSize.height) }
        var isSixteenBit: Bool { context.bitsPerComponent == 16 }
        /// Local coordinate systems (rail sides are rotated) must not use the
        /// design-space visibility test.
        var culling = true

        // MARK: Framing

        /// Clip to the canvas minus the photo rectangle so decorations can
        /// never overwrite the inner image's pixels.
        func installCanvasClip() {
            let canvas = CGRect(x: 0, y: -CGFloat(rowRange.lowerBound),
                               width: canvasWidth, height: canvasHeight)
            let protected = CGRect(x: CGFloat(pixel.photoX),
                                   y: CGFloat(pixel.photoY - rowRange.lowerBound),
                                   width: CGFloat(pixel.photoWidth),
                                   height: CGFloat(pixel.photoHeight))
            let path = CGMutablePath()
            path.addRect(canvas)
            path.addRect(protected)
            context.addPath(path)
            context.clip(using: .evenOdd)
        }

        /// Backing colour below the mount, in canvas pixels, then design space.
        func paintBackground() {
            let canvas = CGRect(x: 0, y: -CGFloat(rowRange.lowerBound),
                               width: canvasWidth, height: canvasHeight)
            let background = preset.backgroundColour ?? plan.acrylicBackingColour
            context.setFillColor(background.cgColor)
            context.fill(canvas)
            installDesignTransform()
            fill(CGRect(x: 0, y: 0, width: design.canvasSize.width,
                       height: design.canvasSize.height), background)
        }

        func installDesignTransform() {
            let translateX = CGFloat(pixel.photoX) - photo.minX * scale
            let translateY = CGFloat(pixel.photoY) - photo.minY * scale
                - CGFloat(rowRange.lowerBound)
            context.translateBy(x: translateX, y: translateY)
            context.scaleBy(x: scale, y: scale)
        }

        // MARK: Visibility

        /// True when a design rectangle can contribute to the requested rows.
        func intersectsVisibleRows(_ rect: CGRect, margin: CGFloat = 2) -> Bool {
            let top = CGFloat(pixel.photoY) + (rect.minY - photo.minY) * scale
            let bottom = CGFloat(pixel.photoY) + (rect.maxY - photo.minY) * scale
            let visibleTop = CGFloat(rowRange.lowerBound) - margin
            let visibleBottom = CGFloat(rowRange.upperBound) + margin
            return bottom >= visibleTop && top <= visibleBottom
        }

        func shouldDraw(_ rect: CGRect, margin: CGFloat = 2) -> Bool {
            guard rect.width > 0, rect.height > 0 else { return false }
            return !culling || intersectsVisibleRows(rect, margin: margin)
        }

        // MARK: Primitives

        func fill(_ rect: CGRect, _ colour: MobileFrameColor) {
            guard rect.width > 0, rect.height > 0, shouldDraw(rect) else { return }
            context.setFillColor(colour.cgColor)
            context.fill(rect)
        }

        func fill(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
                  _ colour: MobileFrameColor) {
            fill(CGRect(x: x, y: y, width: width, height: height), colour)
        }

        func strokeLine(_ from: CGPoint, _ to: CGPoint, _ colour: MobileFrameColor,
                        _ width: CGFloat) {
            let rect = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                              width: abs(to.x - from.x), height: abs(to.y - from.y))
            guard shouldDraw(rect.insetBy(dx: -(width + 2), dy: -(width + 2))) else { return }
            context.saveGState()
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.beginPath()
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
            context.restoreGState()
        }

        func strokeRect(_ rect: CGRect, _ colour: MobileFrameColor, _ width: CGFloat) {
            guard shouldDraw(rect, margin: width + 2) else { return }
            context.saveGState()
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.beginPath()
            context.addRect(rect)
            context.strokePath()
            context.restoreGState()
        }

        func fillEllipse(_ rect: CGRect, _ colour: MobileFrameColor) {
            guard shouldDraw(rect) else { return }
            context.setFillColor(colour.cgColor)
            context.fillEllipse(in: rect)
        }

        func strokeEllipse(_ rect: CGRect, _ colour: MobileFrameColor, _ width: CGFloat) {
            guard shouldDraw(rect, margin: width + 2) else { return }
            context.saveGState()
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.beginPath()
            context.addEllipse(in: rect)
            context.strokePath()
            context.restoreGState()
        }

        func fillPath(_ path: CGPath, _ colour: MobileFrameColor) {
            guard shouldDraw(path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)) else { return }
            context.saveGState()
            context.setFillColor(colour.cgColor)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }

        func fillPolygon(_ points: [CGPoint], _ colour: MobileFrameColor) {
            guard points.count >= 3 else { return }
            fillPath(Surface.polygonPath(points), colour)
        }

        func strokePath(_ path: CGPath, _ colour: MobileFrameColor, _ width: CGFloat) {
            guard shouldDraw(path.boundingBoxOfPath.insetBy(dx: -(width + 2),
                                                           dy: -(width + 2))) else { return }
            context.saveGState()
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
        }

        /// Canvas-2D style linear gradient filling an axis-aligned rectangle.
        func fillGradient(_ rect: CGRect, colours: [MobileFrameColor],
                          from start: CGPoint, to end: CGPoint) {
            guard colours.count >= 2, shouldDraw(rect) else { return }
            guard let gradient = Surface.gradient(colours: colours,
                                                  space: SharedResources.shared.colourSpace) else {
                fill(rect, colours[0])
                return
            }
            context.saveGState()
            context.beginPath()
            context.addRect(rect)
            context.clip()
            context.drawLinearGradient(gradient, start: start, end: end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.restoreGState()
        }

        func strokeCircle(center: CGPoint, radius: CGFloat, _ colour: MobileFrameColor,
                          _ width: CGFloat) {
            let rect = CGRect(x: center.x - radius, y: center.y - radius,
                              width: radius * 2, height: radius * 2)
            guard shouldDraw(rect, margin: width + 2) else { return }
            context.saveGState()
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.beginPath()
            context.addEllipse(in: rect)
            context.strokePath()
            context.restoreGState()
        }

        /// The design reference's speck: a tiled deterministic noise pattern.
        func speck(_ rect: CGRect, alpha: CGFloat) {
            guard !simplified, alpha > 0, shouldDraw(rect) else { return }
            guard let pattern = Surface.makeGrainPattern(deviceScale: scale) else { return }
            guard let patternSpace = CGColorSpace(patternBaseSpace: nil) else { return }
            context.saveGState()
            context.setAlpha(alpha)
            context.setFillColorSpace(patternSpace)
            context.setFillPattern(pattern, colorComponents: [])
            context.fill(rect)
            context.restoreGState()
        }

        /// The design reference's ring: a rectangle that extends margin design
        /// units around the photo.
        func ring(_ margin: CGFloat, _ colour: MobileFrameColor) {
            fill(photo.insetBy(dx: -margin, dy: -margin), colour)
        }

        // MARK: Path helpers

        static func polygonPath(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            guard let first = points.first else { return path }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
            return path
        }

        static func rectPath(_ rect: CGRect) -> CGPath {
            CGPath(rect: rect, transform: nil)
        }

        static func circlePath(center: CGPoint, radius: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                     width: radius * 2, height: radius * 2), transform: nil)
        }

        static func gradient(colours: [MobileFrameColor], space: CGColorSpace) -> CGGradient? {
            let cgColours = colours.map(\.cgColor)
            return CGGradient(colorsSpace: space, colors: cgColours as CFArray, locations: nil)
        }

        // MARK: Grain pattern

        static func makeGrainPattern(deviceScale: CGFloat) -> CGPattern? {
            guard deviceScale > 0, deviceScale.isFinite else { return nil }
            let tile = SharedResources.shared.grainTile
            var callbacks = CGPatternCallbacks(version: 0,
                                               drawPattern: mobileFrameGrainTileDraw,
                                               releaseInfo: mobileFrameGrainTileRelease)
            let info = Unmanaged.passRetained(tile).toOpaque()
            let pattern = withUnsafePointer(to: &callbacks) { pointer -> CGPattern? in
                CGPattern(info: info,
                          bounds: CGRect(x: 0, y: 0, width: 220, height: 220),
                          matrix: CGAffineTransform(scaleX: 1 / deviceScale,
                                                    y: 1 / deviceScale),
                          xStep: 220, yStep: 220,
                          tiling: .constantSpacing,
                          isColored: true,
                          callbacks: pointer)
            }
            if pattern == nil {
                Unmanaged<CGImage>.fromOpaque(info).release()
            }
            return pattern
        }

    }

    // MARK: - Colour literals

    /// Parses the design reference's CSS-style hex colours, including 3- and
    /// 4-digit shorthand (for example #0004 is #00000044).
    static func paint(_ hex: String) -> MobileFrameColor {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 || value.count == 4 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        return MobileFrameColor(hex: value) ?? .black
    }

    static func paint(red: Double, green: Double, blue: Double, alpha: Double = 1) -> MobileFrameColor {
        MobileFrameColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    static func paint(_ hex: String, alpha: Double) -> MobileFrameColor {
        paint(hex).withAlpha(alpha)
    }
}

extension MobileFrameCompositor.Surface {

    // MARK: - Background, material and structure layers

    /// Canvas-2D paint() port, layer by layer, in the reference's order.
    func paintDecorations() {
        if plan.preset.backgroundColour != nil {
            speck(CGRect(x: rail, y: rail,
                         width: designCanvasWidth - rail * 2,
                         height: designCanvasHeight - rail * 2),
                  alpha: (treatment == .seal || treatment == .archive) ? 0.075 : 0.035)
            if treatment == .linen || treatment == .deckle { drawWeave() }
            drawRail()
            if rail > 0 {
                let structural: CGFloat = (treatment == .tray || treatment == .shadow || treatment == .deckle) ? 49 : 23
                drawBoxShade(size: structural, strength: treatment == .shadow ? 0.63 : 0.32)
            }
        }
        switch treatment {
        case .bevel:
            drawBevel(inset: 0, bold: false)
        case .silverline:
            ring(14, MobileFrameCompositor.paint("#bbbcb6"))
            ring(10, MobileFrameCompositor.paint("#1a1a19"))
            ring(7, MobileFrameCompositor.paint("#363536"))
            drawPhotoOutlineEdge(offset: 14, colour: MobileFrameCompositor.paint("#1118"), width: 1.5)
        case .goldline:
            ring(14, MobileFrameCompositor.paint("#d8c38c"))
            ring(10, MobileFrameCompositor.paint("#645237"))
            ring(7, MobileFrameCompositor.paint("#b29452"))
            drawPhotoOutlineEdge(offset: 14, colour: MobileFrameCompositor.paint("#1118"), width: 1.5)
        case .double:
            drawBevel(inset: 22, bold: true)
            ring(22, MobileFrameCompositor.paint("#68242b"))
            drawBevel(inset: 0, bold: false)
        case .linen:
            ring(18, MobileFrameCompositor.paint("#54321c"))
            ring(15, MobileFrameCompositor.paint("#997259"))
            ring(12, MobileFrameCompositor.paint("#5a3926"))
            ring(6, MobileFrameCompositor.paint("#281e19"))
            ring(3, MobileFrameCompositor.paint("#d0a36f"))
        case .shadow, .tray, .corners, .acrylic:
            drawFloatingMount()
        case .deckle:
            drawDecklePaper()
        case .seal:
            drawBevel(inset: 0, bold: false)
        case .plaque:
            drawBevel(inset: 0, bold: false)
        case .index:
            drawIndexRule()
            if let accent = plan.indexAccentRect {
                fill(accent, MobileFrameCompositor.paint("#c43d24"))
            }
        case .archive:
            drawArchiveRule()
        case .signature:
            break
        }
    }

    // MARK: Material: rail

    func drawRail() {
        guard rail > 0 else { return }
        guard let hexes = MobileFrameCatalog.railPalettes[preset.rail], hexes.count >= 2 else { return }
        let colours = hexes.map(MobileFrameCompositor.paint)
        // Rail sides are drawn in their own rotated frame; design-space
        // visibility culling does not apply there.
        var local = self
        local.culling = false
        let width = designCanvasWidth
        let height = designCanvasHeight
        let lengthWidth = photoWidth
        let railWidth = rail
        let overlays = ["#ffffff0d", "#0000000a", "#00000015", "#ffffff06"]
        let wood = preset.rail.isWood
        for side in 0..<4 {
            let origin: CGPoint
            switch side {
            case 0: origin = CGPoint(x: 0, y: 0)
            case 1: origin = CGPoint(x: width, y: 0)
            case 2: origin = CGPoint(x: width, y: height)
            default: origin = CGPoint(x: 0, y: height)
            }
            let length = side % 2 == 0 ? width : height
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.rotate(by: CGFloat(side) * .pi / 2)
            let clipPath = CGMutablePath()
            clipPath.move(to: CGPoint(x: -0.5, y: -0.5))
            clipPath.addLine(to: CGPoint(x: length + 0.5, y: -0.5))
            clipPath.addLine(to: CGPoint(x: length - railWidth + 0.3, y: railWidth + 0.5))
            clipPath.addLine(to: CGPoint(x: railWidth - 0.3, y: railWidth + 0.5))
            clipPath.closeSubpath()
            context.addPath(clipPath)
            context.clip()
            if let gradient = MobileFrameCompositor.Surface.gradient(colours: colours,
                                               space: MobileFrameCompositor.SharedResources.shared.colourSpace) {
                context.saveGState()
                context.beginPath()
                context.addRect(CGRect(x: -1, y: -1, width: length + 2, height: railWidth + 2))
                context.clip()
                context.drawLinearGradient(gradient,
                                           start: CGPoint(x: 0, y: 0),
                                           end: CGPoint(x: 0, y: railWidth),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                context.restoreGState()
            }
            local.fill(CGRect(x: 0, y: 0, width: length, height: railWidth),
                       MobileFrameCompositor.paint(overlays[side]))
            if wood && !simplified {
                local.drawWoodGrain(length: length, side: side)
            }
            if preset.rail == .silver {
                local.drawBrushedMetal(length: length, side: side)
            }
            if preset.rail == .gold {
                local.drawGoldBeads(length: length)
                local.speck(CGRect(x: 0, y: 0, width: length, height: railWidth), alpha: 0.13)
            }
            local.fill(x: 0, y: 0.6, width: length, height: 1.1,
                       MobileFrameCompositor.paint("#ffffff48"))
            local.fill(x: 0, y: railWidth - 2, width: length, height: 2,
                       MobileFrameCompositor.paint("#0004"))
            local.strokeLine(CGPoint(x: 0, y: 0), CGPoint(x: railWidth, y: railWidth),
                             MobileFrameCompositor.paint("#1f130765"), 1.25)
            context.restoreGState()
        }
        _ = lengthWidth
    }

    func drawWoodGrain(length: CGFloat, side: Int) {
        var random = MobileFrameCompositor.LinearCongruential(seed: 259 + preset.number * 8 + side)
        let count = Int(rail * 3)
        guard count > 0 else { return }
        for _ in 0..<count {
            let position = CGFloat(random.nextUnit()) * rail
            let amplitude = CGFloat(random.nextUnit()) * 2.2
            let start = CGFloat(random.nextUnit()) * length * 0.8 - 250
            let path = CGMutablePath()
            path.move(to: CGPoint(x: start, y: position))
            var cursor = start
            while cursor <= length + 80 {
                let control = CGPoint(x: cursor + 40,
                                      y: position + amplitude * CGFloat(random.nextUnit() - 0.5))
                let end = CGPoint(x: cursor + 95,
                                  y: position + amplitude * CGFloat(random.nextUnit() - 0.5))
                path.addQuadCurve(to: end, control: control)
                cursor += 95
            }
            let warm = random.nextUnit() > 0.45
            let alpha = warm ? 0.035 + random.nextUnit() * 0.22
                             : 0.025 + random.nextUnit() * 0.17
            let lineWidth = 0.15 + CGFloat(random.nextUnit()) * 1.55
            let colour: MobileFrameColor
            if warm {
                colour = MobileFrameColor(red: 64.0 / 255, green: 28.0 / 255,
                                          blue: 7.0 / 255, alpha: alpha)
            } else {
                colour = MobileFrameColor(red: 255.0 / 255, green: 228.0 / 255,
                                          blue: 179.0 / 255, alpha: alpha)
            }
            strokePath(path, colour, lineWidth)
        }
    }

    func drawBrushedMetal(length: CGFloat, side: Int) {
        var random = MobileFrameCompositor.LinearCongruential(seed: 1009 + preset.number * 8 + side)
        var offset: CGFloat = 0
        while offset < rail {
            let light = random.nextUnit() > 0.5
            strokeLine(CGPoint(x: 0, y: offset), CGPoint(x: length, y: offset),
                       MobileFrameCompositor.paint(light ? "#ffffff44" : "#1111111a"), 0.32)
            offset += 0.7
        }
    }

    func drawGoldBeads(length: CGFloat) {
        let radius: CGFloat = 1.6
        var offset: CGFloat = 0
        while offset < length {
            fillEllipse(CGRect(x: offset - radius, y: rail * 0.54 - radius,
                               width: radius * 2, height: radius * 2),
                        MobileFrameCompositor.paint("#ffe6ae99"))
            offset += 6
        }
    }

    // MARK: Material: inner wall shading

    func drawBoxShade(size: CGFloat, strength: Double) {
        guard size > 0 else { return }
        var local = self
        local.culling = false
        let ratios: [CGFloat] = [1, 0.28, 0.17, 0.66]
        let origins = [CGPoint(x: rail, y: rail),
                       CGPoint(x: designCanvasWidth - rail, y: rail),
                       CGPoint(x: designCanvasWidth - rail, y: designCanvasHeight - rail),
                       CGPoint(x: rail, y: designCanvasHeight - rail)]
        for side in 0..<4 {
            context.saveGState()
            context.translateBy(x: origins[side].x, y: origins[side].y)
            context.rotate(by: CGFloat(side) * .pi / 2)
            let band = size * ratios[side]
            let length = (side % 2 == 0 ? designCanvasWidth : designCanvasHeight) - rail * 2
            let colours = [
                MobileFrameColor(red: 22.0 / 255, green: 14.0 / 255, blue: 5.0 / 255, alpha: strength),
                MobileFrameColor(red: 22.0 / 255, green: 14.0 / 255, blue: 5.0 / 255, alpha: strength * 0.32),
                MobileFrameColor(red: 22.0 / 255, green: 14.0 / 255, blue: 5.0 / 255, alpha: strength * 0.08),
                MobileFrameColor(red: 22.0 / 255, green: 14.0 / 255, blue: 5.0 / 255, alpha: 0),
            ]
            local.fillGradient(CGRect(x: 0, y: 0, width: length, height: band),
                               colours: colours, from: CGPoint(x: 0, y: 0),
                               to: CGPoint(x: 0, y: band))
            context.restoreGState()
        }
    }

    // MARK: Material: bevel / mat / paper edges

    func drawBevel(inset: CGFloat, bold: Bool) {
        let core: CGFloat = bold ? 8 : 5
        let left = photo.minX - inset
        let top = photo.minY - inset
        let width = photo.width + inset * 2
        let height = photo.height + inset * 2
        fill(x: left - core, y: top - core,
             width: width + core * 2, height: height + core * 2,
             MobileFrameCompositor.paint("#fffdf4"))
        fillPolygon([CGPoint(x: left - core, y: top - core),
                     CGPoint(x: left + width + core, y: top - core),
                     CGPoint(x: left + width, y: top),
                     CGPoint(x: left, y: top)],
                    MobileFrameCompositor.paint("#a7a192"))
        fillPolygon([CGPoint(x: left - core, y: top - core),
                     CGPoint(x: left, y: top),
                     CGPoint(x: left, y: top + height),
                     CGPoint(x: left - core, y: top + height + core)],
                    MobileFrameCompositor.paint("#bdb9ad"))
        strokeRect(CGRect(x: left - core, y: top - core,
                          width: width + core * 2, height: height + core * 2),
                   MobileFrameCompositor.paint("#4436213a"), 1)
        strokeRect(CGRect(x: left, y: top, width: width, height: height),
                   MobileFrameCompositor.paint("#20180d45"), 1.6)
    }

    func drawPhotoOutlineEdge(offset: CGFloat, colour: MobileFrameColor, width: CGFloat) {
        strokeRect(photo.insetBy(dx: -offset, dy: -offset), colour, width)
    }

    // MARK: Material: linen weave

    func drawWeave() {
        guard !simplified else { return }
        let width = designCanvasWidth
        let height = designCanvasHeight
        var random = MobileFrameCompositor.LinearCongruential(seed: 259 + preset.number * 64 + 5)
        var x = rail
        while x < width - rail {
            let light = random.nextUnit() > 0.5
            let colour = MobileFrameCompositor.paint(light ? "#4a392a20" : "#fffae63a")
            let lineWidth = 0.4 + CGFloat(random.nextUnit()) * 1.2
            strokeLine(CGPoint(x: x, y: rail), CGPoint(x: x, y: height - rail), colour, lineWidth)
            x += 2 + CGFloat(random.nextUnit()) * 2
        }
        var y = rail
        while y < height - rail {
            let light = random.nextUnit() > 0.5
            let colour = MobileFrameCompositor.paint(light ? "#3926191e" : "#fffcee47")
            let lineWidth = 0.5 + CGFloat(random.nextUnit())
            strokeLine(CGPoint(x: rail, y: y), CGPoint(x: width - rail, y: y), colour, lineWidth)
            y += 2 + CGFloat(random.nextUnit()) * 2
        }
    }

    // MARK: Structure: floating mounts

    func drawFloatingMount() {
        let margin: CGFloat
        switch treatment {
        case .tray: margin = 3
        case .acrylic: margin = 5
        case .corners: margin = 35
        default: margin = 32
        }
        if treatment == .acrylic {
            drawAcrylic(margin: margin)
        }
        let shadowBlur: CGFloat = treatment == .tray ? 11 : 19
        drawFloatingShadow(margin: margin, blur: shadowBlur)
        let paper = treatment == .tray
            ? MobileFrameCompositor.paint("#bbb7ad")
            : MobileFrameCompositor.paint("#f9f8f1")
        fill(photo.insetBy(dx: -margin, dy: -margin), paper)
        if treatment == .corners {
            drawPhotoCorners(margin: margin)
        }
    }

    func drawFloatingShadow(margin: CGFloat, blur: CGFloat) {
        let paper = photo.insetBy(dx: -margin, dy: -margin)
        drawSoftShadow(path: MobileFrameCompositor.Surface.rectPath(paper),
                       offset: CGSize(width: 6, height: 12),
                       blur: blur,
                       colour: MobileFrameCompositor.paint("#100b06a8"))
    }

    func drawAcrylic(margin: CGFloat) {
        let width = designCanvasWidth
        let height = designCanvasHeight
        fill(CGRect(x: 0, y: 0, width: width, height: height),
             MobileFrameCompositor.paint("#def7f944"))
        strokeRect(CGRect(x: 5, y: 5, width: width - 10, height: height - 10),
                   MobileFrameCompositor.paint("#4e6e7177"), 8)
        strokeRect(CGRect(x: 9, y: 9, width: width - 18, height: height - 18),
                   MobileFrameCompositor.paint("#faffffcc"), 3)
        fillPolygon([CGPoint(x: 0, y: 0),
                     CGPoint(x: width * 0.72, y: 0),
                     CGPoint(x: width * 0.2, y: height),
                     CGPoint(x: 0, y: height)],
                    MobileFrameCompositor.paint("#ffffff26"))
        let gradientHexes = ["#545650", "#eef3ee", "#969993", "#d5d8d4", "#626562"]
        let boltColours = gradientHexes.map(MobileFrameCompositor.paint)
        for boltX in [photo.minX / 2, width - photo.minX / 2] {
            for boltY in [photo.minY / 2, height - photo.minY / 2] {
                let centre = CGPoint(x: boltX, y: boltY)
                drawSoftShadow(path: MobileFrameCompositor.Surface.circlePath(center: centre, radius: 14),
                               offset: CGSize(width: 2, height: 3), blur: 5,
                               colour: MobileFrameCompositor.paint("#12181277"))
                let rect = CGRect(x: centre.x - 14, y: centre.y - 14, width: 28, height: 28)
                fillGradient(rect, colours: boltColours,
                             from: CGPoint(x: centre.x - 9, y: centre.y - 9),
                             to: CGPoint(x: centre.x + 10, y: centre.y + 10))
                strokeCircle(center: centre, radius: 14,
                             MobileFrameCompositor.paint("#555953"), 1)
                strokeLine(CGPoint(x: centre.x - 6, y: centre.y + 4),
                           CGPoint(x: centre.x + 6, y: centre.y - 4),
                           MobileFrameCompositor.paint("#50544d"), 1.7)
            }
        }
        _ = margin
    }

    func drawPhotoCorners(margin: CGFloat) {
        let triangle = [CGPoint(x: -4, y: -4), CGPoint(x: 63, y: -4), CGPoint(x: -4, y: 63)]
        for scaleX in [-1.0, 1.0] {
            for scaleY in [-1.0, 1.0] {
                let originX = scaleX == 1 ? photo.minX - margin : photo.maxX + margin
                let originY = scaleY == 1 ? photo.minY - margin : photo.maxY + margin
                let mapped = triangle.map { point in
                    CGPoint(x: originX + CGFloat(scaleX) * point.x,
                            y: originY + CGFloat(scaleY) * point.y)
                }
                let path = MobileFrameCompositor.Surface.polygonPath(mapped)
                drawSoftShadow(path: path, offset: CGSize(width: 2, height: 2), blur: 4,
                               colour: MobileFrameCompositor.paint("#1009"))
                fillPath(path, MobileFrameCompositor.paint("#2a2824"))
                strokeLine(CGPoint(x: originX, y: originY + CGFloat(scaleY) * 48),
                           CGPoint(x: originX + CGFloat(scaleX) * 48, y: originY),
                           MobileFrameCompositor.paint("#79756c"), 1.6)
            }
        }
    }

    func drawDecklePaper() {
        let margin: CGFloat = 49
        let left = photo.minX - margin
        let top = photo.minY - margin
        let right = photo.maxX + margin
        let bottom = photo.maxY + margin
        var random = MobileFrameCompositor.LinearCongruential(seed: 259 + preset.number * 64 + 11)
        let sides = [(CGPoint(x: left, y: top), CGPoint(x: right, y: top)),
                     (CGPoint(x: right, y: top), CGPoint(x: right, y: bottom)),
                     (CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom)),
                     (CGPoint(x: left, y: bottom), CGPoint(x: left, y: top))]
        var points: [CGPoint] = []
        for (start, end) in sides {
            let count = hypot(end.x - start.x, end.y - start.y) / 2
            let horizontal = start.y == end.y
            var index: CGFloat = 0
            while index < count {
                let jitter = (CGFloat(random.nextUnit()) - 0.5) * 5
                    + sin(index * 0.142) * 1.65
                    + cos(index * 0.043) * 1.35
                let fraction = count > 0 ? index / count : 0
                let point = CGPoint(x: start.x + (end.x - start.x) * fraction + (horizontal ? 0 : jitter),
                                    y: start.y + (end.y - start.y) * fraction + (horizontal ? jitter : 0))
                points.append(point)
                index += 1
            }
        }
        let paper = MobileFrameCompositor.Surface.polygonPath(points)
        drawSoftShadow(path: paper, offset: CGSize(width: 4, height: 9), blur: 15,
                       colour: MobileFrameCompositor.paint("#30210e88"))
        fillPath(paper, MobileFrameCompositor.paint("#fffef6"))
        context.saveGState()
        context.addPath(paper)
        context.clip()
        speck(CGRect(x: left - 6, y: top - 6,
                     width: (right - left) + 12, height: (bottom - top) + 12), alpha: 0.099)
        context.restoreGState()
    }

    // MARK: Structure: rules for index and archive

    func drawIndexRule() {
        let ruleY = photo.maxY + foot * 0.2
        strokeLine(CGPoint(x: photo.minX, y: ruleY), CGPoint(x: photo.maxX, y: ruleY),
                   MobileFrameCompositor.paint("#242420"), 1.6)
    }

    func drawArchiveRule() {
        let ruleY = photo.maxY + foot * 0.23
        strokeLine(CGPoint(x: photo.minX, y: ruleY), CGPoint(x: photo.maxX, y: ruleY),
                   MobileFrameCompositor.paint("#36332d"), 1.5)
    }

    // MARK: Structure: brass plaque plate

    func drawPlaquePlate(_ rect: CGRect) {
        let scale = min(1, foot / 145)
        drawSoftShadow(path: MobileFrameCompositor.Surface.rectPath(rect),
                       offset: CGSize(width: 1, height: 4), blur: 6,
                       colour: MobileFrameCompositor.paint("#08060270"))
        let colours = ["#e1c584", "#b79458", "#d9bf83", "#b3965c"].map(MobileFrameCompositor.paint)
        fillGradient(rect, colours: colours,
                     from: CGPoint(x: rect.midX, y: rect.minY),
                     to: CGPoint(x: rect.midX, y: rect.maxY))
        strokeRect(rect.insetBy(dx: 6 * scale, dy: 6 * scale),
                   MobileFrameCompositor.paint("#6a512e"), 1.2)
        speck(rect.insetBy(dx: 1, dy: 1), alpha: 0.14)
    }

    // MARK: Structure: decorative archive barcode

    func drawBarcode(_ barcode: MobileFrameBarcodePlacement) {
        let rect = barcode.rect
        guard rect.width > 0, rect.height > 0, shouldDraw(rect) else { return }
        var random = MobileFrameCompositor.LinearCongruential(seed: MobileFrameCompositor.Surface.stableSeed(barcode.seed))
        var x = rect.minX
        let limit = rect.maxX
        while x < limit {
            let width = 1 + CGFloat(random.nextUnit()) * 2.8
            fill(CGRect(x: x, y: rect.minY, width: width, height: rect.height), barcode.ink)
            x += 2 + CGFloat(random.nextUnit()) * 5
        }
    }

    /// FNV-1a over the printed field value: a stable decorative seed that does
    /// not depend on Swift hashing.
    static func stableSeed(_ value: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in value.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash
    }

    // MARK: Structure: animated content

    func paintResolvedContent(signatureImage: CGImage?) {
        switch treatment {
        case .seal:
            for vertical in plan.verticalTexts where canDraw(vertical) {
                MobileFrameTypography.draw(vertical, in: context)
            }
            for text in plan.texts where canDraw(text) {
                MobileFrameTypography.draw(text, in: context)
            }
            if let seal = plan.seal { drawSeal(seal) }
        case .index:
            for text in plan.texts where canDraw(text) {
                MobileFrameTypography.draw(text, in: context)
            }
        case .archive:
            for text in plan.texts where canDraw(text) {
                MobileFrameTypography.draw(text, in: context)
            }
            if let barcode = plan.barcode { drawBarcode(barcode) }
        case .plaque:
            if let plaqueRect = plan.plaqueRect { drawPlaquePlate(plaqueRect) }
            for text in plan.texts where canDraw(text) {
                MobileFrameTypography.draw(text, in: context)
            }
        default:
            for text in plan.texts where canDraw(text) {
                MobileFrameTypography.draw(text, in: context)
            }
        }
        if let signature = plan.signature {
            drawSignature(signature, image: signatureImage)
        }
    }

    // MARK: Content: seal

    // MARK: Seal (08 印泥)

    /// White-on-cinnabar seal with a chipped mask edge, cinnabar gradients,
    /// grain and Han characters laid out one-to-four per the design sheet. The
    /// whole drawing is in design coordinates, stays horizontal and never
    /// allocates a bitmap larger than the strip.
    func drawSeal(_ seal: MobileFrameSealPlacement) {
        if let preset = seal.preset,
           let stamp = try? MobileSealRenderer.shared.stamp(seal.text, preset) {
            drawImageUpright(stamp.image, in: seal.rect)
            return
        }
        // Compatibility renderer for saved square seals.

        let rect = seal.rect
        guard rect.width > 1, rect.height > 1, shouldDraw(rect, margin: 12) else { return }
        let path = sealPath(rect: rect, seed: seal.style.edgeSeed)
        context.saveGState()
        // Very light ink bleed outside the chipped edge.
        context.saveGState()
        context.setShadow(offset: .zero, blur: max(0.4, rect.width * 0.018),
                          color: MobileFrameCompositor.paint(red: 0.32, green: 0.07,
                                                             blue: 0.04, alpha: 0.30).cgColor)
        context.addPath(path)
        context.setFillColor(seal.fill.cgColor)
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.clip()
        context.setFillColor(seal.fill.cgColor)
        context.fill(rect)
        paintSealCinnabar(rect: rect, seal: seal)
        paintSealGrain(rect: rect, seal: seal)
        // Dark inner rim; clipped to the mask so it reads as pressed ink.
        context.addPath(path)
        context.setLineWidth(max(0.5, rect.width * 0.045))
        context.setStrokeColor(MobileFrameCompositor.paint(red: 0.27, green: 0.06,
                                                           blue: 0.03, alpha: 0.42).cgColor)
        context.strokePath()
        paintSealCharacters(rect: rect, seal: seal)
        context.restoreGState()
    }

    private func paintSealCinnabar(rect: CGRect, seal: MobileFrameSealPlacement) {
        let space = CGColorSpaceCreateDeviceRGB()
        let clear = seal.fill.withAlpha(0).cgColor
        guard let light = CGGradient(colorsSpace: space,
                                     colors: [MobileFrameCompositor.paint(red: 1, green: 1,
                                                                           blue: 1, alpha: 0.15).cgColor,
                                              clear] as CFArray,
                                     locations: [0, 1]),
              let shade = CGGradient(colorsSpace: space,
                                     colors: [MobileFrameCompositor.paint(red: 0.20, green: 0.03,
                                                                           blue: 0.01, alpha: 0.34).cgColor,
                                              clear] as CFArray,
                                     locations: [0, 1]) else { return }
        context.drawRadialGradient(light,
                                   startCenter: CGPoint(x: rect.minX + rect.width * 0.20,
                                                        y: rect.minY + rect.height * 0.16),
                                   startRadius: 0,
                                   endCenter: CGPoint(x: rect.minX + rect.width * 0.20,
                                                      y: rect.minY + rect.height * 0.16),
                                   endRadius: rect.width * 0.78,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.drawRadialGradient(shade,
                                   startCenter: CGPoint(x: rect.minX + rect.width * 0.82,
                                                        y: rect.minY + rect.height * 0.86),
                                   startRadius: 0,
                                   endCenter: CGPoint(x: rect.minX + rect.width * 0.82,
                                                      y: rect.minY + rect.height * 0.86),
                                   endRadius: rect.width * 0.82,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func paintSealGrain(rect: CGRect, seal: MobileFrameSealPlacement) {
        var random = MobileFrameCompositor.LinearCongruential(
            seed: seal.style.edgeSeed &* 2654435761 &+ 17)
        let count = max(24, Int(rect.width * rect.height * 0.16))
        for _ in 0..<count {
            let x = rect.minX + CGFloat(random.nextUnit()) * rect.width
            let y = rect.minY + CGFloat(random.nextUnit()) * rect.height
            let size = rect.width * (0.004 + CGFloat(random.nextUnit()) * 0.012)
            let warm = random.nextUnit() > 0.72
            let colour = warm
                ? MobileFrameCompositor.paint(red: 0.86, green: 0.43, blue: 0.26,
                                              alpha: 0.05 + random.nextUnit() * 0.06)
                : MobileFrameCompositor.paint(red: 0.20, green: 0.03, blue: 0.01,
                                              alpha: 0.04 + random.nextUnit() * 0.07)
            context.setFillColor(colour.cgColor)
            context.fill(CGRect(x: x, y: y, width: size, height: size * 1.4))
        }
    }

    private func sealPath(rect: CGRect, seed: UInt32) -> CGPath {
        var random = MobileFrameCompositor.LinearCongruential(seed: seed)
        let amplitude = rect.width * 0.016
        let inset = rect.width * 0.012
        let left = rect.minX + inset, right = rect.maxX - inset
        let top = rect.minY + inset, bottom = rect.maxY - inset
        let segments = 9
        var points: [CGPoint] = []
        func edge(_ from: CGPoint, _ to: CGPoint, count: Int) {
            for index in 0..<count {
                let t = CGFloat(index) / CGFloat(count)
                let wobble = (CGFloat(random.nextUnit()) - 0.5) * amplitude
                let chip = random.nextUnit() < 0.16
                    ? (CGFloat(random.nextUnit()) * amplitude * 2.2) : 0
                let x = from.x + (to.x - from.x) * t
                let y = from.y + (to.y - from.y) * t
                if from.y == to.y { points.append(CGPoint(x: x, y: y + wobble + chip)) }
                else { points.append(CGPoint(x: x + wobble + chip, y: y)) }
            }
        }
        edge(CGPoint(x: left, y: top), CGPoint(x: right, y: top), count: segments)
        edge(CGPoint(x: right, y: top), CGPoint(x: right, y: bottom), count: segments)
        edge(CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom), count: segments)
        edge(CGPoint(x: left, y: bottom), CGPoint(x: left, y: top), count: segments)
        let path = CGMutablePath()
        if let first = points.first {
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
        }
        return path
    }

    private func paintSealCharacters(rect: CGRect, seal: MobileFrameSealPlacement) {
        let characters = Array(seal.text.prefix(4))
        guard !characters.isEmpty,
              let fontName = MobileFrameFontRegistry.availableSealFontName(seal.font) else { return }
        let inner = rect.insetBy(dx: rect.width * 0.0833, dy: rect.height * 0.0833)
        let cellW = inner.width / 2, cellH = inner.height / 2
        var targets: [CGRect] = []
        switch characters.count {
        case 1:
            let width = inner.width * 0.58, height = inner.height * 0.78
            targets = [CGRect(x: inner.midX - width / 2, y: inner.midY - height / 2,
                              width: width, height: height)]
        case 2:
            targets = [
                sealTarget(cx: inner.midX + cellW / 2, cy: inner.midY,
                           width: inner.width * 0.42, height: inner.height * 0.74),
                sealTarget(cx: inner.minX + cellW / 2, cy: inner.midY,
                           width: inner.width * 0.42, height: inner.height * 0.74)
            ]
        case 3:
            targets = [
                sealTarget(cx: inner.midX + cellW / 2, cy: inner.midY,
                           width: inner.width * 0.42, height: inner.height * 0.78),
                sealTarget(cx: inner.minX + cellW / 2, cy: inner.minY + cellH / 2,
                           width: inner.width * 0.30, height: inner.height * 0.42),
                sealTarget(cx: inner.minX + cellW / 2, cy: inner.minY + cellH * 1.5,
                           width: inner.width * 0.30, height: inner.height * 0.42)
            ]
        default:
            targets = [
                sealTarget(cx: inner.midX + cellW / 2, cy: inner.minY + cellH / 2,
                           width: inner.width * 0.42, height: inner.height * 0.42),
                sealTarget(cx: inner.midX + cellW / 2, cy: inner.minY + cellH * 1.5,
                           width: inner.width * 0.42, height: inner.height * 0.42),
                sealTarget(cx: inner.minX + cellW / 2, cy: inner.minY + cellH / 2,
                           width: inner.width * 0.42, height: inner.height * 0.42),
                sealTarget(cx: inner.minX + cellW / 2, cy: inner.minY + cellH * 1.5,
                           width: inner.width * 0.42, height: inner.height * 0.42)
            ]
        }
        context.saveGState()
        context.setFillColor(seal.ink.cgColor)
        context.setShadow(offset: .zero, blur: max(0.15, rect.width * 0.006),
                          color: MobileFrameCompositor.paint(red: 0.30, green: 0.08,
                                                             blue: 0.04, alpha: 0.42).cgColor)
        // Prefer the selected face, then fall back through the other embedded
        // seal faces so a character outside a narrow font's coverage still
        // prints instead of leaving a blank cell.
        var candidates = [fontName]
        for face in MobileSealFont.allCases {
            if let name = MobileFrameFontRegistry.availableSealFontName(face),
               !candidates.contains(name) { candidates.append(name) }
        }
        for (index, character) in characters.enumerated() where index < targets.count {
            var glyphPath: CGPath?
            for candidate in candidates {
                if let path = sealGlyphPath(String(character), fontName: candidate) {
                    glyphPath = path
                    break
                }
            }
            guard let glyphPath else { continue }
            let bounds = glyphPath.boundingBoxOfPath
            guard bounds.width > 0.001, bounds.height > 0.001 else { continue }
            let target = targets[index]
            let sx = target.width / bounds.width
            let sy = target.height / bounds.height
            var transform = CGAffineTransform(
                a: sx, b: 0, c: 0, d: -sy,
                tx: target.midX - bounds.midX * sx,
                ty: target.midY + bounds.midY * sy)
            if let transformed = glyphPath.copy(using: &transform) {
                context.addPath(transformed)
                context.fillPath()
            }
        }
        context.restoreGState()
    }

    private func sealTarget(cx: CGFloat, cy: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: cx - width / 2, y: cy - height / 2, width: width, height: height)
    }

    private func sealGlyphPath(_ text: String, fontName: String) -> CGPath? {
        let font = CTFontCreateWithName(fontName as CFString, 120, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(font, glyphs[index], nil) else { continue }
                var translation = CGAffineTransform(translationX: positions[index].x,
                                                    y: positions[index].y)
                if let moved = glyph.copy(using: &translation) { path.addPath(moved) }
            }
        }
        return path.isEmpty ? nil : path
    }

    // MARK: Content: personal signature

    func drawSignature(_ signature: MobileFrameSignaturePlacement, image: CGImage?) {
        guard signature.opacity > 0 else { return }
        switch signature.kind {
        case .none:
            return
        case .text:
            guard let line = signature.textLine, !line.text.isEmpty else { return }
            let reference = MobileFrameTypography.measurer.measureLine(
                line.text, family: signature.family, size: 100, weight: signature.weight)
            guard reference.height > 0, line.height > 0 else { return }
            let size = min(max(100 * line.height / reference.height, 0.5), 4000)
            var placed = line
            placed.origin = CGPoint(x: signature.rect.minX, y: signature.rect.minY)
            let resolved = MobileFrameResolvedText(field: .author,
                                                   family: signature.family,
                                                   size: size,
                                                   color: signature.color,
                                                   lines: [placed],
                                                   rotation: 0,
                                                   weight: signature.weight)
            guard canDraw(resolved) else { return }
            MobileFrameTypography.draw(resolved, in: context, alpha: signature.opacity)
        case .png:
            guard let image, let asset = signature.asset else { return }
            drawSignatureImage(image, asset: asset, signature: signature)
        }
    }

    func drawSignatureImage(_ image: CGImage, asset: MobileFrameSignatureAsset,
                            signature: MobileFrameSignaturePlacement) {
        let visible = signature.rect
        guard visible.width > 0, visible.height > 0, shouldDraw(visible) else { return }
        guard asset.visibleWidth > 0, asset.visibleHeight > 0,
              asset.pixelWidth > 0, asset.pixelHeight > 0 else { return }
        let scaleX = visible.width / CGFloat(asset.visibleWidth)
        let scaleY = visible.height / CGFloat(asset.visibleHeight)
        let destination = CGRect(x: visible.minX - CGFloat(asset.visibleLeft) * scaleX,
                                 y: visible.minY - CGFloat(asset.visibleTop) * scaleY,
                                 width: CGFloat(asset.pixelWidth) * scaleX,
                                 height: CGFloat(asset.pixelHeight) * scaleY)
        context.saveGState()
        context.clip(to: visible)
        switch signature.tint {
        case .original:
            context.setAlpha(signature.opacity)
            drawImageUpright(image, in: destination)
        case .black, .white:
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawImageUpright(image, in: destination)
            context.setBlendMode(.sourceIn)
            context.setFillColor(signature.color.withAlpha(signature.opacity).cgColor)
            context.fill(visible)
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }

    func drawImageUpright(_ image: CGImage, in rect: CGRect) {
        guard image.width > 0, image.height > 0,
              rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: rect.width / CGFloat(image.width),
                        y: -rect.height / CGFloat(image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.restoreGState()
    }

    // MARK: Content: visibility

    func canDraw(_ text: MobileFrameResolvedText) -> Bool {
        var union = CGRect.null
        for line in text.lines {
            let rotation = line.rotation != 0 ? line.rotation : text.rotation
            var box = CGRect(x: line.origin.x, y: line.origin.y,
                             width: line.width, height: line.height)
            if rotation != 0 {
                let extent = line.width + line.height + 8
                box = CGRect(x: line.origin.x - extent, y: line.origin.y - extent,
                             width: extent * 2, height: extent * 2)
            }
            union = union.union(box)
        }
        guard !union.isNull, union.width > 0, union.height > 0 else { return false }
        return shouldDraw(union)
    }

    func canDraw(_ vertical: MobileFrameVerticalText) -> Bool {
        var union = CGRect.null
        for glyph in vertical.glyphs {
            // A rotated non-CJK run is one long line: its unrotated width
            // becomes the vertical extent after the 90° turn.
            let width = glyph.size
            let height = glyph.rotation == 0 ? glyph.size : max(glyph.size, glyph.lineWidth)
            let extent = 8.0
            let box = CGRect(x: glyph.center.x - width / 2 - extent,
                             y: glyph.center.y - height / 2 - extent,
                             width: width + extent * 2,
                             height: height + extent * 2)
            union = union.union(box)
        }
        guard !union.isNull else { return false }
        return shouldDraw(union)
    }

    // MARK: Soft shadows

    /// Draws a deterministic gaussian-smooth shadow for a design-space path.
    ///
    /// The shadow is rendered into a small offscreen mask at a fixed global
    /// design grid (one or two mask pixels per design unit) and composited
    /// back. Its vertical footprint is clamped to the requested strip rows
    /// plus the shadow's finite support, which keeps strip rendering seamless
    /// without a canvas-sized intermediate image.
    func drawSoftShadow(path: CGPath, offset: CGSize, blur: CGFloat,
                        colour: MobileFrameColor) {
        guard blur >= 0, offset.width.isFinite, offset.height.isFinite else { return }
        let bounds = path.boundingBoxOfPath
        guard !bounds.isNull, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return }
        let reach = max(abs(offset.width), abs(offset.height)) + blur + 2
        let canvas = CGRect(x: 0, y: 0,
                            width: design.canvasSize.width,
                            height: design.canvasSize.height)
        let visibleTop = photo.minY
            + (CGFloat(rowRange.lowerBound) - CGFloat(pixel.photoY)) / scale
        let visibleBottom = photo.minY
            + (CGFloat(rowRange.upperBound) - CGFloat(pixel.photoY)) / scale
        let band = CGRect(x: 0, y: visibleTop - reach - 2,
                          width: canvas.width,
                          height: max(0, visibleBottom - visibleTop) + 2 * (reach + 2))
        let region = bounds.insetBy(dx: -reach, dy: -reach)
            .intersection(canvas)
            .intersection(band)
        guard !region.isNull, region.width > 0, region.height > 0 else { return }
        var grid: CGFloat = scale >= 2 ? 2 : 1
        var maskWidth = 0
        var maskHeight = 0
        var minimumX: CGFloat = 0
        var minimumY: CGFloat = 0
        for candidate in [grid, 1] {
            let minX = (region.minX * candidate).rounded(.down)
            let minY = (region.minY * candidate).rounded(.down)
            let maxX = (region.maxX * candidate).rounded(.up)
            let maxY = (region.maxY * candidate).rounded(.up)
            let width = maxX - minX
            let height = maxY - minY
            guard width > 0, height > 0, width.isFinite, height.isFinite else { continue }
            if Double(width * height) > 8_000_000 { continue }
            grid = candidate
            maskWidth = Int(width)
            maskHeight = Int(height)
            minimumX = minX
            minimumY = minY
            break
        }
        guard maskWidth > 0, maskHeight > 0 else { return }
        let bits = isSixteenBit ? 16 : 8
        let bitmapInfo: UInt32
        if bits == 16 {
            let order = MobileFrameCompositor.SharedResources.shared.sixteenBitIsLittleEndian
                ? CGBitmapInfo.byteOrder16Little.rawValue
                : CGBitmapInfo.byteOrder16Big.rawValue
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | order
        } else {
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        }
        guard let mask = CGContext(data: nil, width: maskWidth, height: maskHeight,
                                   bitsPerComponent: bits, bytesPerRow: 0,
                                   space: MobileFrameCompositor.SharedResources.shared.colourSpace,
                                   bitmapInfo: bitmapInfo) else { return }
        mask.setShouldAntialias(true)
        mask.translateBy(x: 0, y: CGFloat(maskHeight))
        mask.scaleBy(x: 1, y: -1)
        mask.scaleBy(x: grid, y: grid)
        mask.translateBy(x: -minimumX / grid, y: -minimumY / grid)
        mask.saveGState()
        mask.setShadow(offset: CGSize(width: offset.width * grid,
                                      height: -offset.height * grid),
                       blur: blur * grid,
                       color: colour.cgColor)
        mask.setFillColor(CGColor(gray: 0, alpha: 1))
        mask.addPath(path)
        mask.fillPath()
        mask.restoreGState()
        // Remove the silhouette itself: only the shadow is composited.
        mask.saveGState()
        mask.setBlendMode(.clear)
        mask.addPath(path)
        mask.fillPath()
        mask.restoreGState()
        guard let image = mask.makeImage() else { return }
        let regionDesign = CGRect(x: minimumX / grid, y: minimumY / grid,
                                  width: CGFloat(maskWidth) / grid,
                                  height: CGFloat(maskHeight) / grid)
        context.saveGState()
        context.clip(to: regionDesign)
        context.interpolationQuality = .high
        context.translateBy(x: regionDesign.minX, y: regionDesign.maxY)
        context.scaleBy(x: regionDesign.width / CGFloat(maskWidth),
                        y: -regionDesign.height / CGFloat(maskHeight))
        context.draw(image, in: CGRect(x: 0, y: 0, width: maskWidth, height: maskHeight))
        context.restoreGState()
    }
}


// MARK: - Grain pattern callbacks

private func mobileFrameGrainTileDraw(_ info: UnsafeMutableRawPointer?, _ context: CGContext) {
    guard let info else { return }
    let image = Unmanaged<CGImage>.fromOpaque(info).takeUnretainedValue()
    context.saveGState()
    context.interpolationQuality = .none
    context.translateBy(x: 0, y: 220)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: 220, height: 220))
    context.restoreGState()
}

private func mobileFrameGrainTileRelease(_ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    Unmanaged<CGImage>.fromOpaque(info).release()
}
