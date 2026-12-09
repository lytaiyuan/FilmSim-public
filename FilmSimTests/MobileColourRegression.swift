// Standalone real-GPU regression, run from the project root on macOS:
// xcrun swiftc -D MOBILE_COLOUR_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/spektra-export-module-cache \
//   -import-objc-header 'FilmSim/Rendering/FilmSim-Bridging-Header.h' \
//   -I engine/include -o /tmp/spektra-mobile-colour-check \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Rendering/MobileColourTransform.swift' \
//   'FilmSimTests/MobileColourRegression.swift' \
//   /tmp/filmsim-rows-engine.dylib
// /tmp/spektra-mobile-colour-check \
//   'FilmSim/Rendering/MobileOutput.metal' \
//   FilmSimTests/Fixtures/DesktopShaders.metal engine/resources
//
// The session-built dylib can be replaced with the current output of
// engine/build.sh dylib. Both shader files are read from the supplied paths;
// the production Swift fetcher supplies actual spk_output_transform/Cmax data.
// Tests mobile-vs-desktop output in sRGB, Display P3 and ProPhoto, uniform
// packing and ICC availability. Requires a real Metal device and the tracked
// macOS engine metallib; it does not build an iOS metallib or test an iPhone.
//
// Copied from the already executed /tmp/SpektraMobileColourCheck.swift.
// Persistence changed only this documentation, the type name and compile
// guard; GPU/test behaviour is unchanged. No additional run was performed.
// The guard keeps its @main out of the app's regular XCTest target.
#if MOBILE_COLOUR_REGRESSION
import Foundation
import Metal
@main enum MobileColourRegression {
 static func main() throws {
  let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
  let engine = CommandLine.arguments[3].withCString { spk_engine_create($0, Unmanaged.passUnretained(device).toOpaque()) }!
  defer { spk_engine_destroy(engine) }
  let options = MTLCompileOptions(); options.fastMathEnabled = false
  let mobileLibrary = try device.makeLibrary(source: String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8), options: options)
  let desktopLibrary = try device.makeLibrary(source: String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8), options: options)
  let mobile = try device.makeComputePipelineState(function: mobileLibrary.makeFunction(name: "mobileOutput")!)
  let desktop = try device.makeComputePipelineState(function: desktopLibrary.makeFunction(name: "outputTransform")!)
  let width = 31, height = 13
  var source = [UInt16](repeating: 65535, count: width * height * 4)
  for y in 0..<height { for x in 0..<width { for c in 0..<3 { source[(y * width + x) * 4 + c] = UInt16((x * 2113 + y * 397 + c * 15017) % 65536) } } }
  let input = device.makeBuffer(bytes: source, length: source.count * 2, options: .storageModeShared)!
  let sourceDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: width, height: height, mipmapped: false)
  sourceDesc.storageMode = .shared; sourceDesc.usage = .shaderRead
  let sourceTexture = device.makeTexture(descriptor: sourceDesc)!
  sourceTexture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: source, bytesPerRow: width * 8)
  let destDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
  destDesc.storageMode = .shared; destDesc.usage = .shaderWrite
  let outputTexture = device.makeTexture(descriptor: destDesc)!
  let mobileOutput = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
  let curves = device.makeBuffer(length: 4096 * 4, options: .storageModeShared)!
  let stats = device.makeBuffer(length: 12, options: .storageModeShared)!
  var p = [Float](repeating: 0, count: 32)
  p[0] = Float(width); p[1] = Float(height); p[2] = Float(width); p[3] = Float(width); p[4] = Float(height); p[6] = Float(height); p[10] = 1; p[11] = 1; p[12] = 1; p[18] = 1
  for target in MobileColorSpace.allCases {
   let setup = try MobileColourTransform(device: device, engine: engine, target: target)
   precondition(setup.uniforms.count == 228)
   let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
   encoder.setComputePipelineState(mobile)
   encoder.setBuffer(input, offset: 0, index: 0); encoder.setBuffer(mobileOutput, offset: 0, index: 1)
   p.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
   encoder.setBuffer(curves, offset: 0, index: 3)
   setup.uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 4) }
   encoder.setBuffer(setup.cmax, offset: 0, index: 5)
   encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
   encoder.setComputePipelineState(desktop)
   encoder.setTexture(sourceTexture, index: 0); encoder.setTexture(outputTexture, index: 1)
   setup.uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
   encoder.setBuffer(setup.cmax, offset: 0, index: 1); encoder.setBuffer(stats, offset: 0, index: 2)
   encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
   encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
   precondition(command.status == .completed)
   var desktopPixels = [UInt8](repeating: 0, count: width * height * 4)
   outputTexture.getBytes(&desktopPixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
   let mobilePixels = mobileOutput.contents().bindMemory(to: UInt8.self, capacity: desktopPixels.count)
   var maxDelta = 0
   for at in 0..<desktopPixels.count { maxDelta = max(maxDelta, abs(Int(desktopPixels[at]) - Int(mobilePixels[at]))) }
   precondition(maxDelta <= 1, "Mobile/desktop CAM16 mismatch \(target): \(maxDelta)")
   print("\(target.displayName) desktop CAM16 parity max UInt8 delta \(maxDelta); ICC \(try MobileColourTransform.iccProfile(for: target).count) bytes")
  }
 }
}
#endif
