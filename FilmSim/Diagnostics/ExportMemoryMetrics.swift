import Foundation
import Dispatch
import Darwin
import os

/// The fixed facts one export attempt is identified by: which photo, at which
/// option, on which build. A support report that cannot name the build or the
/// requested tier cannot be matched to a screenshot, so these are recorded at
/// the attempt's start rather than reconstructed from the app later.
///
/// `taskID` is the join key for the rest of the report. One export attempt gets
/// one task ID; its render phases, GPU submissions, scene transitions and
/// failures all carry it, and a resumed attempt is a new task rather than a
/// continuation of this record.
struct MobileExportDiagnosticContext: Sendable, Encodable {
    var taskID: String
    /// Nil means the user asked for the full source resolution.
    var requestedLongEdge: Int?
    var format: String
    var quality: Double
    var colorSpace: String
    var sourceWidth: Int
    var sourceHeight: Int
    var isRAW: Bool
    var photoID: String
    var filename: String
    var appVersion: String
    var appBuild: String
    var engineBuild: String
    var osVersion: String
    var deviceModel: String
    var thermalState: String
    var scenePhase: String
    var startedAtUptimeNanoseconds: UInt64

    static func make(taskID: String, engineBuild: String, longEdge: Int?, format: String,
                     quality: Double, colorSpace: String, sourceWidth: Int, sourceHeight: Int,
                     isRAW: Bool, photoID: String, filename: String, scenePhase: String) -> Self {
        let bundle = Bundle.main
        return Self(taskID: taskID, requestedLongEdge: longEdge, format: format,
                    quality: quality, colorSpace: colorSpace,
                    sourceWidth: sourceWidth, sourceHeight: sourceHeight, isRAW: isRAW,
                    photoID: photoID, filename: filename,
                    appVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
                    appBuild: bundle.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
                    engineBuild: engineBuild, osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    deviceModel: Self.hardwareModel, thermalState: Self.thermalStateName,
                    scenePhase: scenePhase,
                    startedAtUptimeNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    /// The hardware identifier, not the marketing name: `iPhone13,4` is what a
    /// performance report needs, and it is what a device log prints.
    static var hardwareModel: String {
        #if targetEnvironment(simulator)
        if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return model + " (simulator)"
        }
        return "simulator"
        #else
        var name = utsname()
        guard uname(&name) == 0 else { return "unknown" }
        // The capacity is read into a local first: reading it inside the
        // pointer closure is an overlapping access to the same storage.
        let capacity = MemoryLayout.size(ofValue: name.machine)
        return withUnsafePointer(to: &name.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
        }
        #endif
    }

    static var thermalStateName: String { thermalName(ProcessInfo.processInfo.thermalState) }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown(\(state.rawValue))"
        }
    }
}

/// The diagnostic half of an export report: what the GPU was asked to do, when
/// the scene changed, how large the render actually was, and which error the
/// driver or the platform returned.
///
/// The Metal submit records are written by the engine on its render thread
/// through `spk_gpu_submit_callback`; everything else is written by the app.
/// One lock guards the record set, and no callback runs while it is held, so a
/// submission never waits on a report writer.
final class MobileExportDiagnostics: @unchecked Sendable {
    /// One submission, as the engine reported it. `sequence` counts accepted
    /// records in order; `phase` is the export stage that was running and
    /// `scenePhase` is the app's scene at that moment, which is the pair a
    /// background rejection has to be read against.
    struct GPUSubmission: Sendable, Encodable {
        let sequence: Int
        let atMilliseconds: Double
        let phase: String?
        let scenePhase: String
        let label: String
        let dispatchThreads: UInt64
        let dispatchCount: UInt32
        /// Host monotonic clock (`CLOCK_UPTIME_RAW`), joinable to Swift's
        /// `DispatchTime.uptimeNanoseconds` timeline.
        let commitUptimeNanoseconds: UInt64
        let waitMilliseconds: Double
        /// Metal's own `CFTimeInterval` values; nil when the driver reported
        /// none (a refused or failed submission).
        let gpuStartSeconds: Double?
        let gpuEndSeconds: Double?
        let status: String
        let errorDomain: String?
        let errorCode: Int?
        let errorMessage: String?
        let exportMemoryMode: Bool
    }
    struct ScenePhaseEvent: Sendable, Encodable {
        let phase: String
        let atMilliseconds: Double
    }
    struct Size: Sendable, Encodable {
        let width: Int
        let height: Int
    }
    struct Failure: Sendable, Encodable {
        let domain: String
        let code: Int
        let message: String
        let atMilliseconds: Double
    }
    struct Interruption: Sendable, Encodable {
        let cause: String
        let detail: String
        let atMilliseconds: Double
    }
    struct Report: Sendable, Encodable {
        let taskID: String
        let context: MobileExportDiagnosticContext?
        let scenePhases: [ScenePhaseEvent]
        let gpuSubmissions: [GPUSubmission]
        let renderSize: Size?
        let outputSize: Size?
        let failures: [Failure]
        let interruptions: [Interruption]
        let droppedSubmissions: Int
    }

    /// A 48 MP banded export commits a few hundred submissions; a pathological
    /// one must not be able to grow the report without bound. Records past the
    /// cap are counted, not silently lost.
    static let maximumSubmissions = 4096

    let taskID: String
    private let startedAt: UInt64
    private let lock = NSLock()
    private let context: MobileExportDiagnosticContext?
    private var scenePhases: [ScenePhaseEvent] = []
    private var submissions: [GPUSubmission] = []
    private var droppedSubmissions = 0
    private var renderSize: Size?
    private var outputSize: Size?
    private var failures: [Failure] = []
    private var interruptions: [Interruption] = []
    private var currentPhase: String?
    private var currentScenePhase: String

    init(context: MobileExportDiagnosticContext? = nil) {
        self.context = context
        taskID = context?.taskID ?? UUID().uuidString
        startedAt = DispatchTime.now().uptimeNanoseconds
        currentScenePhase = context?.scenePhase ?? "unknown"
    }

    /// The stage a later submission is tagged with. Set by the memory sampler's
    /// phase boundaries, which run on the render thread.
    func notePhase(_ name: String?) {
        lock.lock(); currentPhase = name; lock.unlock()
    }

    func noteScenePhase(_ phase: String) {
        let at = milliseconds()
        lock.lock()
        currentScenePhase = phase
        scenePhases.append(ScenePhaseEvent(phase: phase, atMilliseconds: at))
        lock.unlock()
    }

    /// Called from the engine's submission callback on the render thread. The
    /// strings are converted before the C record goes out of scope.
    func noteGPUSubmission(label: String, dispatchThreads: UInt64, dispatchCount: UInt32,
                           commitUptimeNanoseconds: UInt64, waitMilliseconds: Double,
                           gpuStartSeconds: Double, gpuEndSeconds: Double, status: Int32,
                           errorDomain: String, errorCode: Int32, errorMessage: String,
                           exportMemoryMode: Bool) {
        let at = milliseconds()
        lock.lock()
        guard submissions.count < Self.maximumSubmissions else {
            droppedSubmissions += 1
            lock.unlock()
            return
        }
        submissions.append(GPUSubmission(
            sequence: submissions.count, atMilliseconds: at, phase: currentPhase,
            scenePhase: currentScenePhase, label: label, dispatchThreads: dispatchThreads,
            dispatchCount: dispatchCount, commitUptimeNanoseconds: commitUptimeNanoseconds,
            waitMilliseconds: waitMilliseconds,
            gpuStartSeconds: gpuStartSeconds >= 0 ? gpuStartSeconds : nil,
            gpuEndSeconds: gpuEndSeconds >= 0 ? gpuEndSeconds : nil,
            status: Self.statusName(status),
            errorDomain: errorDomain.isEmpty ? nil : errorDomain,
            errorCode: status == 2 ? Int(errorCode) : nil,
            errorMessage: errorMessage.isEmpty ? nil : errorMessage,
            exportMemoryMode: exportMemoryMode))
        lock.unlock()
        // A failed or refused submission is the event a report is read for;
        // completed ones stay in the file and off the console.
        if status != 0 {
            print("FilmSim export gpu: \(status == 1 ? "refused" : "failed") label=\(label) dispatches=\(dispatchCount) threads=\(dispatchThreads) domain=\(errorDomain) code=\(errorCode) message=\(errorMessage)")
        }
    }

    func noteRenderSize(width: Int, height: Int) {
        lock.lock(); renderSize = Size(width: width, height: height); lock.unlock()
    }

    func noteOutputSize(width: Int, height: Int) {
        lock.lock(); outputSize = Size(width: width, height: height); lock.unlock()
    }

    /// The error's NSError identity, not only its text: an `ImageIO` or
    /// `MTLCommandBufferErrorDomain` code is what distinguishes a failure the
    /// driver reported from one the app wrapped.
    func noteFailure(_ error: Error) {
        let nsError = error as NSError
        noteFailure(domain: nsError.domain, code: nsError.code, message: nsError.localizedDescription)
    }

    func noteFailure(domain: String, code: Int, message: String) {
        let at = milliseconds()
        lock.lock()
        failures.append(Failure(domain: domain, code: code, message: message, atMilliseconds: at))
        lock.unlock()
    }

    func noteInterruption(cause: String, detail: String) {
        let at = milliseconds()
        lock.lock()
        interruptions.append(Interruption(cause: cause, detail: detail, atMilliseconds: at))
        lock.unlock()
    }

    func makeReport() -> Report {
        lock.lock()
        defer { lock.unlock() }
        return Report(taskID: taskID, context: context, scenePhases: scenePhases,
                      gpuSubmissions: submissions, renderSize: renderSize, outputSize: outputSize,
                      failures: failures, interruptions: interruptions,
                      droppedSubmissions: droppedSubmissions)
    }

    private func milliseconds() -> Double {
        let now = DispatchTime.now().uptimeNanoseconds
        return Double(now >= startedAt ? now - startedAt : 0) / 1_000_000
    }

    private static func statusName(_ status: Int32) -> String {
        switch status {
        case 0: "completed"
        case 1: "refused"
        case 2: "failed"
        default: "unknown(\(status))"
        }
    }
}

/// Process measurements, independent of the Metal pool's allocation ledger.
/// Sampling is best-effort: 20 ms ticks can miss a shorter peak. The optional
/// OS ledger peak is reported separately because it covers the process's whole
/// lifetime and cannot be attributed to this export when an older peak wins.
///
/// Since schema 2 this is also the export attempt's diagnostics report: the
/// context, scene timeline, GPU submissions, actual render/output size and the
/// error identities are embedded under `diagnostics`, keyed by one task ID. A
/// failed attempt writes its own file (`<name>.failure-<task>.memory.json`) so
/// a retry cannot overwrite the record of the failure it is retrying.
final class ExportMemoryMetrics: @unchecked Sendable {
    private struct Reading {
        let at: UInt64
        let footprint: UInt64?
        let available: UInt64?
        let lifetimePeak: UInt64?
        let virtualSize: UInt64?
        let regionCount: UInt64?
        let minimumAddress: UInt64?
        let maximumAddress: UInt64?
    }
    private struct Phase: Encodable {
        var name: String
        var startedMilliseconds: Double
        var durationMilliseconds: Double = 0
        var startFootprintBytes: UInt64?
        var endFootprintBytes: UInt64?
        var sampledPeakBytes: UInt64?
        var startVirtualSizeBytes: UInt64?
        var endVirtualSizeBytes: UInt64?
        var sampledPeakVirtualSizeBytes: UInt64?
        var startRegionCount: UInt64?
        var endRegionCount: UInt64?
        var sampledPeakRegionCount: UInt64?
        var minimumAvailableBytes: UInt64?
        var thermalState: String?
        var sampleCount = 0
    }
    private struct Report: Encodable {
        let schemaVersion = 2
        let label: String
        let taskID: String?
        let platform: String
        let appVersion: String?
        let appBuild: String?
        let intervalMilliseconds: Int
        let success: Bool
        let error: String?
        let durationMilliseconds: Double
        let startFootprintBytes: UInt64?
        let endFootprintBytes: UInt64?
        let sampledPeakBytes: UInt64?
        let startVirtualSizeBytes: UInt64?
        let endVirtualSizeBytes: UInt64?
        let sampledPeakVirtualSizeBytes: UInt64?
        let startRegionCount: UInt64?
        let endRegionCount: UInt64?
        let sampledPeakRegionCount: UInt64?
        let minimumVirtualAddress: UInt64?
        let maximumVirtualAddress: UInt64?
        let ledgerPeakBeforeBytes: UInt64?
        let ledgerPeakAfterBytes: UInt64?
        let startAvailableBytes: UInt64?
        let endAvailableBytes: UInt64?
        let minimumAvailableBytes: UInt64?
        let lowMemoryThresholdBytes: UInt64?
        let lowMemoryTriggered: Bool
        let availableMemorySource: String
        let sampleCount: Int
        let failedSampleCount: Int
        let phases: [Phase]
        let reportPath: String?
        let diagnostics: MobileExportDiagnostics.Report?
    }

    private let lock = NSLock()
    private let timer: DispatchSourceTimer
    private let label: String
    private let reportURL: URL?
    private let failureReportURL: URL?
    private let interval: Int
    private let lowMemoryThreshold: UInt64?
    private let onLowMemory: (@Sendable () -> Void)?
    private let diagnostics: MobileExportDiagnostics?
    private let first: Reading
    private var latest: Reading
    private var peak: UInt64?
    private var peakVirtualSize: UInt64?
    private var peakRegionCount: UInt64?
    private var minimumAvailable: UInt64?
    private var samples = 0
    private var failedSamples = 0
    private var active: Phase?
    private var phases: [Phase] = []
    private var finalData: Data?
    private var lowMemoryTriggered = false

    init(label: String = "export", reportURL: URL? = nil, failureReportURL: URL? = nil,
         intervalMilliseconds: Int = 20, minAvailableBytes: UInt64? = nil,
         diagnostics: MobileExportDiagnostics? = nil,
         onLowMemory: (@Sendable () -> Void)? = nil) {
        self.label = String(label.filter { !$0.isNewline && !$0.isWhitespace }.prefix(96))
        self.reportURL = reportURL
        self.failureReportURL = failureReportURL
        self.diagnostics = diagnostics
        lowMemoryThreshold = minAvailableBytes; self.onLowMemory = onLowMemory
        interval = min(1000, max(10, intervalMilliseconds))
        let reading = Self.read()
        first = reading; latest = reading
        peak = reading.footprint; minimumAvailable = reading.available
        peakVirtualSize = reading.virtualSize; peakRegionCount = reading.regionCount
        samples = 1; failedSamples = reading.footprint == nil ? 1 : 0
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "filmsim.export.memory", qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(interval), repeating: .milliseconds(interval), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        print("FilmSim export memory: \(self.label) begin task=\(diagnostics?.taskID ?? "unattributed") footprint=\(Self.number(reading.footprint)) available=\(Self.number(reading.available)) ledger_lifetime_peak=\(Self.number(reading.lifetimePeak)) virtual_size=\(Self.number(reading.virtualSize)) regions=\(Self.number(reading.regionCount)) va_min=\(Self.number(reading.minimumAddress)) va_max=\(Self.number(reading.maximumAddress))")
    }

    deinit { timer.setEventHandler {}; timer.cancel() }

    /// Begins a sequential phase; any previous phase is closed at this boundary.
    func beginPhase(_ name: String) {
        let value = Self.read()
        lock.lock()
        guard finalData == nil else { lock.unlock(); return }
        record(value)
        closePhase(at: value)
        active = Phase(name: name, startedMilliseconds: milliseconds(value.at),
                       startFootprintBytes: value.footprint, sampledPeakBytes: value.footprint,
                       startVirtualSizeBytes: value.virtualSize, sampledPeakVirtualSizeBytes: value.virtualSize,
                       startRegionCount: value.regionCount, sampledPeakRegionCount: value.regionCount,
                       minimumAvailableBytes: value.available,
                       thermalState: MobileExportDiagnosticContext.thermalStateName, sampleCount: 1)
        lock.unlock()
        diagnostics?.notePhase(name)
        print("FilmSim export memory: \(label) phase=\(name) begin footprint=\(Self.number(value.footprint)) available=\(Self.number(value.available)) virtual_size=\(Self.number(value.virtualSize)) regions=\(Self.number(value.regionCount))")
    }

    func endPhase(_ name: String) {
        let value = Self.read()
        lock.lock()
        guard finalData == nil, active?.name == name else { lock.unlock(); return }
        record(value)
        let phasePeak = active?.sampledPeakBytes
        closePhase(at: value)
        lock.unlock()
        diagnostics?.notePhase(nil)
        print("FilmSim export memory: \(label) phase=\(name) end footprint=\(Self.number(value.footprint)) sampled_peak=\(Self.number(phasePeak)) available=\(Self.number(value.available)) virtual_size=\(Self.number(value.virtualSize)) regions=\(Self.number(value.regionCount))")
    }

    /// Stops sampling, returns a JSON report and optionally atomically writes it.
    /// Instrumentation file failures are logged and never fail the image export.
    /// Repeated finish calls return the same bytes without restarting sampling.
    @discardableResult
    func finish(success: Bool, error: String? = nil) -> Data {
        let value = Self.read()
        lock.lock()
        if let finalData { lock.unlock(); return finalData }
        record(value)
        closePhase(at: value)
        diagnostics?.notePhase(nil)
        let destination = success ? reportURL : (failureReportURL ?? reportURL)
        let report = Report(label: label,
            taskID: diagnostics?.taskID,
            platform: Self.platform,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
            intervalMilliseconds: interval,
            success: success, error: error, durationMilliseconds: milliseconds(value.at),
            startFootprintBytes: first.footprint, endFootprintBytes: latest.footprint,
            sampledPeakBytes: peak,
            startVirtualSizeBytes: first.virtualSize, endVirtualSizeBytes: latest.virtualSize,
            sampledPeakVirtualSizeBytes: peakVirtualSize,
            startRegionCount: first.regionCount, endRegionCount: latest.regionCount,
            sampledPeakRegionCount: peakRegionCount,
            minimumVirtualAddress: first.minimumAddress, maximumVirtualAddress: latest.maximumAddress,
            ledgerPeakBeforeBytes: first.lifetimePeak, ledgerPeakAfterBytes: latest.lifetimePeak,
            startAvailableBytes: first.available, endAvailableBytes: latest.available,
            minimumAvailableBytes: minimumAvailable, lowMemoryThresholdBytes: lowMemoryThreshold,
            lowMemoryTriggered: lowMemoryTriggered, availableMemorySource: Self.availableSource,
            sampleCount: samples, failedSampleCount: failedSamples, phases: phases,
            reportPath: destination?.path,
            diagnostics: diagnostics?.makeReport())
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? encoder.encode(report)) ?? Data("{\"instrumentation_error\":\"Cannot encode memory report\"}".utf8)
        finalData = data
        lock.unlock()
        timer.setEventHandler {}; timer.cancel()
        if let destination {
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            } catch { print("FilmSim export memory: report write failed: \(error.localizedDescription)") }
        }
        print("FilmSim export memory: \(label) finish success=\(success) task=\(diagnostics?.taskID ?? "unattributed") sampled_peak=\(Self.number(report.sampledPeakBytes)) ledger_lifetime_before=\(Self.number(report.ledgerPeakBeforeBytes)) ledger_lifetime_after=\(Self.number(report.ledgerPeakAfterBytes)) samples=\(samples) virtual_peak=\(Self.number(report.sampledPeakVirtualSizeBytes)) regions_peak=\(Self.number(report.sampledPeakRegionCount)) report=\(destination?.path ?? "none")")
        return data
    }

    private func tick() {
        let value = Self.read()
        var handler: (@Sendable () -> Void)?
        lock.lock()
        guard finalData == nil else { lock.unlock(); return }
        record(value)
        if !lowMemoryTriggered, let available = value.available, let threshold = lowMemoryThreshold,
           available < threshold {
            lowMemoryTriggered = true
            handler = onLowMemory
        }
        lock.unlock()
        // Never call back under the sampler lock. The callback may cancel the
        // engine, acquire other locks, or finish this measurement itself.
        if let handler {
            print("FilmSim export memory: \(label) low_available_memory=\(Self.number(value.available)) threshold=\(Self.number(lowMemoryThreshold))")
            handler()
        }
    }
    /// Caller holds lock. Counter memory stays constant; only phase summaries grow.
    private func record(_ value: Reading) {
        guard value.at >= latest.at else { return }
        latest = value; samples += 1
        if let footprint = value.footprint { peak = max(peak ?? 0, footprint) }
        else { failedSamples += 1 }
        if let virtualSize = value.virtualSize { peakVirtualSize = max(peakVirtualSize ?? 0, virtualSize) }
        if let regions = value.regionCount { peakRegionCount = max(peakRegionCount ?? 0, regions) }
        if let available = value.available { minimumAvailable = min(minimumAvailable ?? available, available) }
        if var phase = active {
            phase.sampleCount += 1
            if let footprint = value.footprint { phase.sampledPeakBytes = max(phase.sampledPeakBytes ?? 0, footprint) }
            if let virtualSize = value.virtualSize {
                phase.sampledPeakVirtualSizeBytes = max(phase.sampledPeakVirtualSizeBytes ?? 0, virtualSize)
            }
            if let regions = value.regionCount { phase.sampledPeakRegionCount = max(phase.sampledPeakRegionCount ?? 0, regions) }
            if let available = value.available { phase.minimumAvailableBytes = min(phase.minimumAvailableBytes ?? available, available) }
            active = phase
        }
    }
    private func closePhase(at value: Reading) {
        guard var phase = active else { return }
        phase.durationMilliseconds = max(0, milliseconds(value.at) - phase.startedMilliseconds)
        phase.endFootprintBytes = value.footprint
        phase.endVirtualSizeBytes = value.virtualSize
        phase.endRegionCount = value.regionCount
        phases.append(phase); active = nil
    }
    private func milliseconds(_ time: UInt64) -> Double { Double(time >= first.at ? time - first.at : 0) / 1_000_000 }
    private static func number(_ value: UInt64?) -> String { value.map(String.init) ?? "unavailable" }
    private static var platform: String {
        #if os(iOS)
        #if targetEnvironment(simulator)
        "iOS Simulator"
        #else
        "iOS"
        #endif
        #else
        "macOS"
        #endif
    }
    private static var availableSource: String {
        #if os(iOS)
        "os_proc_available_memory"
        #else
        "unavailable_on_macos"
        #endif
    }
    private static func read() -> Reading {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let returnedBytes = Int(count) * MemoryLayout<integer_t>.size
        let footprintEnd = (MemoryLayout<task_vm_info_data_t>.offset(of: \.phys_footprint) ?? Int.max - 8) + 8
        let peakEnd = (MemoryLayout<task_vm_info_data_t>.offset(of: \.ledger_phys_footprint_peak) ?? Int.max - 8) + 8
        let footprint = result == KERN_SUCCESS && returnedBytes >= footprintEnd ? UInt64(info.phys_footprint) : nil
        let lifetimePeak = result == KERN_SUCCESS && returnedBytes >= peakEnd && info.ledger_phys_footprint_peak > 0
            ? UInt64(info.ledger_phys_footprint_peak) : nil
        func includes<Value>(_ field: KeyPath<task_vm_info_data_t, Value>) -> Bool {
            guard result == KERN_SUCCESS, let offset = MemoryLayout<task_vm_info_data_t>.offset(of: field) else { return false }
            return returnedBytes >= offset + MemoryLayout<Value>.size
        }
        let virtualSize = includes(\.virtual_size) ? UInt64(info.virtual_size) : nil
        let regions = includes(\.region_count) && info.region_count >= 0 ? UInt64(info.region_count) : nil
        let minimumAddress = includes(\.min_address) ? UInt64(info.min_address) : nil
        let maximumAddress = includes(\.max_address) ? UInt64(info.max_address) : nil
        #if os(iOS)
        let available: UInt64? = UInt64(os_proc_available_memory())
        #else
        let available: UInt64? = nil
        #endif
        return Reading(at: DispatchTime.now().uptimeNanoseconds, footprint: footprint, available: available,
                       lifetimePeak: lifetimePeak, virtualSize: virtualSize, regionCount: regions,
                       minimumAddress: minimumAddress, maximumAddress: maximumAddress)
    }
}
