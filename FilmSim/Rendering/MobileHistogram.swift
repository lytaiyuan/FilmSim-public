import Foundation
import Metal
import Observation

struct MobileHistogram: Sendable, Equatable {
    /// R, G, B, encoded-domain Rec.709 luma; 256 bins per channel.
    let bins: [UInt32]
    let sourceWidth: Int
    let sourceHeight: Int
    let totalSamples: Int
    var red: ArraySlice<UInt32> { bins[0..<256] }
    var green: ArraySlice<UInt32> { bins[256..<512] }
    var blue: ArraySlice<UInt32> { bins[512..<768] }
    var luma: ArraySlice<UInt32> { bins[768..<1024] }
    var checksum: String {
        var value: UInt64 = 14_695_981_039_346_656_037
        for count in bins { value = (value ^ UInt64(count)) &* 1_099_511_628_211 }
        return String(value, radix: 16)
    }
    var accessibilityValue: String { "source=\(sourceWidth)x\(sourceHeight);samples=\(totalSamples);checksum=\(checksum)" }
}

private enum MobileHistogramFailure: Error { case unavailable, unsupportedTexture, cancelled, gpu(String) }

/// MobilePreview publishes only completed, immutable textures. Histogram and
/// canvas are concurrent readers; neither writes this resource after publish.
/// The wrapper states that contract on SDKs whose MTLTexture lacks Sendable.
struct MobileHistogramInput: @unchecked Sendable { let texture: MTLTexture }

/// GPU jobs cannot be unscheduled after commit. Cancellation prevents pending
/// work from being encoded and prevents any in-flight result from being shown.
final class MobileHistogramRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func check() throws { if isCancelled || Task.isCancelled { throw MobileHistogramFailure.cancelled } }
}

/// Only the four 256-bin counters cross back to the CPU. Pipeline creation and
/// command completion run away from MainActor; no synchronous GPU wait is used.
actor MobileHistogramProcessor {
    static let maximumSamples = 256 * 1024
    private let suppliedLibrary: MTLLibrary?
    private var deviceIdentifier: ObjectIdentifier?
    private var pipeline: MTLComputePipelineState?
    private var queue: MTLCommandQueue?
    private(set) var dispatchedCount = 0

    init(library: MTLLibrary? = nil) { suppliedLibrary = library }

    nonisolated static func sampleGrid(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (0, 0) }
        let pixels = Double(width) * Double(height)
        guard pixels > Double(maximumSamples) else { return (width, height) }
        let scale = sqrt(Double(maximumSamples) / pixels)
        let h = min(height, maximumSamples, max(1, Int((Double(height) * scale).rounded(.down))))
        let w = min(width, maximumSamples / h, max(1, Int((Double(width) * scale).rounded(.down))))
        return (w, h)
    }

    func calculate(input: MobileHistogramInput, request: MobileHistogramRequest) async throws -> MobileHistogram {
        try request.check()
        let texture = input.texture
        guard texture.textureType == .type2D, texture.pixelFormat == .rgba8Unorm,
              texture.width > 0, texture.height > 0 else { throw MobileHistogramFailure.unsupportedTexture }
        let device = texture.device
        if pipeline == nil || deviceIdentifier != ObjectIdentifier(device) {
            guard let library = suppliedLibrary ?? device.makeDefaultLibrary(),
                  let function = library.makeFunction(name: "mobileHistogram"),
                  let commandQueue = device.makeCommandQueue() else { throw MobileHistogramFailure.unavailable }
            pipeline = try await device.makeComputePipelineState(function: function)
            queue = commandQueue; deviceIdentifier = ObjectIdentifier(device)
        }
        let grid = Self.sampleGrid(width: texture.width, height: texture.height)
        guard let pipeline, let command = queue?.makeCommandBuffer(),
              let bins = device.makeBuffer(length: 4 * 256 * MemoryLayout<UInt32>.size, options: .storageModeShared),
              let clear = command.makeBlitCommandEncoder() else { throw MobileHistogramFailure.unavailable }
        bins.label = "FilmSim histogram 4x256"
        clear.fill(buffer: bins, range: 0..<bins.length, value: 0)
        clear.endEncoding()
        guard let encoder = command.makeComputeCommandEncoder() else { throw MobileHistogramFailure.unavailable }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBuffer(bins, offset: 0, index: 0)
        var size = SIMD2<UInt32>(UInt32(grid.width), UInt32(grid.height))
        encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
        // Uniform groups also work on devices without nonuniform dispatch.
        // The kernel rejects padded threads before sampling or counting.
        encoder.dispatchThreadgroups(MTLSize(width: (grid.width - 1) / width + 1,
            height: (grid.height - 1) / height + 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        try request.check()
        dispatchedCount += 1
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            command.addCompletedHandler { completed in
                if completed.status == .completed { continuation.resume() }
                else { continuation.resume(throwing: MobileHistogramFailure.gpu(completed.error?.localizedDescription ?? "Histogram GPU failure")) }
            }
            command.commit()
        }
        try request.check()
        let values = Array(UnsafeBufferPointer(start: bins.contents().assumingMemoryBound(to: UInt32.self), count: 4 * 256))
        return MobileHistogram(bins: values, sourceWidth: texture.width, sourceHeight: texture.height,
                               totalSamples: grid.width * grid.height)
    }
}

@Observable @MainActor
final class MobileHistogramModel {
    private(set) var histogram: MobileHistogram?
    private(set) var isUpdating = false
    @ObservationIgnored private let processor: MobileHistogramProcessor
    @ObservationIgnored private let debounceNanoseconds: UInt64
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var request: MobileHistogramRequest?
    @ObservationIgnored private var activeKey: Key?
    @ObservationIgnored private var completedKey: Key?
    @ObservationIgnored private weak var completedTexture: AnyObject?

    private struct Key: Equatable { let texture: ObjectIdentifier; let comparing: Bool }

    init(processor: MobileHistogramProcessor = MobileHistogramProcessor(), debounceNanoseconds: UInt64 = 120_000_000) {
        self.processor = processor; self.debounceNanoseconds = debounceNanoseconds
    }

    func update(texture: MTLTexture?, isComparing: Bool = false) async {
        guard let texture else { clear(); return }
        let key = Key(texture: ObjectIdentifier(texture), comparing: isComparing)
        if key == completedKey, completedTexture === (texture as AnyObject) {
            // Returning to the cached texture must also invalidate a newer
            // in-flight request; it must not overwrite this restored result.
            cancel()
            return
        }
        if key == activeKey, request?.isCancelled == false { return }
        request?.cancel()
        generation &+= 1
        let current = generation, token = MobileHistogramRequest()
        let input = MobileHistogramInput(texture: texture)
        request = token; activeKey = key; isUpdating = true
        do {
            let value = try await withTaskCancellationHandler {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
                try token.check()
                return try await processor.calculate(input: input, request: token)
            } onCancel: { token.cancel() }
            if generation == current, !token.isCancelled, !Task.isCancelled {
                histogram = value; completedKey = key; completedTexture = texture as AnyObject
            }
        } catch {
            if generation == current, !token.isCancelled, !Task.isCancelled {
                histogram = nil; completedKey = nil; completedTexture = nil
            }
        }
        if generation == current { request = nil; activeKey = nil; isUpdating = false }
    }

    func cancel(clear: Bool = false) {
        generation &+= 1
        request?.cancel(); request = nil; activeKey = nil; isUpdating = false
        if clear { histogram = nil; completedKey = nil; completedTexture = nil }
    }
    func clear() { cancel(clear: true) }
}
