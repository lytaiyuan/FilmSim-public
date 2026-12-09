import CoreGraphics
import Foundation
import Metal

struct MobileColourTransform {
    let uniforms: Data
    let cmax: MTLBuffer

    private struct Reply: Decodable {
        let source_cctf_mode: UInt32
        let target_cctf_mode: UInt32
        let matrix: [Float]
        let gamut_compress: Gamut
        struct Gamut: Decodable {
            let algorithm: String
            let m_to_xyz: [Float]
            let m_to_rgb: [Float]
            let k: [Float]
            let cmax_rows: UInt32
            let cmax_cols: UInt32
            let lightness_compression_active: Bool
        }
    }

    init(device: MTLDevice, engine: OpaquePointer, target: MobileColorSpace) throws {
        var json: UnsafeMutablePointer<CChar>?
        var table: UnsafePointer<Float>?
        var count: UInt32 = 0
        // The working print already received CAM16's lightness shoulder.
        // Match the desktop transform: keep gamut compression, omit a second shoulder.
        let status = "ProPhoto RGB".withCString { source in
            target.displayName.withCString { destination in
                #"{"lightness_compression_active":false}"#.withCString { spec in
                    spk_output_transform(engine, source, destination, spec, &json, &table, &count)
                }
            }
        }
        defer { if let json { spk_string_free(json) } }
        guard status == SPK_OK, let json, let table, count > 0 else {
            throw MobileFailure.message("无法创建输出色彩变换：\(String(cString: spk_last_error(engine)))")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(String(cString: json).utf8))
        let gamut = reply.gamut_compress
        guard reply.matrix.count == 9, gamut.m_to_xyz.count == 9,
              gamut.m_to_rgb.count == 9, gamut.k.count == 22,
              gamut.cmax_rows >= 2, gamut.cmax_cols >= 2,
              UInt64(gamut.cmax_rows) * UInt64(gamut.cmax_cols) == UInt64(count),
              let cmax = device.makeBuffer(bytes: table, length: Int(count) * MemoryLayout<Float>.size,
                                            options: .storageModeShared) else {
            throw MobileFailure.message("引擎输出色彩数据不完整。")
        }
        // Exact 228-byte scalar layout of desktop OutputTransformUniforms.
        // Pack words directly: no Swift SIMD alignment is allowed to move fields.
        var words = (reply.matrix + gamut.m_to_xyz + gamut.m_to_rgb + gamut.k).map(\.bitPattern)
        words.append(contentsOf: [reply.source_cctf_mode, reply.target_cctf_mode,
                                  gamut.algorithm == "off" ? 0 : 1,
                                  gamut.lightness_compression_active ? 1 : 0,
                                  gamut.cmax_rows, gamut.cmax_cols, 0, 0])
        uniforms = words.withUnsafeBytes { Data($0) }
        self.cmax = cmax
        cmax.label = "Mobile CAM16 Cmax \(target.displayName)"
    }

    static func colorSpace(for target: MobileColorSpace) throws -> CGColorSpace {
        let name: CFString = switch target {
        case .sRGB: CGColorSpace.sRGB
        case .displayP3: CGColorSpace.displayP3
        case .proPhoto: CGColorSpace.rommrgb
        }
        guard let space = CGColorSpace(name: name) else {
            throw MobileFailure.message("无法读取输出色彩空间。")
        }
        return space
    }

    static func iccProfile(for target: MobileColorSpace) throws -> Data {
        guard let profile = try colorSpace(for: target).copyICCData() else {
            throw MobileFailure.message("无法读取输出 ICC 描述文件。")
        }
        return profile as Data
    }
}
