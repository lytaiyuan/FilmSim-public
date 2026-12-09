// Real GPU gate, without invoking the photo renderer:
// xcrun swiftc -D MOBILE_HISTOGRAM_REGRESSION -parse-as-library \
//   -target arm64-apple-macos15.0 -warnings-as-errors -strict-concurrency=complete \
//   -module-cache-path /tmp/filmsim-histogram-cache \
//   'FilmSim/Rendering/MobileHistogram.swift' \
//   'FilmSimTests/MobileHistogramRegression.swift' \
//   -o /tmp/filmsim-histogram-check
// /tmp/filmsim-histogram-check 'FilmSim/Rendering/MobileHistogram.metal'
#if MOBILE_HISTOGRAM_REGRESSION
import Foundation
import Metal

private struct HistogramRegressionFailure: Error { let message: String }
private func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw HistogramRegressionFailure(message: message) }
}

@main private enum MobileHistogramRegression {
    @MainActor static func main() async {
        do { try await run() }
        catch { print("FAIL histogram:", (error as? HistogramRegressionFailure)?.message ?? String(describing: error)); exit(1) }
    }
    @MainActor private static func run() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw HistogramRegressionFailure(message: "No Metal device") }
        let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let options = MTLCompileOptions()
        options.mathMode = .safe; options.mathFloatingPointFunctions = .precise
        let library = try await device.makeLibrary(source: source, options: options)
        let processor = MobileHistogramProcessor(library: library)
        func texture(_ width: Int, _ height: Int, _ bytes: [UInt8], format: MTLPixelFormat = .rgba8Unorm) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            guard let result = device.makeTexture(descriptor: descriptor) else { throw HistogramRegressionFailure(message: "Cannot create histogram fixture") }
            result.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width*4)
            return result
        }
        func reference(_ width: Int, _ height: Int, _ bytes: [UInt8]) -> [UInt32] {
            let grid = MobileHistogramProcessor.sampleGrid(width: width, height: height)
            var bins = [UInt32](repeating: 0, count: 1024)
            for gy in 0..<grid.height { for gx in 0..<grid.width {
                let x = (UInt64(gx)*2+1)*UInt64(width)/(UInt64(grid.width)*2)
                let y = (UInt64(gy)*2+1)*UInt64(height)/(UInt64(grid.height)*2)
                let at = (Int(y)*width+Int(x))*4
                let r = Int(bytes[at]), g = Int(bytes[at+1]), b = Int(bytes[at+2])
                bins[r] += 1; bins[256+g] += 1; bins[512+b] += 1
                bins[768+(2126*r+7152*g+722*b+5000)/10000] += 1
            } }
            return bins
        }
        var checks = 0
        for (width, height) in [(17, 13), (13, 17), (1031, 509), (7, 901)] {
            var bytes = [UInt8](repeating: 255, count: width*height*4)
            for y in 0..<height { for x in 0..<width {
                let at = (y*width+x)*4
                let r = (x*13+y*7)%256, g = (x*3+y*19)%256
                var b = (x*29+y*11)%256
                // Avoid exact decimal half bins, where GPU/CPU floating-point
                // rounding conventions need not agree. Constant endpoints and
                // all three primaries are tested separately below.
                if (2126*r+7152*g+722*b)%10000 == 5000 { b = (b+1)%256 }
                bytes[at] = UInt8(r); bytes[at+1] = UInt8(g); bytes[at+2] = UInt8(b)
            } }
            let image = try texture(width, height, bytes)
            let result = try await processor.calculate(input: .init(texture: image), request: MobileHistogramRequest())
            let expected = reference(width, height, bytes)
            try expect(result.bins == expected, "GPU bins differ from byte reference at \(width)x\(height)")
            try expect(result.totalSamples <= MobileHistogramProcessor.maximumSamples && result.totalSamples > 0, "Sample budget was exceeded")
            for start in stride(from: 0, to: 1024, by: 256) {
                try expect(result.bins[start..<start+256].reduce(0,+) == UInt32(result.totalSamples), "A channel dropped/duplicated samples")
            }
            try expect(result.sourceWidth == width && result.sourceHeight == height, "Histogram reports viewport rather than texture dimensions")
            checks += 1
        }
        for rgb in [[0,0,0], [255,255,255], [255,0,0], [0,255,0], [0,0,255]] {
            let bytes = (0..<15).flatMap { _ in rgb.map(UInt8.init)+[UInt8(255)] }
            let result = try await processor.calculate(input: .init(texture: texture(5,3,bytes)), request: MobileHistogramRequest())
            try expect(result.bins == reference(5,3,bytes), "Endpoint/primary channel or luma domain mismatch")
            checks += 1
        }
        let beforeUnsupported = await processor.dispatchedCount
        do {
            _ = try await processor.calculate(input: .init(texture: texture(1,1,[0,0,0,255], format: .bgra8Unorm)), request: MobileHistogramRequest())
            throw HistogramRegressionFailure(message: "Unsupported channel format was accepted")
        } catch is HistogramRegressionFailure { throw HistogramRegressionFailure(message: "Unsupported channel format was accepted") }
        catch {}
        let floatDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        floatDescriptor.storageMode = .shared; floatDescriptor.usage = .shaderRead
        let floatTexture = device.makeTexture(descriptor: floatDescriptor)!
        let invalid = [Float.nan, .infinity, -.infinity, 1]
        invalid.withUnsafeBytes { floatTexture.replace(region: MTLRegionMake2D(0,0,1,1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 16) }
        do {
            _ = try await processor.calculate(input: .init(texture: floatTexture), request: MobileHistogramRequest())
            throw HistogramRegressionFailure(message: "Floating/NaN input was accepted as display RGBA8")
        } catch is HistogramRegressionFailure { throw HistogramRegressionFailure(message: "Floating/NaN input was accepted as display RGBA8") }
        catch {}
        let afterUnsupported = await processor.dispatchedCount
        try expect(afterUnsupported == beforeUnsupported, "Invalid display formats reached the GPU")

        let red = try texture(11,7,(0..<77).flatMap { _ in [UInt8(255),0,0,255] })
        let blue = try texture(11,7,(0..<77).flatMap { _ in [UInt8(0),0,255,255] })
        let model = MobileHistogramModel(processor: processor, debounceNanoseconds: 20_000_000)
        await model.update(texture: red)
        let first = model.histogram
        let count = await processor.dispatchedCount
        await model.update(texture: red)
        let duplicateCount = await processor.dispatchedCount
        try expect(duplicateCount == count, "Identical texture was recalculated")
        try expect(model.histogram == first && model.isUpdating == false, "Dedup changed a completed result")
        let unsupported = try texture(1,1,[0,0,0,255], format: .bgra8Unorm)
        await model.update(texture: unsupported)
        try expect(model.histogram == nil, "An invalid texture retained another image's histogram")
        await model.update(texture: red)
        try expect(model.histogram == first, "A failed update poisoned the preceding cached texture")
        let stale = Task { await model.update(texture: blue) }
        await Task.yield()
        await model.update(texture: red)
        await stale.value
        try expect(model.histogram == first, "An in-flight texture overwrote a restored cached image")
        await model.update(texture: blue, isComparing: true)
        try expect(model.histogram?.checksum != first?.checksum && model.histogram?.totalSamples == 77,
                   "Compare/original texture reused the developed histogram")
        let cancelBefore = await processor.dispatchedCount
        let pending = Task { await model.update(texture: red) }
        await Task.yield(); model.cancel(clear: true)
        await pending.value
        let cancelAfter = await processor.dispatchedCount
        try expect(cancelBefore == cancelAfter && model.histogram == nil && !model.isUpdating, "Closing histogram still computed or published pending work")
        let stop = MobileHistogramRequest(); stop.cancel()
        do {
            _ = try await processor.calculate(input: .init(texture: red), request: stop)
            throw HistogramRegressionFailure(message: "A cancelled request ran")
        } catch is HistogramRegressionFailure { throw HistogramRegressionFailure(message: "A cancelled request ran") }
        catch {}
        print("PASS histogram: \(checks) real GPU distributions, 4-channel sums, <=256k sampling, invalid formats/NaNs, identity dedup, comparison, restored-cache staleness and closed-state cancellation")
    }
}
#endif
