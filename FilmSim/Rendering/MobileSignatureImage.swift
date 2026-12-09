import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Darwin

enum MobileSignatureImageError: Error, LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

/// Backgrounds offered when previewing an imported signature before it is used
/// on a photograph. The checkerboard makes transparency obvious; the solid
/// backgrounds show how the sign will sit on paper or on a dark card.
enum MobileSignaturePreviewBackground: String, CaseIterable, Sendable {
    case checkerboard
    case white
    case black

    var displayName: String {
        switch self {
        case .checkerboard: "棋盘格"
        case .white: "白底"
        case .black: "黑底"
        }
    }
}

/// Orientation-normalized visible rectangle inside the full PNG. Returned in
/// the same top-left pixel coordinates the renderer uses.
struct MobileSignatureVisibleBounds: Equatable, Sendable {
    var left: Int
    var top: Int
    var width: Int
    var height: Int
}

/// Result of the background PNG check. Only this record is persisted; the PNG
/// bytes themselves stay in the content-addressed asset file.
struct MobileSignatureImageAnalysis: Equatable, Sendable {
    var sha256: String
    var byteCount: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var orientation: Int
    var frameCount: Int
    var hasAlphaChannel: Bool
    /// False when every pixel is fully opaque. The UI must then say the PNG has
    /// a solid background and that white paper will show its own background.
    var hasTransparentPixels: Bool
    var colorModel: String
    var profileName: String?
    var visible: MobileSignatureVisibleBounds

    /// Shared immutable reference used by every photo that chooses this image.
    var asset: MobileFrameSignatureAsset {
        MobileFrameSignatureAsset(sha256: sha256, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                  visibleLeft: visible.left, visibleTop: visible.top,
                                  visibleWidth: visible.width, visibleHeight: visible.height)
    }
}

/// ImageIO/CoreGraphics-only PNG validation and preview primitives. This file
/// never imports UIKit, SwiftUI or Photos so the same checks run in the macOS
/// regression executable and on a background queue in the app.
enum MobileSignatureImage {
    /// 20 MiB. The stage check happens before any decompression.
    static let maximumByteCount = 20 * 1024 * 1024
    static let maximumPixelDimension = MobileFrameSignatureAsset.maximumPixelDimension
    static let maximumPixelCount = MobileFrameSignatureAsset.maximumPixelCount
    /// Bounded analysis decode: enough to locate the visible bounds without
    /// ever materializing a 32-megapixel RGBA buffer.
    static let analysisMaximumPixelDimension = 2048
    /// One full-resolution pixel of antialias protection around the detected
    /// visible rectangle. Trimming can be disabled by the photo setting.
    static let transparentGuardPixels = 1
    static let checkerSquarePixels = 16

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

    // MARK: - Identity and formatting

    /// Exactly 64 lowercase hexadecimal characters. The asset reference in
    /// MobileFrameSettings also enforces this, so a digest can never act as a
    /// path component.
    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func formattedByteCount(_ byteCount: Int) -> String {
        String(format: "%.1f MB", Double(max(0, byteCount)) / 1_048_576.0)
    }

    // MARK: - Layout helpers

    /// Drawing rectangle for one asset. The trim flag follows
    /// SignaturePlacement.trimTransparentPadding. The untrimmed rectangle is
    /// the full decoded PNG so alpha remains intact.
    static func visibleRect(for asset: MobileFrameSignatureAsset, trim: Bool) -> CGRect {
        if trim {
            return CGRect(x: asset.visibleLeft, y: asset.visibleTop,
                          width: asset.visibleWidth, height: asset.visibleHeight)
        }
        return CGRect(x: 0, y: 0, width: asset.pixelWidth, height: asset.pixelHeight)
    }

    /// True when the placed width needs more pixels than the PNG provides. The
    /// editor shows a sharpness reminder instead of pretending it is vector art.
    static func requiresUpscaleWarning(for asset: MobileFrameSignatureAsset, targetPixelWidth: Int) -> Bool {
        guard targetPixelWidth > 0, asset.visibleWidth > 0 else { return false }
        return targetPixelWidth > asset.visibleWidth
    }

    // MARK: - Pixel limit checks

    /// Overflow-safe dimension admission. The pixel product is never computed
    /// before the division-based bound proves it fits in an Int.
    static func validatePixelDimensions(width: Int, height: Int) throws {
        guard width > 0, height > 0 else {
            throw MobileSignatureImageError.message("签名 PNG 的像素尺寸无效。")
        }
        guard width <= maximumPixelDimension, height <= maximumPixelDimension else {
            throw MobileSignatureImageError.message(
                "签名 PNG 单边不能超过 \(maximumPixelDimension) 像素（当前 \(width) × \(height)）。")
        }
        guard width <= maximumPixelCount / height else {
            throw MobileSignatureImageError.message(
                "签名 PNG 像素总量不能超过 \(maximumPixelCount / 10_000) 万（当前 \(width) × \(height)）。")
        }
    }

    // MARK: - Analysis

    /// Full background check: byte ceiling, actual PNG identity, frame count,
    /// dimensions, orientation, colour metadata, decode and visible bounds.
    static func analyzePNG(_ data: Data) throws -> MobileSignatureImageAnalysis {
        let validated = try validatedSource(data)
        let metadata = validated.metadata
        let analysisImage = try thumbnail(from: validated.source,
                                          maximumPixelSize: analysisMaximumPixelDimension)
        // Small images decode one-to-one; a mismatch means ImageIO lied about
        // the header and the file must be treated as damaged.
        if metadata.pixelWidth <= analysisMaximumPixelDimension,
           metadata.pixelHeight <= analysisMaximumPixelDimension {
            guard analysisImage.width == metadata.pixelWidth,
                  analysisImage.height == metadata.pixelHeight else {
                throw MobileSignatureImageError.message("签名 PNG 的解码尺寸与文件头不一致。")
            }
        }
        let scan = try scanAlpha(analysisImage)
        guard scan.maxAlpha > 0 else {
            throw MobileSignatureImageError.message("签名图片完全透明，没有可见内容。请换一张 PNG。")
        }
        let visible = mapVisibleBounds(scan: scan,
                                       analysisWidth: analysisImage.width, analysisHeight: analysisImage.height,
                                       fullWidth: metadata.pixelWidth, fullHeight: metadata.pixelHeight)
        // Transparency is read from the decoded alpha, so palette/tRNS PNGs
        // are described correctly even when ImageIO omits the alpha flag.
        let transparent = scan.hasTransparentPixel
        return MobileSignatureImageAnalysis(sha256: sha256(of: data), byteCount: data.count,
                                            pixelWidth: metadata.pixelWidth, pixelHeight: metadata.pixelHeight,
                                            orientation: metadata.orientation, frameCount: metadata.frameCount,
                                            hasAlphaChannel: metadata.hasAlphaChannel,
                                            hasTransparentPixels: transparent,
                                            colorModel: metadata.colorModel, profileName: metadata.profileName,
                                            visible: visible)
    }

    /// Bounded file read plus analysis. Used by the library store so the file
    /// size is rejected before any bytes are decoded.
    static func analyzePNG(contentsOf url: URL) throws -> MobileSignatureImageAnalysis {
        try analyzePNG(try boundedPNGData(at: url))
    }

    /// Orientation-normalized pixel size without decoding pixel data. The
    /// store re-checks it against the persisted asset reference.
    static func normalizedPixelSize(ofPNGData data: Data) throws -> (width: Int, height: Int) {
        let metadata = try validatedSource(data).metadata
        return (metadata.pixelWidth, metadata.pixelHeight)
    }

    // MARK: - Decode

    /// Downsampled decode for display, preview and band rendering. ImageIO
    /// applies the EXIF orientation transform, so callers always receive a
    /// top-left, orientation-normalized image. The original file is never
    /// rewritten and the returned image keeps its embedded colour profile.
    static func decodePNG(_ data: Data, maximumPixelSize: Int) throws -> CGImage {
        guard maximumPixelSize > 0 else {
            throw MobileSignatureImageError.message("签名解码尺寸无效。")
        }
        let validated = try validatedSource(data)
        let limit = min(maximumPixelSize, maximumPixelDimension)
        return try thumbnail(from: validated.source, maximumPixelSize: limit)
    }

    // MARK: - Tinting and previews

    /// Tint using the original alpha as a mask. The image is drawn normally
    /// (it is already premultiplied by ImageIO), then an opaque colour is
    /// composited with .sourceIn, which multiplies it by the destination alpha
    /// exactly once. No extra premultiplication is applied.
    static func tinted(_ image: CGImage, tint: MobileSignatureTint) throws -> CGImage {
        switch tint {
        case .original:
            return image
        case .black, .white:
            let width = image.width, height = image.height
            guard width > 0, height > 0 else {
                throw MobileSignatureImageError.message("签名图片尺寸无效。")
            }
            guard let context = makeRGBAContext(width: width, height: height) else {
                throw MobileSignatureImageError.message("无法生成签名预览。")
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.setBlendMode(.sourceIn)
            let value: CGFloat = tint == .black ? 0 : 1
            context.setFillColor(red: value, green: value, blue: value, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard let result = context.makeImage() else {
                throw MobileSignatureImageError.message("无法生成签名预览。")
            }
            return result
        }
    }

    /// Checkerboard, white or black preview of an already decoded signature.
    /// Used by the import sheet before the PNG is saved into the library.
    static func previewImage(of image: CGImage, background: MobileSignaturePreviewBackground,
                             tint: MobileSignatureTint, maximumPixelSize: Int = 512) throws -> CGImage {
        guard maximumPixelSize > 0, maximumPixelSize <= maximumPixelDimension else {
            throw MobileSignatureImageError.message("签名预览尺寸无效。")
        }
        let tintedImage = try tinted(image, tint: tint)
        let longSide = max(tintedImage.width, tintedImage.height)
        guard longSide > 0 else { throw MobileSignatureImageError.message("签名图片尺寸无效。") }
        let scale = min(1, CGFloat(maximumPixelSize) / CGFloat(longSide))
        let width = max(1, Int((CGFloat(tintedImage.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(tintedImage.height) * scale).rounded()))
        guard let context = makeRGBAContext(width: width, height: height) else {
            throw MobileSignatureImageError.message("无法生成签名预览。")
        }
        context.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        switch background {
        case .white:
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(rect)
        case .black:
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(rect)
        case .checkerboard:
            let light: CGFloat = 0.93, dark: CGFloat = 0.78
            context.setFillColor(red: light, green: light, blue: light, alpha: 1)
            context.fill(rect)
            context.setFillColor(red: dark, green: dark, blue: dark, alpha: 1)
            let square = checkerSquarePixels
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    if ((x / square) + (y / square)) % 2 == 1 {
                        context.fill(CGRect(x: x, y: y,
                                            width: min(square, width - x), height: min(square, height - y)))
                    }
                    x += square
                }
                y += square
            }
        }
        context.draw(tintedImage, in: rect)
        guard let result = context.makeImage() else {
            throw MobileSignatureImageError.message("无法生成签名预览。")
        }
        return result
    }

    // MARK: - Bounded file access

    /// Reads a regular PNG file without following a final symlink and before
    /// decompression. The POSIX layer keeps path traversal and device files out
    /// of the library even if a digest was somehow forged.
    static func boundedPNGData(at url: URL) throws -> Data {
        guard url.isFileURL else {
            throw MobileSignatureImageError.message("签名文件必须来自本地存储。")
        }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw posixFailure("无法读取签名文件")
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw MobileSignatureImageError.message("签名文件不是普通文件。")
        }
        guard info.st_size >= 0 else { throw MobileSignatureImageError.message("签名文件大小无效。") }
        guard info.st_size <= maximumByteCount else {
            throw MobileSignatureImageError.message(
                "签名 PNG 文件过大（当前 \(formattedByteCount(Int(info.st_size)))，上限为 20 MB）。")
        }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw posixFailure("签名文件读取失败") }
            if count == 0 { break }
            guard data.count <= maximumByteCount - count else {
                throw MobileSignatureImageError.message("签名 PNG 文件过大，上限为 20 MB。")
            }
            buffer.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                data.append(base.assumingMemoryBound(to: UInt8.self), count: count)
            }
        }
        return data
    }

    // MARK: - Private metadata and pixels

    private struct PNGMetadata {
        let pixelWidth: Int
        let pixelHeight: Int
        let orientation: Int
        let frameCount: Int
        let hasAlphaChannel: Bool
        let colorModel: String
        let profileName: String?
    }

    private struct AlphaScan {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int
        let maxAlpha: UInt8
        let hasTransparentPixel: Bool
    }

    private static func validatedSource(_ data: Data) throws -> (source: CGImageSource, metadata: PNGMetadata) {
        guard !data.isEmpty else {
            throw MobileSignatureImageError.message("签名文件为空。")
        }
        guard data.count <= maximumByteCount else {
            throw MobileSignatureImageError.message(
                "签名 PNG 文件过大（当前 \(formattedByteCount(data.count))，上限为 20 MB）。")
        }
        guard data.starts(with: pngSignature) else {
            throw MobileSignatureImageError.message("这不是 PNG 图片。请选择原始的 PNG 文件。")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw MobileSignatureImageError.message("无法读取签名 PNG 文件。")
        }
        let actualType = CGImageSourceGetType(source) as String?
        guard actualType == UTType.png.identifier else {
            throw MobileSignatureImageError.message("这不是 PNG 图片。请选择原始的 PNG 文件。")
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount == 1 else {
            throw MobileSignatureImageError.message("签名 PNG 不能是动画，请选择单张图片。")
        }
        guard CGImageSourceGetStatus(source) == .statusComplete else {
            throw MobileSignatureImageError.message("签名 PNG 已损坏或不完整，请重新导出。")
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw MobileSignatureImageError.message("签名 PNG 缺少有效的像素尺寸。")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        guard orientation >= 1, orientation <= 8 else {
            throw MobileSignatureImageError.message("签名 PNG 的方向信息无效。")
        }
        let swapped = orientation >= 5 && orientation <= 8
        let pixelWidth = swapped ? height : width
        let pixelHeight = swapped ? width : height
        try validatePixelDimensions(width: pixelWidth, height: pixelHeight)
        let colorModel = (properties[kCGImagePropertyColorModel] as? String) ?? "RGB"
        guard colorModel == "RGB" || colorModel == "Gray" || colorModel == "Indexed"
                || colorModel == "CMYK" || colorModel == "Lab" else {
            throw MobileSignatureImageError.message("签名 PNG 的色彩模式不受支持。")
        }
        let metadata = PNGMetadata(pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                   orientation: orientation, frameCount: frameCount,
                                   hasAlphaChannel: (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false,
                                   colorModel: colorModel,
                                   profileName: properties[kCGImagePropertyProfileName] as? String)
        return (source, metadata)
    }

    private static func thumbnail(from source: CGImageSource, maximumPixelSize: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MobileSignatureImageError.message("签名 PNG 已损坏，无法解码。")
        }
        return image
    }

    private static func makeRGBAContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, height <= maximumPixelCount / max(1, width) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Draws the orientation-normalized thumbnail into a bounded RGBA context
    /// and scans the alpha channel. Memory row 0 is the top row for a Core
    /// Graphics bitmap context, matching the renderer's top-left convention.
    private static func scanAlpha(_ image: CGImage) throws -> AlphaScan {
        let width = image.width, height = image.height
        guard let context = makeRGBAContext(width: width, height: height) else {
            throw MobileSignatureImageError.message("无法解析签名 PNG。")
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let raw = context.data else {
            throw MobileSignatureImageError.message("无法解析签名 PNG。")
        }
        let rowBytes = width * 4
        let bytes = raw.bindMemory(to: UInt8.self, capacity: rowBytes * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        var maxAlpha: UInt8 = 0
        var hasTransparentPixel = false
        for y in 0..<height {
            let row = y * rowBytes
            for x in 0..<width {
                let alpha = bytes[row + x * 4 + 3]
                if alpha > 0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    if alpha > maxAlpha { maxAlpha = alpha }
                }
                if alpha < 255 { hasTransparentPixel = true }
            }
        }
        return AlphaScan(minX: minX, minY: minY, maxX: maxX, maxY: maxY,
                         maxAlpha: maxAlpha, hasTransparentPixel: hasTransparentPixel)
    }

    /// Maps analysis pixels back to full-resolution top-left pixels, expanding
    /// by the guard band so antialiased edges are never clipped. Large PNGs are
    /// analysed at a bounded scale, so floor/ceil mapping plus one full pixel
    /// of guard keeps the rectangle conservative.
    private static func mapVisibleBounds(scan: AlphaScan, analysisWidth: Int, analysisHeight: Int,
                                         fullWidth: Int, fullHeight: Int) -> MobileSignatureVisibleBounds {
        guard analysisWidth > 0, analysisHeight > 0, fullWidth > 0, fullHeight > 0 else {
            return MobileSignatureVisibleBounds(left: 0, top: 0, width: max(1, fullWidth), height: max(1, fullHeight))
        }
        let left = max(0, scan.minX * fullWidth / analysisWidth - transparentGuardPixels)
        let right = min(fullWidth, ((scan.maxX + 1) * fullWidth + analysisWidth - 1) / analysisWidth + transparentGuardPixels)
        let top = max(0, scan.minY * fullHeight / analysisHeight - transparentGuardPixels)
        let bottom = min(fullHeight, ((scan.maxY + 1) * fullHeight + analysisHeight - 1) / analysisHeight + transparentGuardPixels)
        return MobileSignatureVisibleBounds(left: left, top: top,
                                            width: max(1, right - left), height: max(1, bottom - top))
    }

    // MARK: - POSIX helpers

    private static func posixFailure(_ action: String) -> MobileSignatureImageError {
        let code = errno
        return .message("\(action)：\(String(cString: strerror(code)))（\(code)）。")
    }
}
