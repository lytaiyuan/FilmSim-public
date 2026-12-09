import Foundation

struct MobileMemoryPlan: Sendable {
    let requiredBytes: UInt64
    let availableBytes: UInt64
    let diskBytes: UInt64
    var isAdmitted: Bool { requiredBytes != .max && requiredBytes <= availableBytes }
}

enum MobileMemoryPolicy {
    /// Phase admission estimate for disk-backed export. This remains an
    /// estimate, not a hard resident-memory promise for Apple's RAW decoder or
    /// mapped Metal resources; live pressure monitoring and reports are separate.
    ///
    /// A reduced RAW decode is measured separately from an unreduced one.
    /// `CIRAWFilter.scaleFactor` shrinks the delivered image but not the
    /// decoder's native-scale working set: on iPhone 12 (iOS 27.2) a 6048x8064
    /// ProRAW peaks at 176 MB for a 1536 px preview and 208 MB for the full
    /// frame; the earlier iPhone 18 Pro Max 48 MP export recorded a 271 MB
    /// raw-decode peak (Validation/2026-11-05-raw-export.json). The old
    /// whole-frame 48 B/px estimate is therefore kept only for unreduced
    /// decodes, where the engine and output scan really do hold the whole
    /// frame. Reduced decodes are charged the measured native working set plus
    /// the smaller delivered raster.
    ///
    /// `reducedDecode` must be true only when the decoder itself is asked for
    /// a smaller image (`CIRAWFilter.scaleFactor < 1`). A full-resolution
    /// decode that is later gate-cropped is still unreduced and keeps the
    /// whole-frame budget.
    ///
    /// `fileBackedExport` marks a full-resolution export whose pixels become
    /// file-backed engine planes. Measured on iPhone 18 Pro Max (iOS 27.3) a
    /// 101.8 MP ProRAW-class RAF exported at full resolution in 75 s with a
    /// 317 MB peak; the old whole-frame 48 B/px figure (4.9 GB) refused it on
    /// a 3.28 GB process budget. Third-party reduced decodes need more than
    /// ProRAW's 4 B/px native working set, so a scaled decode is charged
    /// 12 B/px plus the delivered raster.
    static func plan(width: Int, height: Int, raw: Bool, edge: Bool,
                     format: MobileExportFormat, available: UInt64,
                     originalWidth: Int? = nil, originalHeight: Int? = nil,
                     reducedDecode: Bool = false,
                     fileBackedExport: Bool = false) -> MobileMemoryPlan {
        guard width > 0, height > 0, width <= 65535, height <= 65535 else {
            return .init(requiredBytes: .max, availableBytes: available, diskBytes: .max)
        }
        let pixels = UInt64(width)*UInt64(height)
        // Full row exports >=8 MP select strict mapped intermediates, exact
        // disk/slab blurs and banded pointwise runs. Reserve mapped residency
        // as well as the slab pool. Small/interactive runs keep the old path.
        let expansion: UInt64 = edge ? 2 : 1
        let physics = pixels >= 8_000_000
            ? max(512*1024*1024, pixels * expansion * 24)
            : pixels * expansion * 112
        let ow = originalWidth ?? width, oh = originalHeight ?? height
        guard ow > 0, oh > 0, ow <= 65535, oh <= 65535 else {
            return .init(requiredBytes: .max, availableBytes: available, diskBytes: .max)
        }
        let sourcePixels = UInt64(ow)*UInt64(oh)
        let decode: UInt64
        if raw, reducedDecode {
            // A scaled decode keeps a native-scale working set that is larger
            // for third-party RAW than for Apple ProRAW (measured 7-13 B per
            // source pixel on iPhone 12), plus the delivered 16 B/px raster
            // and a fixed staging allocation.
            decode = min(sourcePixels*48, sourcePixels*12 + pixels*16 + 96*1024*1024)
        } else if raw, fileBackedExport {
            // Full-resolution export: the engine's source/negative planes and
            // the output scan are file-backed, so only the decoder's native
            // working set and the delivered float raster are resident.
            decode = min(sourcePixels*48, sourcePixels*4 + pixels*16 + 64*1024*1024)
        } else {
            decode = sourcePixels * (raw ? 48 : 20)
        }
        let codec: UInt64
        switch format {
        case .jpeg: codec = 64*1024*1024 // bounded windows + scanline encoder
        case .tiff: codec = 64*1024*1024 // bounded windows + RGB16 strips
        case .heif, .png: codec = pixels*12 + 64*1024*1024 // opaque ImageIO scratch
        }
        let reserve: UInt64 = 256*1024*1024
        // Source/negative session is closed before encoding. Decode, physics
        // and codec allocations belong to sequential phases, not one sum.
        return .init(requiredBytes: max(physics, decode, codec)+reserve,
                     availableBytes: available,
                     diskBytes: pixels*(16+12+8+8)*expansion + 64*1024*1024)
    }
    static func require(_ plan: MobileMemoryPlan, fullResolution: Bool = false) throws {
        guard plan.requiredBytes != .max else { throw MobileFailure.message("照片尺寸超出安全处理范围。") }
        guard plan.isAdmitted else {
            let required = Double(plan.requiredBytes)/1_073_741_824
            let available = Double(plan.availableBytes)/1_073_741_824
            let suggestion = fullResolution
                ? "请改用 4096 或更小的长边导出，或稍后重试。"
                : "请稍后重试，或选择较小导出尺寸。"
            throw MobileFailure.message(String(format: "此照片预计需要 %.1f GB 可用内存，当前约 %.1f GB。%@", required, available, suggestion))
        }
    }
}
