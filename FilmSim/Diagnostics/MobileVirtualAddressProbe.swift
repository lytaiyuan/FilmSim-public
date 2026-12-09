#if DEBUG && os(iOS) && !targetEnvironment(simulator)
import Foundation
import Darwin

/// Address reservation only. This deliberately never faults an image page,
/// preallocates physical storage, creates Metal buffers or reads user photos.
public enum MobileVirtualAddressProbe {
    private static let requestedMapBytes = 787_631_760
    private static let maximumMappings = 64

    public static func run(reportURL: URL) throws {
        let pageSize = Int(getpagesize())
        guard pageSize > 0 else { throw ProbeError.message("无法读取虚拟地址探针的页大小。") }
        let perMapBytes = ((requestedMapBytes + pageSize - 1) / pageSize) * pageSize
        let limits = [resourceLimit(RLIMIT_AS, name: "RLIMIT_AS"), resourceLimit(RLIMIT_DATA, name: "RLIMIT_DATA")]
        let before = snapshot()
        var cleanupErrors: [SystemFailure] = []
        // reserve() owns both the file and every mapping. Its defer blocks run
        // before it returns, including when setup throws, so this later
        // snapshot and all report I/O happen after cleanup.
        let attempt = try reserve(perMapBytes: perMapBytes, cleanupErrors: &cleanupErrors)
        let afterCleanup = snapshot()
        let report = Report(requestedMapBytes: UInt64(requestedMapBytes), pageSizeBytes: UInt64(pageSize),
            perMapBytes: UInt64(perMapBytes), maximumMappings: maximumMappings,
            successfulMapCount: attempt.count, totalMappedBytes: UInt64(perMapBytes) * UInt64(attempt.count),
            mappingLimitReached: attempt.count == maximumMappings,
            firstFailure: attempt.failure, before: before, mappedPeak: attempt.peak,
            afterCleanup: afterCleanup, resourceLimits: limits,
            cleanupComplete: cleanupErrors.isEmpty, cleanupErrors: cleanupErrors,
            lowerBoundNote: "This demonstrates additional virtual-address reservations for this mapping size in the current process and signing configuration. Total mapped bytes are not a precise measure of remaining usable VA or RAM. Fragmentation, current mappings, OS limits and the 64-map cap affect the result; no mapped page was accessed.")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: reportURL, options: .atomic)
        print("FilmSim virtual address probe: \(report.cleanupComplete ? "PASS" : "FAIL") maps=\(attempt.count) per_map=\(perMapBytes) total_mapped=\(report.totalMappedBytes) report=\(reportURL.path)")
        print(String(decoding: data, as: UTF8.self))
        guard cleanupErrors.isEmpty else {
            throw ProbeError.message("虚拟地址探针清理失败；详情已写入报告。")
        }
    }

    private static func reserve(perMapBytes: Int, cleanupErrors: inout [SystemFailure]) throws -> Attempt {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("FilmSim-VA-Probe-XXXXXX")
        var template = temporary.path.utf8CString
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw ProbeError.system(SystemFailure(operation: "mkstemp", code: errno)) }
        defer {
            if close(fd) != 0 { cleanupErrors.append(SystemFailure(operation: "close", code: errno)) }
        }
        // The directory entry disappears before resizing/mapping. No image
        // bytes are written, and closing the descriptor reclaims the sparse file.
        let unlinkResult = template.withUnsafeBufferPointer { unlink($0.baseAddress!) }
        guard unlinkResult == 0 else {
            let failure = SystemFailure(operation: "unlink", code: errno)
            _ = template.withUnsafeBufferPointer { unlink($0.baseAddress!) }
            throw ProbeError.system(failure)
        }
        guard ftruncate(fd, off_t(perMapBytes)) == 0 else {
            throw ProbeError.system(SystemFailure(operation: "ftruncate", code: errno))
        }
        var mappings: [UnsafeMutableRawPointer?] = []
        mappings.reserveCapacity(maximumMappings)
        defer {
            for address in mappings.reversed() {
                if munmap(address, perMapBytes) != 0 {
                    cleanupErrors.append(SystemFailure(operation: "munmap", code: errno))
                }
            }
        }
        var firstFailure: SystemFailure?
        for _ in 0..<maximumMappings {
            // All aliases refer to offset zero of the same sparse file. Do not
            // dereference, bind, memset, memcpy or expose these addresses.
            let address = mmap(nil, perMapBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
            if address == MAP_FAILED {
                firstFailure = SystemFailure(operation: "mmap", code: errno)
                break
            }
            mappings.append(address)
        }
        return Attempt(count: mappings.count, failure: firstFailure, peak: snapshot())
    }

    private struct Attempt {
        let count: Int
        let failure: SystemFailure?
        let peak: Snapshot
    }

    private struct SystemFailure: Encodable {
        let operation: String
        let errnoCode: Int32
        let errnoString: String
        init(operation: String, code: Int32) {
            self.operation = operation
            errnoCode = code
            errnoString = String(cString: strerror(code))
        }
    }

    private struct Snapshot: Encodable {
        let taskInfoResult: Int32
        let virtualSizeBytes: UInt64?
        let physFootprintBytes: UInt64?
        let regionCount: UInt64?
        let minimumAddress: UInt64?
        let maximumAddress: UInt64?
    }

    private static func snapshot() -> Snapshot {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        func includes<Value>(_ field: KeyPath<task_vm_info_data_t, Value>) -> Bool {
            guard result == KERN_SUCCESS, let offset = MemoryLayout<task_vm_info_data_t>.offset(of: field) else { return false }
            return Int(count) * MemoryLayout<integer_t>.size >= offset + MemoryLayout<Value>.size
        }
        return Snapshot(taskInfoResult: result,
            virtualSizeBytes: includes(\.virtual_size) ? UInt64(info.virtual_size) : nil,
            physFootprintBytes: includes(\.phys_footprint) ? UInt64(info.phys_footprint) : nil,
            regionCount: includes(\.region_count) && info.region_count >= 0 ? UInt64(info.region_count) : nil,
            minimumAddress: includes(\.min_address) ? UInt64(info.min_address) : nil,
            maximumAddress: includes(\.max_address) ? UInt64(info.max_address) : nil)
    }

    private struct ResourceLimit: Encodable {
        let name: String
        let soft: String?
        let hard: String?
        let failure: SystemFailure?
    }

    private static func resourceLimit(_ resource: Int32, name: String) -> ResourceLimit {
        var limit = rlimit()
        guard getrlimit(resource, &limit) == 0 else {
            return ResourceLimit(name: name, soft: nil, hard: nil, failure: SystemFailure(operation: "getrlimit", code: errno))
        }
        // Darwin's RLIM_INFINITY is ((uint64_t(1) << 63) - 1); that C
        // expression macro is not imported into Swift by the iOS SDK.
        func description(_ value: rlim_t) -> String { value == rlim_t(Int64.max) ? "unlimited" : String(value) }
        return ResourceLimit(name: name, soft: description(limit.rlim_cur), hard: description(limit.rlim_max), failure: nil)
    }

    private struct Report: Encodable {
        let schemaVersion = 1
        let requestedMapBytes: UInt64
        let pageSizeBytes: UInt64
        let perMapBytes: UInt64
        let maximumMappings: Int
        let successfulMapCount: Int
        let totalMappedBytes: UInt64
        let mappingLimitReached: Bool
        let firstFailure: SystemFailure?
        let before: Snapshot
        let mappedPeak: Snapshot
        let afterCleanup: Snapshot
        let resourceLimits: [ResourceLimit]
        let cleanupComplete: Bool
        let cleanupErrors: [SystemFailure]
        let lowerBoundNote: String
    }

    private enum ProbeError: LocalizedError {
        case system(SystemFailure)
        case message(String)
        var errorDescription: String? {
            switch self {
            case .system(let failure): return "虚拟地址探针 \(failure.operation) 失败：\(failure.errnoString)（\(failure.errnoCode)）。"
            case .message(let value): return value
            }
        }
    }
}
#endif
