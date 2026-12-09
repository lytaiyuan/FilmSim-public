// Standalone real-GPU regression, run from the repository root on macOS:
// xcrun swiftc -D MOBILE_SHADER_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/spektra-export-module-cache \
//   -o /tmp/spektra-mobile-shader-check \
//   'FilmSimTests/MobileShaderRegression.swift'
// /tmp/spektra-mobile-shader-check \
//   'FilmSim/Rendering/MobileOutput.metal'
//
// Compiles the production shader from its input path, with fast math disabled;
// no grading/colour algorithm is copied into this test. Tests UInt16 UNORM,
// padded source rows/threadgroups, strip invariance, rotations/flips and active sliders.
// Requires access to a real Metal device. It does not build iOS metallibs or
// validate a physical iPhone's memory/driver behaviour.
//
// The guard keeps its @main out of the app's regular XCTest target.
#if MOBILE_SHADER_REGRESSION
import Foundation
import Metal
@main enum MobileShaderRegression {
 static func main() throws {
  guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { fatalError("No Metal device") }
  let text = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
  let options = MTLCompileOptions()
  if #available(macOS 15.0, iOS 18.0, *) {
   options.mathMode = .safe; options.mathFloatingPointFunctions = .precise
  } else { options.fastMathEnabled = false }
  let library = try device.makeLibrary(source: text, options: options)
  let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "mobileOutput")!)
  let width = 19, height = 129, stride = 23
  var source = [UInt16](repeating: 0xDEAD, count: stride * height * 4)
  for y in 0..<height { for x in 0..<width { for c in 0..<3 {
   source[(y * stride + x) * 4 + c] = UInt16((x * 7 + y * 3 + c * 51) % 256) * 257
  }; source[(y * stride + x) * 4 + 3] = 65535 } }
  let input = device.makeBuffer(bytes: source, length: source.count * 2, options: .storageModeShared)!
  var words = [Float](repeating: 0, count: 49).map(\.bitPattern)
  words[0] = Float(1).bitPattern; words[4] = Float(1).bitPattern; words[8] = Float(1).bitPattern
  words.append(contentsOf: [4, 4, 0, 0, 64, 720, 0, 0])
  let dummy = device.makeBuffer(length: 64 * 720 * 4, options: .storageModeShared)!
  let lut = (0..<4096).map { Float($0 % 1024) / 1023 }
  let curves = device.makeBuffer(bytes: lut, length: lut.count * 4, options: .storageModeShared)!
  func render(y: Int, rows: Int, turns: Int = 0, flipped: Bool = false, changes: [Int:Float] = [:]) throws -> Data {
   let outWidth = turns % 2 == 0 ? width : height
   let outHeight = turns % 2 == 0 ? height : width
   var p: [Float] = [Float(width), Float(height), Float(stride), Float(outWidth), Float(outHeight), Float(y), Float(rows), Float(turns), flipped ? 1 : 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0]
   for (key, value) in changes { p[key] = value }
   p += Array(repeating: 0, count: 48 - p.count)
   p[28] = Float(outWidth)
   let count = outWidth * rows * 4
   let threadWidth = pipeline.threadExecutionWidth
   let threadHeight = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / threadWidth))
   let groups = MTLSize(width: (outWidth - 1) / threadWidth + 1,
                        height: (rows - 1) / threadHeight + 1, depth: 1)
   let paddedBytes = groups.width * threadWidth * groups.height * threadHeight * 4
   let output = device.makeBuffer(length: paddedBytes + 64, options: .storageModeShared)!
   memset(output.contents(), 0xA5, output.length)
   let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
   encoder.setComputePipelineState(pipeline)
   encoder.setBuffer(input, offset: 0, index: 0); encoder.setBuffer(output, offset: 0, index: 1)
   p.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
   encoder.setBuffer(curves, offset: 0, index: 3)
   words.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 4) }
   encoder.setBuffer(dummy, offset: 0, index: 5)
   encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1))
   encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
   guard command.status == .completed else { throw command.error! }
   let tail = UnsafeBufferPointer(start: output.contents().advanced(by: count).assumingMemoryBound(to: UInt8.self),
                                  count: output.length - count)
   precondition(tail.allSatisfy { $0 == 0xA5 }, "Padded threads wrote beyond the output band")
   return Data(bytes: output.contents(), count: count)
  }
  let neutral = try render(y: 0, rows: height)
  for y in 0..<height { for x in 0..<width { for c in 0..<3 {
   precondition(neutral[(y * width + x) * 4 + c] == UInt8(source[(y * stride + x) * 4 + c] / 257), "UNORM16 or row stride mismatch")
  } } }
  let graded: [Int:Float] = [12: 1.4, 13: 0.15, 14: 0.2, 15: -0.2, 16: 0.2, 17: -0.2, 18: 1.15, 19: 0.3, 20: 0.6, 22: 1]
  let whole = try render(y: 0, rows: height, changes: graded)
  var bands = Data()
  for y in Swift.stride(from: 0, to: height, by: 64) { bands.append(try render(y: y, rows: min(64, height - y), changes: graded)) }
  precondition(whole == bands, "Strip boundaries change post-processing")
  for turn in 0..<4 {
   for flip in [false, true] {
    let rotatedWidth = turn % 2 == 0 ? width : height, rotatedHeight = turn % 2 == 0 ? height : width
    let pixels = try render(y: 0, rows: rotatedHeight, turns: turn, flipped: flip)
    for y in 0..<rotatedHeight { for x in 0..<rotatedWidth {
     let fx = flip ? rotatedWidth - 1 - x : x
     let sx: Int, sy: Int
     switch turn { case 1: sx = y; sy = height - 1 - fx; case 2: sx = width - 1 - fx; sy = height - 1 - y; case 3: sx = width - 1 - y; sy = fx; default: sx = fx; sy = y }
     for c in 0..<3 { precondition(pixels[(y * rotatedWidth + x) * 4 + c] == UInt8(source[(sy * stride + sx) * 4 + c] / 257), "Rotation/flip mismatch") }
    } }
   }
  }
  for changes: [Int:Float] in [[12:2], [13:0.5], [14:0.5], [15:0.5], [16:0.5], [17:0.5], [18:0], [19:0.5], [20:0.5]] {
   let changed = try render(y: 0, rows: height, changes: changes)
   precondition(changed != neutral, "Inert slider \(changes)")
  }
  print("Metal shader passed: exact UInt16 UNORM/stride, uniform padded-threadgroup bounds, whole-vs-64-row grade+curve+vignette parity, all 8 rotations/flips, 9 sliders")
 }
}
#endif
