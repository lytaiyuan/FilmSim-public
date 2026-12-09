#if DEBUG
import SwiftUI
import AVFoundation
import ImageIO
import CoreImage
import CryptoKit

/// Explicit opt-in hardware diagnostic. Merely launching this view never captures a photo.
@MainActor
struct MobileCameraExperimentView: View {
    let folderName: String
    @State private var controller: MobileCameraController
    @State private var running = false
    @State private var status = "等待开始"
    @State private var completed = false
    @State private var idleTimerBeforeView: Bool?
    private let directory: URL
    private var checksResolution: Bool { ProcessInfo.processInfo.arguments.contains("--filmsim-camera-resolution-check") }
    private var checksCapabilitiesOnly: Bool { ProcessInfo.processInfo.arguments.contains("--filmsim-camera-capabilities-check") }
    private var checksControls: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-controls-check") }
    private var checksRestarts: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-restart-check") }
    private var checksFormats: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-format-benchmark") }
    private var checksResponse: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-response-check") }
    private var checksFastReadiness: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-fast-readiness-check") }
    private var checksMetering: Bool { checksCapabilitiesOnly && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-metering-probe") }
    private var checksCaptureAudit: Bool { ProcessInfo.processInfo.arguments.contains("--filmsim-camera-functional-audit") }
    private var checksManualRetake: Bool { ProcessInfo.processInfo.arguments.contains("--filmsim-camera-manual-retake-check") }
    private var checksFrameProbe: Bool { checksCaptureAudit && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-audit-frame-probe") }
    private var startsCaptureAudit: Bool { (checksCaptureAudit || checksManualRetake) && ProcessInfo.processInfo.arguments.contains("--filmsim-camera-audit-auto-start") }

    init(folderName: String) {
        self.folderName = folderName
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let destination = documents.appendingPathComponent(folderName, isDirectory: true)
        directory = destination
        let suite = UserDefaults(suiteName: "FilmSim.CameraExperiment.\(folderName)") ?? .standard
        _controller = State(initialValue: MobileCameraController(preferences: suite,
            captureRoot: destination.appendingPathComponent("CameraLibrary", isDirectory: true)))
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("RAW 相机真机诊断").font(.headline)
            Text(checksManualRetake ? "只用主摄 1×、M 档 f/4、1/8 秒、ISO 55 拍摄四张小尺寸标准 RAW，中间重拍三次；立即核对恢复参数，不额外等待。原片仅在本次隔离目录，不写普通图库或系统相册。"
                 : checksFastReadiness ? "检查 M／S 慢快门、最低 ISO 和光圈边界的真实参数与快门准备，不拍摄、不保存照片。"
                 : checksCaptureAudit ? "实际拍摄各档位、慢快门和 RAW 格式测试片，核对系统回调与原片参数。闪光灯关闭；测试片仅存隔离目录，不进入普通图库或系统相册。"
                 : checksResponse ? "检查调参响应、长快门后的帧时长恢复和拍前曝光稳定门，不拍摄、不保存照片。"
                 : checksFormats ? "对照同一程序的旧配置路径与优化路径，记录格式/尺寸切换到资源准备完成的耗时，不拍摄、不保存照片。"
                 : checksControls ? "检查真实曝光控制与读回，不拍摄、不保存照片。"
                 : checksCapabilitiesOnly ? "只读取镜头、RAW 尺寸和曝光组合能力，不拍摄、不保存照片。"
                 : checksResolution
                 ? "开始后将核对各镜头标准 RAW / ProRAW 的可选尺寸，并拍摄非整档光圈测试。请对准明亮的普通测试场景。闪光灯关闭；原片只存隔离诊断目录，不进入普通图库或系统相册。"
                 : "开始后将用每个后置镜头拍摄自动、M、S、白平衡及可用的 A 档测试原片。请将手机对准普通测试场景。闪光灯关闭；原片只保存到本次诊断目录，不写入普通图库或系统相册。")
                .font(.footnote)
            MobileCameraPreview(session: controller.session, device: controller.currentDevice,
                onFocus: { _ in }, onLock: { _ in },
                onCaptureRotation: { controller.setCaptureRotationAngle($0) })
                .frame(maxHeight: .infinity).background(.black)
            Text(status).font(.footnote).accessibilityIdentifier("camera-experiment-status")
            Button(running ? "正在诊断" : (checksCapabilitiesOnly ? "只读能力检查" : "开始诊断拍摄")) { Task { await run() } }
                .buttonStyle(.borderedProminent).disabled(running || completed)
                .accessibilityIdentifier("camera-experiment-start")
            Text(directory.path).font(.caption2).textSelection(.enabled)
        }
        .padding().onAppear {
            if idleTimerBeforeView == nil { idleTimerBeforeView = UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled = true
        }.onDisappear {
            controller.stop()
            if let previous = idleTimerBeforeView { UIApplication.shared.isIdleTimerDisabled = previous }
            idleTimerBeforeView = nil
        }
        .task { if checksCapabilitiesOnly || startsCaptureAudit { await run() } }
    }

    private func run() async {
        let prefix = "FilmSimCameraExperiment-"
        guard folderName.hasPrefix(prefix), UUID(uuidString: String(folderName.dropFirst(prefix.count))) != nil else {
            status = "拒绝无效的隔离诊断目录名称。"; return
        }
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            status = "诊断目录已经存在，请使用新的 UUID，已有数据未覆盖。"; return
        }
        guard !ProcessInfo.processInfo.arguments.contains("--filmsim-camera-format-benchmark") || checksCapabilitiesOnly else {
            status = "格式计时必须同时启用 capabilities-check；已拒绝进入拍摄路径。"; return
        }
        guard !ProcessInfo.processInfo.arguments.contains("--filmsim-camera-response-check") || checksCapabilitiesOnly else {
            status = "曝光响应检查必须同时启用 capabilities-check；已拒绝进入拍摄路径。"; return
        }
        guard !ProcessInfo.processInfo.arguments.contains("--filmsim-camera-fast-readiness-check") || checksCapabilitiesOnly else {
            status = "端点检查必须启用 capabilities-check，已拒绝拍摄路径。"; return
        }
        guard !ProcessInfo.processInfo.arguments.contains("--filmsim-camera-metering-probe") || checksCapabilitiesOnly else {
            status = "测光检查必须启用 capabilities-check，已拒绝拍摄路径。"; return
        }
        guard !checksManualRetake || !(checksCapabilitiesOnly || checksCaptureAudit || checksResolution) else {
            status = "M 档重拍专项不能与其他诊断模式同时启用。"; return
        }
        running = true
        var report = MobileCameraExperimentReport()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try await write(report)
            #if targetEnvironment(simulator)
            report.status = "unsupported"
            report.message = "Simulator does not provide physical Bayer RAW camera capture. No synthetic substitute used."
            #else
            await controller.start()
            guard controller.state == .running else { throw MobileCameraError.captureFailed(controller.errorMessage ?? "相机未启动") }
            let benchmarkLensID = controller.zoomOptions.first { abs($0.displayFactor-1) < 0.001 }?.lensID
            let lenses = controller.lenses.filter { !checksManualRetake && (!(checksFormats || checksFastReadiness || checksMetering) || $0.id == benchmarkLensID) }
            if checksManualRetake {
                #if !FILMSIM_LEGACY_SHUTTER_CONTROL
                try await runManualRetakeCheck(report: &report)
                #else
                throw MobileCameraError.captureFailed("旧版负对照只允许不拍照检查。")
                #endif
            }
            for lens in lenses {
                await controller.selectLens(lens.id)
                guard controller.selectedLensID == lens.id else {
                    report.lenses.append(.init(id: lens.id, name: lens.name, error: controller.errorMessage ?? "镜头切换失败"))
                    continue
                }
                report.lenses.append(.init(id: lens.id, name: lens.name, capabilities: controller.capabilities, zoomOptions: controller.zoomOptions))
                try await write(report)
                guard controller.capabilities.supportsRAW else { continue }
                if checksCapabilitiesOnly {
                    if checksFastReadiness { try await runFastReadinessChecks(lens: lens, report: &report) }
                    if checksMetering { try await runMeteringChecks(lens: lens, report: &report) }
                    if checksResponse { try await runResponseChecks(lens: lens, report: &report) }
                    if checksFormats { try await runFormatBenchmark(lens: lens, report: &report) }
                    if checksControls { try await runControlChecks(lens: lens, report: &report) }
                    if checksRestarts { try await runRestartChecks(lens: lens, report: &report) }
                    continue
                }
                if checksCaptureAudit {
                    #if !FILMSIM_LEGACY_SHUTTER_CONTROL
                    try await runCaptureAudit(lens: lens, report: &report)
                    continue
                    #else
                    throw MobileCameraError.captureFailed("旧版负对照只允许不拍照检查。")
                    #endif
                }
                if checksResolution {
                    try await runResolutionChecks(lens: lens, report: &report)
                    continue
                }
                let cases: [String] = ["auto", "manual", "manualWB", "shutterPriority"]
                    + (controller.disabledReason(for: .aperturePriority) == nil ? ["aperturePriority"] : [])
                for name in cases {
                    status = "\(lens.name) · \(name)"
                    controller.flash = .off
                    controller.whiteBalanceAuto = name != "manualWB"
                    controller.whiteBalanceTemperature = 4_000
                    controller.whiteBalanceTint = 0
                    controller.exposureBias = 0
                    controller.automaticISO = true
                    controller.automaticAperture = true
                    controller.mode = name == "manual" || name == "manualWB" ? .manual :
                        (name == "shutterPriority" ? .shutterPriority : (name == "aperturePriority" ? .aperturePriority : .auto))
                    controller.shutterSeconds = name == "shutterPriority" ? 1.0 / 250 : 1.0 / 125
                    controller.iso = MobileCameraExposure.clamp(400, to: controller.capabilities.isoRange)
                    if let stop = controller.capabilities.apertureStops.min(by: { abs($0 - 2.8) < abs($1 - 2.8) }) {
                        controller.aperture = stop
                    }
                    await controller.applySettings()
                    if let error = controller.errorMessage {
                        report.captures.append(.init(lensID: lens.id, test: name, error: error))
                        try await write(report)
                        continue
                    }
                    // Let native AE or the bounded legacy S controller converge against the real scene.
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                    do {
                        let capture = try await controller.capture(saveToPhotos: false)
                        let shot = try await Task.detached(priority: .utility) {
                            try MobileCameraExperimentShot.inspect(capture, test: name)
                        }.value
                        report.captures.append(shot)
                    } catch {
                        report.captures.append(.init(lensID: lens.id, test: name, error: error.localizedDescription))
                    }
                    try await write(report)
                }
            }
            report.status = checksCapabilitiesOnly
                ? (report.lenses.contains(where: { $0.supportsRAW })
                   ? (report.controls.allSatisfy { $0.passed } && report.restarts.allSatisfy { $0.passed }
                      && (!checksRestarts || !report.restarts.isEmpty) ? "passed" : "failed") : "unsupported")
                : (report.captures.isEmpty ? "unsupported" : (report.captures.allSatisfy { $0.passed } ? "passed" : "failed"))
            if checksFormats {
                report.status = report.formatSwitches.isEmpty ? "unsupported" : (report.formatSwitches.allSatisfy(\.passed) ? "passed" : "failed")
            }
            if checksResponse {
                report.status = report.exposureResponses.isEmpty ? "unsupported" : (report.exposureResponses.allSatisfy(\.passed) ? "passed" : "failed")
            }
            if checksFastReadiness || checksMetering {
                report.status = report.exposureResponses.isEmpty ? "unsupported" : (report.exposureResponses.allSatisfy(\.passed) ? "passed" : "failed")
            }
            if checksManualRetake {
                report.status = report.captures.count == 4 && report.manualRetakes.count == 3 &&
                    report.captures.allSatisfy(\.passed) && report.manualRetakes.allSatisfy { $0.passed && $0.followingCapturePassed == true }
                    ? "passed" : "failed"
            }
            if report.lenses.contains(where: { $0.error != nil }) { report.status = "failed" }
            #endif
            await controller.stopAndWait()
            try await write(report)
            status = "诊断完成：\(report.status) · \(report.captures.count) 张测试结果"
        } catch {
            await controller.stopAndWait()
            report.status = "failed"; report.message = error.localizedDescription
            try? await write(report)
            status = error.localizedDescription
        }
        running = false
        completed = true
    }

    /// Observes actual live metering over multiple delivered frames. Unlike
    /// readiness this asks whether the software controller changes its owned
    /// parameter and approaches the target; it never submits a photo.
    private func runMeteringChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        let c = controller.capabilities
        let aperture = c.apertureRange.upperBound
        try configureAudit(mode: .manual, shutter: 0.125, aperture: aperture,
            iso: c.isoRange.lowerBound, automaticISO: false, automaticAperture: false)
        await controller.applySettings()
        _ = try await controller.prepareExposureForCapture()

        func observe(_ name: String, mode: MobileCameraMode, shutter: Double?, aperture: Float?, iso: Float?,
                     automaticISO: Bool, bias: Float = 0) async throws {
            status = "\(lens.name) · \(name) · 连续测光，不拍摄"
            var samples = [await controller.exposureSnapshot()]
            let began = ProcessInfo.processInfo.systemUptime
            try configureAudit(mode: mode, shutter: shutter, aperture: aperture, iso: iso,
                automaticISO: automaticISO, automaticAperture: false)
            if controller.exposurePolicy.canAdjustExposureBias {
                guard controller.mutateExposure(.exposureBias(bias)) else { throw MobileCameraError.setupFailed }
            }
            await controller.applySettings()
            while ProcessInfo.processInfo.systemUptime - began < 4 {
                try await Task.sleep(nanoseconds: 80_000_000)
                samples.append(await controller.exposureSnapshot())
            }
            let last = samples.last!
            let telemetryAdvanced = last.sampleSequence > samples[0].sampleSequence
            let targetWithinBounds = last.targetOffset.map { $0.isFinite && abs($0) <= 0.35 } == true || last.atLimit
            let passed = controller.mode == mode && controller.exposurePolicy.automaticISO == automaticISO &&
                telemetryAdvanced && targetWithinBounds && last.fixedParametersMatch && !last.pendingSetter
            report.exposureResponses.append(.init(lensID: lens.id, test: name,
                requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
                requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
                elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1_000,
                samples: samples, passed: passed,
                error: passed ? nil : "测光遥测未前进、固定参数被覆盖或四秒内未达到目标／边界；请检查完整时序"))
            try await write(report)
        }
        try await observe("S-long-autoISO-from-minimum", mode: .shutterPriority, shutter: 0.125,
            aperture: aperture, iso: nil, automaticISO: true)
        try await observe("S-long-autoISO-EV-plus1", mode: .shutterPriority, shutter: 0.125,
            aperture: aperture, iso: nil, automaticISO: true, bias: 1)
        if c.exposureBiasRange.upperBound >= 4 {
            try await observe("S-long-autoISO-EV-plus3-unclipped-probe", mode: .shutterPriority, shutter: 0.125,
                aperture: aperture, iso: nil, automaticISO: true, bias: 3)
            try await observe("S-long-autoISO-EV-plus4-unclipped-probe", mode: .shutterPriority, shutter: 0.125,
                aperture: aperture, iso: nil, automaticISO: true, bias: 4)
        }
        try await observe("S-short-native-autoISO-EV-zero", mode: .shutterPriority, shutter: 1.0 / 125,
            aperture: aperture, iso: nil, automaticISO: true)
        if c.variableAperture && c.exposureSupport.aperturePriorityFixedISO {
            try await observe("A-fixedISO-autoShutter", mode: .aperturePriority, shutter: nil,
                aperture: aperture, iso: MobileCameraExposure.clamp(400, to: c.isoRange), automaticISO: false)
            try await observe("A-fixedISO-autoShutter-EV-plus1", mode: .aperturePriority, shutter: nil,
                aperture: aperture, iso: MobileCameraExposure.clamp(400, to: c.isoRange), automaticISO: false, bias: 1)
        }
    }

    private func write(_ report: MobileCameraExperimentReport) async throws {
        let url = directory.appendingPathComponent("camera-report.json")
        try await Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(report).write(to: url, options: .atomic)
        }.value
    }

    /// Endpoint regression, including the continuous value that the UI rounds
    /// to1/8. This runs on both old and fixed native backends, with no shutter.
    private func runFastReadinessChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        let c = controller.capabilities
        let cases: [(String, MobileCameraMode, Double, Float, Bool)] = [
            ("M-minISO-smallest-opening-exact-1over8", .manual, 0.125, c.apertureRange.upperBound, false),
            ("M-user-continuous-rounded-1over8", .manual, 0.13292489389021472, MobileCameraExposure.clamp(3.9175003, to: c.apertureRange), false),
            ("M-minISO-largest-opening-1over8", .manual, 0.125, c.apertureRange.lowerBound, false),
            ("S-fixedISO-fixed-aperture-1over8", .shutterPriority, 0.125, c.apertureRange.upperBound, false),
            ("S-autoISO-fixed-aperture-1over8", .shutterPriority, 0.125, c.apertureRange.upperBound, true)
        ]
        for (name, mode, shutter, aperture, automaticISO) in cases {
            status = "\(lens.name) · \(name) · 不拍摄"
            var samples: [MobileCameraExposureSnapshot] = [await controller.exposureSnapshot()]
            let started = ProcessInfo.processInfo.systemUptime
            var applicationMilliseconds: Double?
            var gateMilliseconds: Double?
            do {
                try configureAudit(mode: mode, shutter: shutter, aperture: aperture,
                    iso: c.isoRange.lowerBound, automaticISO: automaticISO, automaticAperture: false)
                await controller.applySettings()
                if let error = controller.errorMessage { throw MobileCameraError.captureFailed(error) }
                applicationMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1_000
                samples.append(await controller.exposureSnapshot())
                let gateStart = ProcessInfo.processInfo.systemUptime
                let ready = try await controller.prepareExposureForCapture()
                gateMilliseconds = (ProcessInfo.processInfo.systemUptime - gateStart) * 1_000
                samples.append(ready)
                // A test adapter for the old binary's isStable gate and the
                // fixed binary's distinct isReadyForCapture contract.
                let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ready)) as? [String: Any]
                let readyFlag = encoded?["isReadyForCapture"] as? Bool ?? ready.isStable
                let passed = readyFlag && controller.mode == mode && controller.exposurePolicy.automaticISO == automaticISO
                report.exposureResponses.append(.init(lensID: lens.id, test: name,
                    requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
                    requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
                    elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1_000,
                    samples: samples, passed: passed, error: passed ? nil : "合法慢门未能进入快门准备状态",
                    applyMilliseconds: applicationMilliseconds, gateMilliseconds: gateMilliseconds))
            } catch {
                samples.append(await controller.exposureSnapshot())
                report.exposureResponses.append(.init(lensID: lens.id, test: name,
                    requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
                    requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
                    elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1_000,
                    samples: samples, passed: false, error: error.localizedDescription,
                    applyMilliseconds: applicationMilliseconds, gateMilliseconds: gateMilliseconds))
            }
            try await write(report)
        }
    }

    private func configureAudit(mode: MobileCameraMode, shutter: Double?, aperture: Float?, iso: Float?,
                                automaticISO: Bool?, automaticAperture: Bool?) throws {
        func change(_ mutation: MobileCameraExposureMutation) throws {
            guard controller.mutateExposure(mutation) else {
                throw MobileCameraError.unsupportedMode(controller.errorMessage ?? "诊断参数不支持")
            }
        }
        try change(.mode(mode))
        controller.flash = .off
        guard controller.selectWhiteBalance(.auto) else { throw MobileCameraError.setupFailed }
        if mode == .shutterPriority {
            if let automaticISO { try change(.automaticISO(automaticISO)) }
            if controller.capabilities.variableAperture, let automaticAperture { try change(.automaticAperture(automaticAperture)) }
        } else if mode == .aperturePriority, let automaticISO { try change(.automaticISO(automaticISO)) }
        if let aperture, controller.exposurePolicy.canAdjustAperture { try change(.aperture(MobileCameraExposure.clamp(aperture, to: controller.capabilities.apertureRange))) }
        if let shutter, controller.exposurePolicy.canAdjustShutter { try change(.shutter(MobileCameraExposure.clamp(shutter, to: controller.capabilities.shutterRange))) }
        if let iso, controller.exposurePolicy.canAdjustISO { try change(.iso(MobileCameraExposure.clamp(iso, to: controller.capabilities.isoRange))) }
        if controller.exposurePolicy.canAdjustExposureBias { try change(.exposureBias(0)) }
    }

    #if !FILMSIM_LEGACY_SHUTTER_CONTROL
    /// Real RAW captures, with original bytes confined to this experiment's
    /// CameraLibrary. No path here requests Photos or the ordinary library.
    private func runCaptureAudit(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        let c = controller.capabilities
        var plans: [MobileCameraExperimentAuditCase] = [
            .init(name: "AUTO-Bayer", mode: .auto),
            .init(name: "M-minISO-smallest-opening-1over8", mode: .manual, shutter: 0.125,
                  aperture: c.apertureRange.upperBound, iso: c.isoRange.lowerBound),
            .init(name: "S-autoISO-fixed-aperture-1over8", mode: .shutterPriority, shutter: 0.125,
                  aperture: c.apertureRange.upperBound, automaticISO: true, automaticAperture: false, captureDuringChange: true),
            .init(name: "S-fixedISO-fixed-aperture-1over8", mode: .shutterPriority, shutter: 0.125,
                  aperture: c.apertureRange.upperBound, iso: c.isoRange.lowerBound, automaticISO: false, automaticAperture: false)
        ]
        if c.variableAperture {
            plans += [
                .init(name: "M-user-continuous-rounded-1over8", mode: .manual, shutter: 0.13292489389021472,
                      aperture: MobileCameraExposure.clamp(3.9175003, to: c.apertureRange), iso: c.isoRange.lowerBound, captureDuringChange: true),
                .init(name: "M-minISO-largest-opening-1over8", mode: .manual, shutter: 0.125,
                      aperture: c.apertureRange.lowerBound, iso: c.isoRange.lowerBound),
                .init(name: "S-autoISO-auto-aperture-1over8", mode: .shutterPriority, shutter: 0.125,
                      automaticISO: true, automaticAperture: true, captureDuringChange: true),
                .init(name: "M-manualWB-short", mode: .manual, shutter: 1.0 / 125,
                      aperture: MobileCameraExposure.clamp(2.8, to: c.apertureRange),
                      iso: MobileCameraExposure.clamp(400, to: c.isoRange), manualWhiteBalance: true)
            ]
            if c.exposureSupport.shutterPriorityAutoApertureFixedISO {
                plans.append(.init(name: "S-fixedISO-auto-aperture-1over8", mode: .shutterPriority, shutter: 0.125,
                    iso: c.isoRange.lowerBound, automaticISO: false, automaticAperture: true))
            }
            if c.exposureSupport.aperturePriorityAutoISO {
                plans.append(.init(name: "A-autoISO-smallest-opening", mode: .aperturePriority,
                    aperture: c.apertureRange.upperBound, automaticISO: true))
            }
            if c.exposureSupport.aperturePriorityFixedISO {
                plans.append(.init(name: "A-fixedISO-smallest-opening", mode: .aperturePriority,
                    aperture: c.apertureRange.upperBound, iso: c.isoRange.lowerBound, automaticISO: false))
                plans.append(.init(name: "A-fixedISO-largest-opening", mode: .aperturePriority,
                    aperture: c.apertureRange.lowerBound, iso: c.isoRange.lowerBound, automaticISO: false))
            }
        }
        if c.rawFormats.contains(.appleProRAW) {
            plans.append(.init(name: "ProRAW-small-AUTO", mode: .auto, rawFormat: .appleProRAW))
            if (c.rawFormatDimensions[.appleProRAW]?.count ?? 0) > 1 {
                plans.append(.init(name: "ProRAW-largest-AUTO", mode: .auto, rawFormat: .appleProRAW, largest: true))
                plans.append(.init(name: "ProRAW-largest-M-minISO-1over8", mode: .manual, shutter: 0.125,
                    aperture: c.apertureRange.upperBound, iso: c.isoRange.lowerBound, rawFormat: .appleProRAW, largest: true))
            }
        }
        if checksFrameProbe {
            let names: Set<String> = ["AUTO-Bayer", "M-minISO-smallest-opening-1over8",
                "S-autoISO-fixed-aperture-1over8", "M-minISO-largest-opening-1over8",
                "A-autoISO-smallest-opening", "A-fixedISO-smallest-opening",
                "ProRAW-small-AUTO", "ProRAW-largest-M-minISO-1over8"]
            plans = plans.filter { names.contains($0.name) }
            if let manual = plans.first(where: { $0.name == "M-minISO-smallest-opening-1over8" }),
               let index = plans.firstIndex(where: { $0.name == manual.name }) {
                var repeated = manual; repeated.name = "M-unchanged-target-repeat-1over8"
                plans.insert(repeated, at: index + 1)
            }
            if let manual = plans.first(where: { $0.name == "ProRAW-largest-M-minISO-1over8" }) {
                var repeated = manual; repeated.name = "ProRAW-unchanged-M-target-repeat-1over8"
                plans.append(repeated)
                plans.append(.init(name: "ProRAW-small-AUTO-before-M12", mode: .auto, rawFormat: .appleProRAW))
                var small = manual; small.name = "ProRAW-small-M-minISO-1over8"; small.largest = false
                plans.append(small)
                small.name = "ProRAW-small-M-unchanged-repeat-1over8"
                plans.append(small)
            }
        }
        let isolatedRoot = directory.appendingPathComponent("CameraLibrary", isDirectory: true)
        for plan in plans {
            status = "\(lens.name) · 隔离实拍 · \(plan.name)"
            let startedAt = ProcessInfo.processInfo.systemUptime
            var applicationMilliseconds: Double?
            var snapshotBefore = await controller.exposureSnapshot()
            do {
                controller.rawFormat = plan.rawFormat
                let sizes = c.rawFormatDimensions[plan.rawFormat] ?? []
                guard let size = plan.largest ? sizes.first : sizes.last else { throw MobileCameraError.rawUnavailable }
                controller.selectedPhotoDimensionsID = size.id
                try configureAudit(mode: plan.mode, shutter: plan.shutter, aperture: plan.aperture, iso: plan.iso,
                    automaticISO: plan.automaticISO, automaticAperture: plan.automaticAperture)
                if plan.manualWhiteBalance {
                    guard controller.selectWhiteBalance(.manual) else { throw MobileCameraError.setupFailed }
                    controller.whiteBalanceTemperature = 4_500; controller.whiteBalanceTint = -7.5
                }
                if plan.captureDuringChange { controller.requestLiveSettings() }
                else {
                    await controller.applySettings()
                    if let error = controller.errorMessage { throw MobileCameraError.captureFailed(error) }
                }
                applicationMilliseconds = (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
                snapshotBefore = await controller.exposureSnapshot()
                let request = controller.makeCaptureRequest()
                let submittedVersion = controller.settingsSubmittedVersion
                let appliedVersion = controller.settingsAppliedVersion
                try validateAuditRequest(request.settings, plan: plan, size: size)
                let captureStartedAt = ProcessInfo.processInfo.systemUptime
                let captured = try await controller.capture(request: request, saveToPhotos: false)
                let captureMilliseconds = (ProcessInfo.processInfo.systemUptime - captureStartedAt) * 1_000
                let trace = await controller.captureTrace()
                var shot = try await Task.detached(priority: .utility) {
                    try MobileCameraExperimentShot.inspect(captured, test: plan.name)
                }.value
                shot.automaticExposureRetryCount = controller.captureRetryAttemptCount
                shot.captureAttemptIDs = controller.captureAttemptIDs
                shot.captureAttemptPaths = controller.captureAttemptFileURLs.map(\.path)
                shot.captureExposureMismatch = controller.lastCaptureExposureMismatch
                shot.captureWarning = controller.lastCaptureWarning
                shot.captureTrace = trace?.id == captured.id ? trace : nil
                if shot.captureTrace?.nativeSubmitUptime == nil || shot.captureTrace?.stagedUptime == nil || shot.captureTrace?.finalCallbackUptime == nil {
                    shot.passed = false; shot.error = "缺少本张原片的真实提交／持久化／最终回调证据"
                }
                shot.captureMilliseconds = captureMilliseconds
                shot.applyMilliseconds = applicationMilliseconds
                shot.frozenSettings = request.settings
                shot.frozenRequestedVersion = request.version
                shot.frozenSubmittedVersion = submittedVersion
                shot.frozenAppliedVersion = appliedVersion
                shot.unacknowledgedDraftAtFreeze = request.version > appliedVersion
                shot.snapshotBefore = snapshotBefore
                shot.snapshotAfter = await controller.exposureSnapshot()
                let photosBefore = try MobileLibrary.load(root: isolatedRoot)
                shot.unconfirmedAbsentFromLibrary = !photosBefore.contains { $0.id == captured.id }
                if shot.unconfirmedAbsentFromLibrary != true { shot.passed = false; shot.error = "未确认的测试原片提前入库" }
                if plan.mode != controller.mode || captured.metadata.mode != plan.mode.rawValue {
                    shot.passed = false; shot.error = "拍摄档位与被冻结的请求不符"
                }
                if !auditMetadataMatches(captured.metadata, settings: request.settings, lensID: lens.id, size: size) {
                    shot.passed = false; shot.error = "原片记录的镜头／格式／尺寸或固定请求参数与拍摄计划不符"
                }
                if plan.largest {
                    shot.requestedResolutionAchieved = Set([shot.nativeWidth ?? 0, shot.nativeHeight ?? 0]) == Set([size.width, size.height])
                    // Manual ProRAW ceilings remain platform requests. AUTO's
                    // high-resolution contract is checked independently.
                    if plan.mode == .auto && shot.requestedResolutionAchieved != true {
                        shot.passed = false; shot.error = "AUTO 高像素请求未返回所选原生尺寸"
                    }
                }
                if plan.name == "S-autoISO-fixed-aperture-1over8" {
                    await controller.stopAndWait()
                    let authorized = try await controller.confirmCapture(captured)
                    let photo = try MobileCaptureStore.commit(authorized, photos: photosBefore, root: isolatedRoot)
                    let repeated = try MobileCaptureStore.commit(authorized, photos: try MobileLibrary.load(root: isolatedRoot), root: isolatedRoot)
                    let library = try MobileLibrary.load(root: isolatedRoot)
                    let published = isolatedRoot.appendingPathComponent(photo.relativeSource)
                    let digest = try Self.auditDigest(published)
                    let same = repeated.id == photo.id && library.filter { $0.id == photo.id }.count == 1 && digest == shot.sha256
                    shot.storageFlow = "explicit-confirm-isolated-commit-retry"
                    shot.originalDigestPreserved = same; shot.path = published.path
                    if !same { shot.passed = false; shot.error = "确认或重试改变了原片／重复入库" }
                    await controller.start()
                } else if plan.name == "S-fixedISO-fixed-aperture-1over8" {
                    await controller.stopAndWait()
                    try await controller.discardCapture(captured)
                    let gone = !FileManager.default.fileExists(atPath: captured.fileURL.path)
                    let absent = !(try MobileLibrary.load(root: isolatedRoot)).contains { $0.id == captured.id }
                    shot.storageFlow = "durable-retake-discard-restart"
                    if !gone || !absent { shot.passed = false; shot.error = "重拍未完整丢弃未确认原片" }
                    await controller.start()
                } else { shot.storageFlow = "retained-awaiting-confirmation-in-isolated-directory" }
                report.captures.append(shot)
            } catch {
                var shot = MobileCameraExperimentShot(lensID: lens.id, test: plan.name, error: error.localizedDescription)
                shot.automaticExposureRetryCount = controller.captureRetryAttemptCount
                shot.captureAttemptIDs = controller.captureAttemptIDs
                shot.captureAttemptPaths = controller.captureAttemptFileURLs.map(\.path)
                shot.captureExposureMismatch = controller.lastCaptureExposureMismatch
                shot.captureWarning = controller.lastCaptureWarning
                shot.applyMilliseconds = applicationMilliseconds
                shot.snapshotBefore = snapshotBefore
                shot.snapshotAfter = await controller.exposureSnapshot()
                let trace = await controller.captureTrace()
                shot.captureTrace = (trace?.entryUptime ?? 0) >= startedAt ? trace : nil
                report.captures.append(shot)
                if controller.state != .running { await controller.start() }
            }
            try await write(report)
        }
    }

    /// Four accepted photos and three unchanged manual restarts. The immediate
    /// post-start observation must precede any next-shot preparation or wait.
    /// This diagnoses native readiness, not PreviewLayer pixel brightness.
    private func runManualRetakeCheck(report: inout MobileCameraExperimentReport) async throws {
        guard let option = controller.zoomOptions.first(where: {
            abs($0.displayFactor - 1) < 0.001 && $0.nativeZoomFactor == 1 && $0.framingZoomFactor == 1
        }) else { throw MobileCameraError.rawUnavailable }
        await controller.selectZoom(option.id)
        let c = controller.capabilities
        guard controller.currentDevice?.deviceType == .builtInWideAngleCamera,
              controller.selectedLensID == option.lensID, c.rawFormats.contains(.bayer),
              c.apertureRange.contains(4), c.isoRange.contains(55), c.shutterRange.contains(0.125),
              let size = c.rawFormatDimensions[.bayer]?.last else {
            throw MobileCameraError.unsupportedMode("M 重拍专项要求主摄 1× 支持精确 f/4、1/8 秒、ISO 55 及标准 RAW，未替换目标参数。")
        }
        let lens = MobileCameraLens(id: option.lensID, name: "主摄 1×")
        report.lenses.append(.init(id: lens.id, name: lens.name, capabilities: c, zoomOptions: controller.zoomOptions))
        controller.rawFormat = .bayer
        controller.selectedPhotoDimensionsID = size.id
        try configureAudit(mode: .manual, shutter: 0.125, aperture: 4, iso: 55,
                           automaticISO: false, automaticAperture: false)
        await controller.applySettings()
        if let error = controller.errorMessage { throw MobileCameraError.captureFailed(error) }
        let plan = MobileCameraExperimentAuditCase(name: "M-retake-f4-1over8-ISO55", mode: .manual,
            shutter: 0.125, aperture: 4, iso: 55, automaticISO: false, automaticAperture: false)
        let originalRequest = controller.makeCaptureRequest()
        try validateAuditRequest(originalRequest.settings, plan: plan, size: size)
        let isolatedRoot = directory.appendingPathComponent("CameraLibrary", isDirectory: true)
        try await write(report)
        for index in 0..<4 {
            status = "主摄 1× · M f/4 · 1/8 秒 · ISO 55 · 第 \(index + 1)/4 张"
            let before = await controller.exposureSnapshot()
            // stop/start invalidates the request generation. Freeze a fresh
            // token without mutating or reapplying any requested setting.
            let request = controller.makeCaptureRequest()
            guard request.settings == originalRequest.settings else {
                throw MobileCameraError.captureFailed("M 重拍恢复改变了原始冻结请求，已停止专项。")
            }
            try validateAuditRequest(request.settings, plan: plan, size: size)
            let began = ProcessInfo.processInfo.systemUptime
            let captured: MobileStagedCapture
            do { captured = try await controller.capture(request: request, saveToPhotos: false) }
            catch {
                var failed = MobileCameraExperimentShot(lensID: lens.id, test: "M-retake-shot-\(index + 1)", error: error.localizedDescription)
                failed.snapshotBefore = before
                failed.captureAttemptIDs = controller.captureAttemptIDs
                failed.captureAttemptPaths = controller.captureAttemptFileURLs.map(\.path)
                failed.automaticExposureRetryCount = controller.captureRetryAttemptCount
                failed.captureExposureMismatch = controller.lastCaptureExposureMismatch
                report.captures.append(failed)
                try await write(report)
                throw error
            }
            let captureMilliseconds = (ProcessInfo.processInfo.systemUptime - began) * 1_000
            await controller.stopAndWait()
            let stoppedAt = ProcessInfo.processInfo.systemUptime
            let trace = await controller.captureTrace()
            var shot = try await Task.detached(priority: .utility) {
                try MobileCameraExperimentShot.inspect(captured, test: "M-retake-shot-\(index + 1)")
            }.value
            shot.captureMilliseconds = captureMilliseconds
            shot.snapshotBefore = before
            shot.frozenSettings = request.settings
            shot.frozenRequestedVersion = request.version
            shot.captureAttemptIDs = controller.captureAttemptIDs
            shot.captureAttemptPaths = controller.captureAttemptFileURLs.map(\.path)
            shot.automaticExposureRetryCount = controller.captureRetryAttemptCount
            shot.captureExposureMismatch = controller.lastCaptureExposureMismatch
            shot.captureWarning = controller.lastCaptureWarning
            shot.captureTrace = trace?.id == captured.id ? trace : nil
            let library = try MobileLibrary.load(root: isolatedRoot)
            shot.unconfirmedAbsentFromLibrary = !library.contains { $0.id == captured.id }
            let traceComplete = shot.captureTrace?.nativeSubmitUptime != nil && shot.captureTrace?.stagedUptime != nil &&
                shot.captureTrace?.finalCallbackUptime != nil
            if !traceComplete || captured.reviewDisposition != .awaitingConfirmation || !library.isEmpty ||
                !auditMetadataMatches(captured.metadata, settings: request.settings, lensID: lens.id, size: size) ||
                Set([shot.nativeWidth ?? 0, shot.nativeHeight ?? 0]) != Set([size.width, size.height]) {
                shot.passed = false
                shot.error = "M 重拍原片的请求、尺寸、回调或未确认隔离状态不符"
            }
            shot.storageFlow = index < 3 ? "manual-retake-unconfirmed-discard-before-restart" : "manual-retake-final-awaiting-confirmation"
            report.captures.append(shot)
            if index > 0 {
                report.manualRetakes[index - 1].followingCaptureID = captured.id
                report.manualRetakes[index - 1].followingCapturePassed = shot.passed
                report.manualRetakes[index - 1].passed = report.manualRetakes[index - 1].passed && shot.passed
            }
            try await write(report)
            guard index < 3 else { break }
            try await controller.discardCapture(captured)
            let discardedAt = ProcessInfo.processInfo.systemUptime
            let removed = !FileManager.default.fileExists(atPath: captured.fileURL.path)
            let libraryCount = try MobileLibrary.load(root: isolatedRoot).count
            let startCalledAt = ProcessInfo.processInfo.systemUptime
            await controller.start()
            let startReturnedAt = ProcessInfo.processInfo.systemUptime
            let state = controller.state
            let mode = controller.mode
            let unchanged = mode == .manual && controller.shutterSeconds == 0.125 && controller.iso == 55 &&
                controller.aperture == 4 && controller.rawFormat == .bayer && controller.selectedPhotoDimensionsID == size.id &&
                controller.flash == .off && controller.whiteBalanceAuto && controller.selectedLensID == lens.id &&
                controller.selectedZoomID == option.id
            let snapshotRequestedAt = ProcessInfo.processInfo.systemUptime
            let snapshot = await controller.exposureSnapshot()
            let snapshotReturnedAt = ProcessInfo.processInfo.systemUptime
            let ready = state == .running && mode == .manual && snapshot.mode == .manual &&
                snapshot.fixedParametersMatch && !snapshot.pendingSetter && !snapshot.settingsFramePending &&
                unchanged && removed && libraryCount == 0
            report.manualRetakes.append(.init(lensID: lens.id, cycle: index + 1, discardedCaptureID: captured.id,
                expectedSettings: originalRequest.settings, stopCompletedUptime: stoppedAt, discardCompletedUptime: discardedAt,
                startCalledUptime: startCalledAt, startReturnedUptime: startReturnedAt,
                startMilliseconds: (startReturnedAt - startCalledAt) * 1_000,
                stateAfterStart: state.rawValue, modeAfterStart: mode.rawValue,
                snapshotRequestedUptime: snapshotRequestedAt, snapshotReturnedUptime: snapshotReturnedAt,
                snapshotAfterRestart: snapshot, requestedSettingsUnchanged: unchanged,
                discardedOriginalRemoved: removed, isolatedLibraryCount: libraryCount, passed: ready,
                error: ready ? nil : "start 返回时 M 参数尚未就绪或重拍隔离状态不符"))
            try await write(report)
        }
    }

    /// Independently compare the test plan with the exact button-time request;
    /// internally consistent metadata must not hide a rewritten fixed target.
    private func validateAuditRequest(_ settings: MobileCameraSettings, plan: MobileCameraExperimentAuditCase,
                                      size: MobileCameraPhotoDimensions) throws {
        let c = controller.capabilities
        let fixedShutter = plan.mode == .manual || plan.mode == .shutterPriority
        let fixedISO = plan.mode == .manual || (plan.mode != .auto && plan.automaticISO == false)
        let fixedAperture = plan.mode == .manual || plan.mode == .aperturePriority ||
            (plan.mode == .shutterPriority && (plan.automaticAperture == false || !c.variableAperture))
        guard settings.mode == plan.mode, settings.rawFormat == plan.rawFormat, settings.photoDimensionsID == size.id,
              settings.flash == .off, settings.whiteBalanceAuto == !plan.manualWhiteBalance else {
            throw MobileCameraError.captureFailed("冻结请求的档位／格式／尺寸／白平衡与诊断计划不符")
        }
        if let shutter = plan.shutter, fixedShutter,
           settings.shutterSeconds != MobileCameraExposure.clamp(shutter, to: c.shutterRange) {
            throw MobileCameraError.captureFailed("冻结请求改变了计划固定的快门")
        }
        if let iso = plan.iso, fixedISO, settings.iso != MobileCameraExposure.clamp(iso, to: c.isoRange) {
            throw MobileCameraError.captureFailed("冻结请求改变了计划固定的 ISO")
        }
        if let aperture = plan.aperture, fixedAperture,
           settings.aperture != MobileCameraExposure.clamp(aperture, to: c.apertureRange) {
            throw MobileCameraError.captureFailed("冻结请求改变了计划固定的光圈")
        }
        if !c.variableAperture, settings.aperture != c.apertureRange.lowerBound {
            throw MobileCameraError.captureFailed("固定光圈镜头的冻结请求不符")
        }
        if plan.mode == .shutterPriority || plan.mode == .aperturePriority {
            if let automaticISO = plan.automaticISO, settings.automaticISO != automaticISO {
                throw MobileCameraError.captureFailed("冻结请求改变了 ISO 自动／固定选项")
            }
        }
        if plan.mode == .shutterPriority, let automaticAperture = plan.automaticAperture,
           settings.automaticAperture != (automaticAperture && c.variableAperture) {
            throw MobileCameraError.captureFailed("冻结请求改变了光圈自动／固定选项")
        }
        if plan.manualWhiteBalance,
           settings.whiteBalanceSelection != .manual || settings.whiteBalanceTemperature != 4_500 || settings.whiteBalanceTint != -7.5 {
            throw MobileCameraError.captureFailed("冻结请求改变了计划手动白平衡")
        }
    }

    private func auditMetadataMatches(_ metadata: MobileCaptureMetadata, settings: MobileCameraSettings,
                                      lensID: String, size: MobileCameraPhotoDimensions) -> Bool {
        let expectedShutter: Double? = settings.mode == .manual || settings.mode == .shutterPriority ? settings.shutterSeconds : nil
        let expectedISO: Float? = settings.mode == .manual || (settings.mode != .auto && !settings.automaticISO) ? settings.iso : nil
        let expectedAperture: Float? = settings.mode == .manual || settings.mode == .aperturePriority ||
            (settings.mode == .shutterPriority && !settings.automaticAperture) ? settings.aperture : nil
        return metadata.lensID == lensID && metadata.rawFormat == settings.rawFormat.rawValue &&
            metadata.requestedPixelWidth == size.width && metadata.requestedPixelHeight == size.height &&
            metadata.requestedShutterSeconds == expectedShutter && metadata.requestedISO == expectedISO &&
            metadata.requestedAperture == expectedAperture && metadata.flashMode == MobileCameraFlash.off.rawValue &&
            metadata.whiteBalanceTemperature == (settings.whiteBalanceAuto ? nil : settings.whiteBalanceTemperature) &&
            metadata.whiteBalanceTint == (settings.whiteBalanceAuto ? nil : settings.whiteBalanceTint)
    }

    nonisolated private static func auditDigest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let part = try handle.read(upToCount: 1_048_576), !part.isEmpty { digest.update(data: part) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    #endif

    /// Uses the production pre-shutter barrier without submitting a photo.
    /// Reads frame-duration configuration, not measured video frames per second.
    private func runResponseChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        controller.flash = .off
        controller.mode = .manual
        controller.whiteBalanceAuto = true
        controller.aperture = MobileCameraExposure.apertureCapabilityProbe(readback: controller.actualAperture,
            range: controller.capabilities.apertureRange)
        controller.iso = MobileCameraExposure.clamp(100, to: controller.capabilities.isoRange)
        let short = MobileCameraExposure.clamp(1.0 / 250, to: controller.capabilities.shutterRange)
        let long = MobileCameraExposure.clamp(0.1, to: controller.capabilities.shutterRange)

        func record(_ name: String, mode expectedMode: MobileCameraMode, automaticISO expectedISO: Bool,
                    automaticAperture expectedAperture: Bool = false, checkingFrameRestore: Bool = false,
                    compareFrameMaximum: Double? = nil, expandedFrameMaximum: Double? = nil) async throws -> MobileCameraExposureSnapshot? {
            status = "\(lens.name) · \(name) · 不拍摄"
            let start = ProcessInfo.processInfo.systemUptime
            let expectedBias = controller.exposureBias
            var samples: [MobileCameraExposureSnapshot] = [await controller.exposureSnapshot()]
            do {
                await controller.applySettings()
                if let error = controller.errorMessage { throw MobileCameraError.captureFailed(error) }
                samples.append(await controller.exposureSnapshot())
                let settled = try await controller.prepareExposureForCapture()
                samples.append(settled)
                let platformOwnsFrameRate = settled.autoVideoFrameRateEnabled == true
                var frameRecovered = true
                var frameOutcome: String?
                if checkingFrameRestore {
                    if platformOwnsFrameRate { frameOutcome = "system-auto-FPS-owned-skip" }
                    else if let maximum = compareFrameMaximum, let expanded = expandedFrameMaximum {
                        if expanded > maximum + 0.002 {
                            frameRecovered = settled.activeVideoMaxFrameDuration.map { $0 <= maximum + 0.002 } ?? false
                            frameOutcome = frameRecovered ? "configuration-restored" : "not-restored"
                        } else { frameOutcome = "long-exposure-did-not-extend-frame-duration-skip" }
                    } else { frameRecovered = false; frameOutcome = "missing-baseline-or-long-exposure" }
                }
                let ownershipMatches = controller.mode == expectedMode && settled.mode == expectedMode &&
                    controller.exposurePolicy.automaticISO == expectedISO &&
                    controller.exposurePolicy.automaticAperture == expectedAperture &&
                    (expectedISO || settled.nativeAutomaticISO != true) &&
                    settled.exposureBias.map { abs($0 - expectedBias) < 0.05 } == true
                let error = !ownershipMatches ? "实际曝光档位、自动自由度或 EV 与用例请求不符" :
                    (frameRecovered ? nil : "缩短快门后帧时长未恢复或缺少前置读数")
                let passed = settled.isStable && settled.fixedParametersMatch && frameRecovered && ownershipMatches
                report.exposureResponses.append(.init(lensID: lens.id, test: name,
                    requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
                    requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
                    elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1_000,
                    samples: samples, passed: passed,
                    error: error, frameDurationOutcome: frameOutcome))
                try await write(report)
                return passed ? settled : nil
            } catch {
                samples.append(await controller.exposureSnapshot())
                report.exposureResponses.append(.init(lensID: lens.id, test: name,
                    requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
                    requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
                    elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1_000,
                    samples: samples, passed: false, error: error.localizedDescription))
                try await write(report)
                return nil
            }
        }

        controller.shutterSeconds = short
        let baseline = try await record("M-short-baseline", mode: .manual, automaticISO: false)
        controller.shutterSeconds = long
        let expanded = try await record("M-long", mode: .manual, automaticISO: false)
        controller.shutterSeconds = short
        _ = try await record("M-short-restored", mode: .manual, automaticISO: false, checkingFrameRestore: true,
                             compareFrameMaximum: baseline?.activeVideoMaxFrameDuration,
                             expandedFrameMaximum: expanded?.activeVideoMaxFrameDuration)

        // Exercise native auto independently from fixed-parameter readiness.
        controller.mode = .auto
        _ = try await record("AUTO-stability", mode: .auto, automaticISO: true,
                             automaticAperture: controller.capabilities.variableAperture)

        if controller.disabledReason(for: .aperturePriority) == nil && controller.capabilities.exposureSupport.aperturePriorityFixedISO {
            controller.mode = .aperturePriority
            controller.automaticISO = false
            controller.iso = MobileCameraExposure.clamp(max(100, controller.actualISO), to: controller.capabilities.isoRange)
            controller.exposureBias = 0
            _ = try await record("A-fixedISO-stability", mode: .aperturePriority, automaticISO: false)
            controller.exposureBias = MobileCameraExposure.clamp(1, to: controller.capabilities.exposureBiasRange)
            _ = try await record("A-fixedISO-EV-step", mode: .aperturePriority, automaticISO: false)
        }
        controller.mode = .shutterPriority
        controller.automaticISO = true
        controller.automaticAperture = false
        controller.shutterSeconds = short
        controller.exposureBias = 0
        if controller.exposurePolicy.validationError == nil {
            _ = try await record("S-autoISO-stability", mode: .shutterPriority, automaticISO: true)
        }

        // Stop must release the same pre-submit wait used by capture. This
        // diagnostic never calls capture(), even if cancellation is broken.
        controller.mode = .manual
        controller.shutterSeconds = long
        await controller.applySettings()
        if let error = controller.errorMessage { throw MobileCameraError.captureFailed(error) }
        try await controller.waitForCaptureConfiguration()
        status = "\(lens.name) · 停止时取消曝光检查 · 不拍摄"
        let cancellationStart = ProcessInfo.processInfo.systemUptime
        let waiting = Task { () -> String in
            do { _ = try await controller.prepareExposureForCapture(); return "completed" }
            catch is CancellationError { return "cancelled" }
            catch { return "failed: \(error.localizedDescription)" }
        }
        var entered = false
        for _ in 0..<200 {
            if controller.isWaitingForExposureStability { entered = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let pending = await controller.exposureSnapshot()
        await controller.stopAndWait()
        let outcome = await waiting.value
        let cancelled = entered && outcome == "cancelled"
        let stopped = await controller.exposureSnapshot()
        report.exposureResponses.append(.init(lensID: lens.id, test: "preflight-stop-cancelled",
            requestedShutter: controller.shutterSeconds, requestedISO: controller.iso,
            requestedAperture: controller.aperture, requestedBias: controller.exposureBias,
            elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - cancellationStart) * 1_000,
            samples: [pending, stopped], passed: cancelled && controller.state == .idle && !stopped.pendingSetter,
            error: cancelled ? nil : "曝光门未进入或停止结果不是取消：\(outcome)", preflightStageEntered: entered))
        try await write(report)
        await controller.start()
        _ = try await record("restart-stability", mode: .manual, automaticISO: false)
    }

    /// Interleaved, same-binary execution-path comparison. Explicit equal12MP
    /// requests are separated from larger-size transitions; no capture call.
    private func runFormatBenchmark(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        guard let common = controller.capabilities.rawFormatDimensions[.bayer]?.first(where: { candidate in
            controller.capabilities.rawFormatDimensions[.appleProRAW]?.contains(candidate) == true
        }), let one = controller.zoomOptions.first(where: { abs($0.displayFactor-1) < 0.001 }) else { return }
        await controller.selectZoom(one.id)
        try await controller.waitForCaptureConfiguration()
        var transitions: [(String, MobileCameraRAWFormat, String, MobileCameraRAWFormat, String)] = [
            ("equal-size-bayer-to-pro", .bayer, common.id, .appleProRAW, common.id),
            ("equal-size-pro-to-bayer", .appleProRAW, common.id, .bayer, common.id)
        ]
        if let large = controller.capabilities.rawFormatDimensions[.appleProRAW]?.first, large.pixelCount > common.pixelCount {
            transitions += [("pro-small-to-largest", .appleProRAW, common.id, .appleProRAW, large.id),
                            ("pro-largest-to-small", .appleProRAW, large.id, .appleProRAW, common.id)]
        }
        for manual in [false, true] {
            await controller.selectRAWFormat(.bayer)
            await controller.selectPhotoDimensions(common.id)
            _ = controller.mutateExposure(.mode(manual ? .manual : .auto))
            if manual {
                _ = controller.mutateExposure(.shutter(1.0 / 125))
                _ = controller.mutateExposure(.iso(MobileCameraExposure.clamp(400, to: controller.capabilities.isoRange)))
            }
            controller.whiteBalanceAuto = !manual
            if manual { controller.whiteBalanceTemperature = 4_000; controller.whiteBalanceTint = 10 }
            await controller.applySettings()
            try await controller.waitForCaptureConfiguration()
            for round in 0..<2 {
                for (name, sourceFormat, sourceSize, targetFormat, targetSize) in transitions {
                    for legacy in (round == 0 ? [true, false] : [false, true]) {
                        status = "\(lens.name) · \(name) · \(legacy ? "旧路径" : "优化路径") · 不拍摄"
                        var metrics: MobileCameraSettingsApplicationMetrics?
                        var error: String?
                        do {
                            await controller.selectRAWFormat(sourceFormat)
                            await controller.selectPhotoDimensions(sourceSize)
                            try await controller.waitForCaptureConfiguration()
                            metrics = try await controller.benchmarkCaptureConfiguration(format: targetFormat, dimensionsID: targetSize, legacyReplay: legacy)
                        } catch let failure { error = failure.localizedDescription }
                        var row = MobileCameraExperimentFormatSwitch(lensID: lens.id, group: manual ? "M-manualWB" : "AUTO-AWB", test: name,
                            round: round, path: legacy ? "same-binary-legacy-replay" : "optimized", sourceFormat: sourceFormat.rawValue,
                            sourceDimensionsID: sourceSize, targetFormat: targetFormat.rawValue, targetDimensionsID: targetSize,
                            displayZoomFactor: controller.displayZoomFactor, thermalState: ProcessInfo.processInfo.thermalState.rawValue,
                            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, metrics: metrics, error: error)
                        row.passed = row.validationPassed
                        report.formatSwitches.append(row)
                        try await write(report)
                    }
                }
            }
        }
    }

    /// No capture call exists in this path. It exercises the real setters and
    /// meter while reading device values, so native unsupported priority tuples
    /// cannot be mistaken for functioning fixed-ISO controls in a Simulator.
    private func runControlChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        let modes: [MobileCameraMode] = controller.capabilities.variableAperture
            ? [.aperturePriority, .shutterPriority] : [.shutterPriority]
        for mode in modes {
            guard controller.disabledReason(for: mode) == nil else { continue }
            let name = mode == .aperturePriority ? "A-fixedISO" : "S-fixedISO"
            status = "\(lens.name) · \(name) · 不拍摄"
            var error: String?
            let changes: [MobileCameraExposureMutation] = [.mode(mode), .automaticISO(false),
                .iso(MobileCameraExposure.clamp(400, to: controller.capabilities.isoRange))]
            for change in changes where error == nil {
                if !controller.mutateExposure(change) { error = controller.errorMessage }
            }
            if error == nil, mode == .aperturePriority {
                if !controller.mutateExposure(.aperture(MobileCameraExposure.clamp(2.8, to: controller.capabilities.apertureRange))) {
                    error = controller.errorMessage
                }
            }
            if error == nil, mode == .shutterPriority {
                if !controller.mutateExposure(.shutter(MobileCameraExposure.clamp(1.0 / 125, to: controller.capabilities.shutterRange))) {
                    error = controller.errorMessage
                }
            }
            if error == nil, controller.exposurePolicy.canAdjustExposureBias {
                if !controller.mutateExposure(.exposureBias(0)) { error = controller.errorMessage }
            }
            if error == nil { await controller.applySettings(); error = controller.errorMessage }
            try await Task.sleep(for: .milliseconds(1800))
            report.controls.append(controlReadback(lensID: lens.id, test: name, error: error))
            try await write(report)
            if error == nil, controller.exposurePolicy.canAdjustExposureBias {
                _ = controller.mutateExposure(.exposureBias(1))
                await controller.applySettings()
                try await Task.sleep(for: .milliseconds(1800))
                report.controls.append(controlReadback(lensID: lens.id, test: name + "-EV+1", error: controller.errorMessage))
                try await write(report)
            }
        }
        _ = controller.mutateExposure(.mode(.auto))
        _ = controller.selectWhiteBalance(.auto)
        await controller.applySettings()
    }

    private func controlReadback(lensID: String, test: String, error: String?) -> MobileCameraExperimentControl {
        let policy = controller.exposurePolicy
        let isoMatches = controller.iso > 0 && controller.actualISO > 0 &&
            abs(log2(Double(controller.actualISO / controller.iso))) < 0.06
        let shutterMatches = policy.automaticShutter || (controller.shutterSeconds > 0 && controller.actualShutterSeconds > 0 &&
            abs(log2(controller.actualShutterSeconds / controller.shutterSeconds)) < 0.06)
        let apertureMatches = policy.automaticAperture || abs(controller.actualAperture - controller.aperture) < 0.04
        return .init(lensID: lensID, test: test, mode: controller.mode.rawValue,
            automaticISO: controller.automaticISO, automaticShutter: policy.automaticShutter,
            automaticAperture: policy.automaticAperture, requestedISO: controller.iso, actualISO: controller.actualISO,
            requestedShutter: controller.shutterSeconds, actualShutter: controller.actualShutterSeconds,
            requestedAperture: controller.aperture, actualAperture: controller.actualAperture,
            exposureBias: controller.exposureBias, actualBias: controller.actualExposureBias,
            meteringOffset: controller.actualMeteringOffset,
            passed: error == nil && !controller.automaticISO && isoMatches && shutterMatches && apertureMatches,
            error: error)
    }

    private func runRestartChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        for cycle in 1...3 {
            status = "\(lens.name) · 相机停止/恢复 \(cycle)/3 · 不拍摄"
            await controller.stopAndWait()
            await controller.start()
            try await Task.sleep(for: .milliseconds(600))
            report.restarts.append(.init(lensID: lens.id, cycle: cycle, state: controller.state.rawValue,
                whiteBalanceReadbackAvailable: controller.actualWhiteBalanceTemperature != nil && controller.actualWhiteBalanceTint != nil,
                passed: controller.state == .running && controller.selectedLensID == lens.id && controller.errorMessage == nil,
                error: controller.errorMessage))
            try await write(report)
        }
    }

    private func runResolutionChecks(lens: MobileCameraLens, report: inout MobileCameraExperimentReport) async throws {
        let capabilities = controller.capabilities
        for format in capabilities.rawFormats {
            for dimensions in capabilities.rawFormatDimensions[format] ?? [] {
                let name = "\(format.rawValue)-\(dimensions.id)"
                controller.rawFormat = format
                controller.selectedPhotoDimensionsID = dimensions.id
                controller.mode = .auto; controller.whiteBalanceAuto = true
                controller.flash = .off; controller.exposureBias = 0
                controller.automaticISO = true; controller.automaticAperture = true
                await controller.applySettings()
                try await recordResolutionShot(lens: lens, name: name, expected: dimensions,
                                               requiresFullSize: format == .appleProRAW && dimensions.megapixels > 40,
                                               report: &report)
            }
        }
        guard capabilities.variableAperture else { return }
        for (index, aperture) in [Float(2.13), Float(3.37)].enumerated() {
            controller.rawFormat = .bayer
            controller.selectedPhotoDimensionsID = capabilities.rawFormatDimensions[.bayer]?.first?.id ?? ""
            controller.mode = index == 0 && capabilities.nativeAperturePriority ? .aperturePriority : .manual
            controller.automaticISO = controller.mode == .aperturePriority
            controller.aperture = MobileCameraExposure.clamp(aperture, to: capabilities.apertureRange)
            controller.iso = MobileCameraExposure.clamp(400, to: capabilities.isoRange)
            controller.shutterSeconds = 1.0/125
            controller.whiteBalanceAuto = index == 0
            controller.whiteBalanceTemperature = 4500; controller.whiteBalanceTint = 0
            await controller.applySettings()
            try await recordResolutionShot(lens: lens, name: "continuous-aperture-\(aperture)",
                                           expected: nil, requiresFullSize: false, report: &report)
        }
    }

    private func recordResolutionShot(lens: MobileCameraLens, name: String,
                                      expected: MobileCameraPhotoDimensions?, requiresFullSize: Bool,
                                      report: inout MobileCameraExperimentReport) async throws {
        status = "\(lens.name) · \(name)"
        if let error = controller.errorMessage {
            report.captures.append(.init(lensID: lens.id, test: name, error: error))
        } else {
            try await Task.sleep(for: .milliseconds(1200))
            do {
                let capture = try await controller.capture(saveToPhotos: false)
                var shot = try await Task.detached(priority: .utility) {
                    try MobileCameraExperimentShot.inspect(capture, test: name)
                }.value
                if let expected, requiresFullSize,
                   Set([shot.nativeWidth ?? 0, shot.nativeHeight ?? 0]) != Set([expected.width, expected.height]) {
                    shot.passed = false
                    shot.error = "原生 RAW 尺寸与所选高像素尺寸不同，已保留真实原片。"
                }
                if name.hasPrefix("continuous-aperture"),
                   let requested = capture.metadata.requestedAperture,
                   let actual = capture.metadata.actualAperture, abs(requested-actual) > 0.035 {
                    shot.passed = false; shot.error = "连续光圈实际值未匹配请求值。"
                }
                report.captures.append(shot)
            } catch {
                report.captures.append(.init(lensID: lens.id, test: name, error: error.localizedDescription))
            }
        }
        try await write(report)
    }
}

private struct MobileCameraExperimentReport: Codable, Sendable {
    var version = 1
    var startedAt = Date()
    var status = "running"
    var message: String?
    var lenses: [MobileCameraExperimentLens] = []
    var captures: [MobileCameraExperimentShot] = []
    var controls: [MobileCameraExperimentControl] = []
    var restarts: [MobileCameraExperimentRestart] = []
    var formatSwitches: [MobileCameraExperimentFormatSwitch] = []
    var exposureResponses: [MobileCameraExperimentExposureResponse] = []
    var manualRetakes: [MobileCameraExperimentManualRetake] = []
}

private struct MobileCameraExperimentManualRetake: Codable, Sendable {
    let lensID: String
    let cycle: Int
    let discardedCaptureID: UUID
    let expectedSettings: MobileCameraSettings
    let stopCompletedUptime: Double
    let discardCompletedUptime: Double
    let startCalledUptime: Double
    let startReturnedUptime: Double
    let startMilliseconds: Double
    let stateAfterStart: String
    let modeAfterStart: String
    let snapshotRequestedUptime: Double
    let snapshotReturnedUptime: Double
    let snapshotAfterRestart: MobileCameraExposureSnapshot
    let requestedSettingsUnchanged: Bool
    let discardedOriginalRemoved: Bool
    let isolatedLibraryCount: Int
    var passed: Bool
    let error: String?
    var followingCaptureID: UUID?
    var followingCapturePassed: Bool?
}

private struct MobileCameraExperimentExposureResponse: Codable, Sendable {
    let lensID: String
    let test: String
    let requestedShutter: Double
    let requestedISO: Float
    let requestedAperture: Float
    let requestedBias: Float
    let elapsedMilliseconds: Double
    let samples: [MobileCameraExposureSnapshot]
    let passed: Bool
    let error: String?
    var frameDurationOutcome: String? = nil
    var preflightStageEntered: Bool? = nil
    var applyMilliseconds: Double? = nil
    var gateMilliseconds: Double? = nil
    var thermalState = ProcessInfo.processInfo.thermalState.rawValue
    var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
}

private struct MobileCameraExperimentFormatSwitch: Codable, Sendable {
    let lensID: String
    let group: String
    let test: String
    let round: Int
    let path: String
    let sourceFormat: String
    let sourceDimensionsID: String
    let targetFormat: String
    let targetDimensionsID: String
    let displayZoomFactor: Double
    let thermalState: Int
    let lowPowerMode: Bool
    let metrics: MobileCameraSettingsApplicationMetrics?
    let error: String?
    var passed = false
    var validationPassed: Bool {
        error == nil && metrics?.rawFormat == targetFormat && metrics?.dimensionsID == targetDimensionsID &&
            metrics?.readyMilliseconds != nil && (metrics?.preparedSettingsCount ?? 99) <= 1 && abs(displayZoomFactor-1) < 0.001
    }
}

private struct MobileCameraExperimentRestart: Codable, Sendable {
    let lensID: String
    let cycle: Int
    let state: String
    let whiteBalanceReadbackAvailable: Bool
    let passed: Bool
    let error: String?
}

private struct MobileCameraExperimentControl: Codable, Sendable {
    let lensID: String
    let test: String
    let mode: String
    let automaticISO: Bool
    let automaticShutter: Bool
    let automaticAperture: Bool
    let requestedISO: Float
    let actualISO: Float
    let requestedShutter: Double
    let actualShutter: Double
    let requestedAperture: Float
    let actualAperture: Float
    let exposureBias: Float
    let actualBias: Float
    let meteringOffset: Float
    let passed: Bool
    let error: String?
}

private struct MobileCameraExperimentLens: Codable, Sendable {
    var id: String
    var name: String
    var bayerPixelFormats: [UInt32] = []
    var rawFileTypes: [String] = []
    var supportsRAW = false
    var supportsManualExposure = false
    var variableAperture = false
    var apertureStops: [Float] = []
    var apertureRange: [Float] = []
    var rawFormats: [String] = []
    var rawDimensions: [String: [MobileCameraPhotoDimensions]] = [:]
    var shutterRange: [Double] = []
    var isoRange: [Float] = []
    var supportsManualWhiteBalance = false
    var flashModes: [String] = []
    var flashAvailable = false
    var nativeShutterPriority = false
    var nativeAperturePriority = false
    var zoomOptions: [[String: String]] = []
    var exposureSupport: [String: Bool] = [:]
    var error: String?

    init(id: String, name: String, capabilities: MobileCameraCapabilities? = nil,
         zoomOptions: [MobileCameraZoomOption] = [], error: String? = nil) {
        self.id = id; self.name = name; self.error = error
        self.zoomOptions = zoomOptions.map { ["id": $0.id, "displayFactor": String($0.displayFactor),
            "lensID": $0.lensID, "nativeZoomFactor": String($0.nativeZoomFactor), "framingZoomFactor": String($0.framingZoomFactor)] }
        if let c = capabilities {
            bayerPixelFormats = c.rawPixelFormats; rawFileTypes = c.rawFileTypes; supportsRAW = c.supportsRAW
            supportsManualExposure = c.supportsCustomExposure; variableAperture = c.variableAperture
            apertureStops = c.apertureStops; shutterRange = [c.shutterRange.lowerBound, c.shutterRange.upperBound]
            apertureRange = [c.apertureRange.lowerBound, c.apertureRange.upperBound]
            rawFormats = c.rawFormats.map(\.rawValue)
            rawDimensions = Dictionary(uniqueKeysWithValues: c.rawFormatDimensions.map { ($0.key.rawValue, $0.value) })
            isoRange = [c.isoRange.lowerBound, c.isoRange.upperBound]; supportsManualWhiteBalance = c.manualWhiteBalance
            flashModes = c.supportedFlashModes.map(\.rawValue); flashAvailable = c.flashAvailable
            nativeShutterPriority = c.nativeShutterPriority; nativeAperturePriority = c.nativeAperturePriority
            let support = c.exposureSupport
            exposureSupport = ["A-autoISO": support.aperturePriorityAutoISO, "A-fixedISO": support.aperturePriorityFixedISO,
                "S-autoAperture-autoISO": support.shutterPriorityAutoApertureAutoISO,
                "S-fixedAperture-autoISO": support.shutterPriorityFixedApertureAutoISO,
                "S-autoAperture-fixedISO": support.shutterPriorityAutoApertureFixedISO, "M": support.manual,
                "A-fixedISO-native": support.aperturePriorityFixedISONative,
                "A-fixedISO-meteredShutter": support.aperturePriorityMeteredShutter,
                "S-autoAperture-fixedISO-native": support.shutterPriorityAutoApertureFixedISONative,
                "S-fixedISO-meteredAperture": support.shutterPriorityMeteredAperture]
        }
    }
}

private struct MobileCameraExperimentShot: Codable, Sendable {
    var lensID: String
    var test: String
    var error: String?
    var id: UUID?
    var path: String?
    var fileType: String?
    var byteCount: Int64?
    var sha256: String?
    var hasDNGDictionary = false
    var nativeWidth: Int?
    var nativeHeight: Int?
    var metadata: MobileCaptureMetadata?
    var asShotNeutral: [Double]?
    var decoderWhiteBalanceTemperature: Float?
    var decoderWhiteBalanceTint: Float?
    var shutterErrorEV: Double?
    var shutterReadbackVerified: Bool?
    var exifExposureTime: Double?
    var exifShutterSpeedValue: Double?
    var preciseExifShutterSeconds: Double?
    var exifISO: Float?
    var exifAperture: Float?
    var nominalISORoundingObserved: Bool?
    var isoErrorEV: Double?
    var apertureErrorEV: Double?
    var whiteBalanceReadbackErrorKelvin: Float?
    var passed = false
    var applyMilliseconds: Double?
    var captureMilliseconds: Double?
    var snapshotBefore: MobileCameraExposureSnapshot?
    var snapshotAfter: MobileCameraExposureSnapshot?
    var storageFlow: String?
    var unconfirmedAbsentFromLibrary: Bool?
    var originalDigestPreserved: Bool?
    var requestedResolutionAchieved: Bool?
    var automaticExposureRetryCount: Int?
    var captureAttemptIDs: [UUID]?
    var captureAttemptPaths: [String]?
    var captureExposureMismatch: String?
    var captureWarning: String?
    var frozenSettings: MobileCameraSettings?
    var frozenRequestedVersion: UInt64?
    var frozenSubmittedVersion: UInt64?
    var frozenAppliedVersion: UInt64?
    /// Controller version evidence; not a sensor-frame timestamp or proof that
    /// a native setter was still in flight at the instant capturePhoto ran.
    var unacknowledgedDraftAtFreeze: Bool?
    var thermalState = ProcessInfo.processInfo.thermalState.rawValue
    #if !FILMSIM_LEGACY_SHUTTER_CONTROL
    var captureTrace: MobileCameraCaptureTrace?
    #endif

    static func inspect(_ capture: MobileStagedCapture, test: String) throws -> Self {
        var result = Self(lensID: capture.metadata.lensID, test: test)
        result.id = capture.id; result.path = capture.fileURL.path; result.metadata = capture.metadata
        guard let source = CGImageSourceCreateWithURL(capture.fileURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let raw = CIRAWFilter(imageURL: capture.fileURL) else {
            result.error = "保存文件无法作为真实 RAW 读取"; return result
        }
        result.fileType = CGImageSourceGetType(source) as String?
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        result.exifExposureTime = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
        result.exifShutterSpeedValue = (exif[kCGImagePropertyExifShutterSpeedValue as String] as? NSNumber)?.doubleValue
        result.preciseExifShutterSeconds = result.exifShutterSpeedValue.flatMap { value in
            let seconds = pow(2, -value)
            return seconds.isFinite && seconds > 0 ? seconds : nil
        } ?? result.exifExposureTime
        result.exifISO = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.floatValue
        result.exifAperture = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.floatValue
        result.hasDNGDictionary = dng != nil
        result.asShotNeutral = (dng?[kCGImagePropertyDNGAsShotNeutral as String] as? [NSNumber])?.map(\.doubleValue)
        result.nativeWidth = Int(raw.nativeSize.width); result.nativeHeight = Int(raw.nativeSize.height)
        result.decoderWhiteBalanceTemperature = raw.neutralTemperature
        result.decoderWhiteBalanceTint = raw.neutralTint
        result.byteCount = (try capture.fileURL.resourceValues(forKeys: [.fileSizeKey])).fileSize.map(Int64.init)
        let handle = try FileHandle(forReadingFrom: capture.fileURL)
        defer { try? handle.close() }
        var digest = SHA256()
        while let part = try handle.read(upToCount: 1_048_576), !part.isEmpty { digest.update(data: part) }
        result.sha256 = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let measured = capture.metadata
        let expectedShutter = measured.requestedShutterSeconds ?? measured.commandedShutterSeconds
        let expectedISO = measured.requestedISO ?? measured.commandedISO
        let expectedAperture = measured.requestedAperture ?? measured.commandedAperture
        if let requested = expectedShutter, let actual = result.preciseExifShutterSeconds, requested > 0, actual > 0 {
            result.shutterErrorEV = abs(log2(actual / requested))
        }
        if let requested = expectedISO, let actual = result.exifISO, requested > 0, actual > 0 {
            result.isoErrorEV = abs(log2(Double(actual / requested)))
        }
        if let requested = expectedAperture, let actual = result.exifAperture, requested > 0, actual > 0 {
            result.apertureErrorEV = abs(2 * log2(Double(actual / requested)))
        }
        if let requested = measured.whiteBalanceTemperature, let actual = measured.actualWhiteBalanceTemperature {
            result.whiteBalanceReadbackErrorKelvin = abs(actual - requested)
        }
        let shutterReadbackVerified = expectedShutter.map { requested in
            measured.shutterReadbackEvidence?.verifies(nominalRequestedSeconds: requested,
                actualShutterSeconds: result.preciseExifShutterSeconds, mode: measured.mode,
                metadataRequestedShutterSeconds: measured.requestedShutterSeconds) ?? false
        } ?? false
        let shutterOK = expectedShutter == nil || (result.shutterErrorEV.map { $0 <= 0.08 } ?? false) ||
            shutterReadbackVerified
        result.shutterReadbackVerified = shutterReadbackVerified
        // Independent files and native readbacks established the device's
        // nominal ISO reporting (55 -> 50, 15 -> 16). Keep that discrepancy
        // visible, while rejecting any materially different fixed sensitivity.
        result.nominalISORoundingObserved = result.isoErrorEV.map { $0 > 0.05 && $0 <= 1.0 / 6 }
        let isoOK = expectedISO == nil || (result.isoErrorEV.map { $0 <= 1.0 / 6 } ?? false)
        let apertureOK = expectedAperture == nil || (result.apertureErrorEV.map { $0 <= 0.15 } ?? false)
        let frameOK = measured.rejectsPreParameterFrame != true ||
            measured.parameterFrameDeltaSeconds.map { $0 >= -0.000_001 } != false
        let wbOK = measured.whiteBalanceTemperature == nil ||
            ((result.whiteBalanceReadbackErrorKelvin.map { $0 <= 500 } ?? false) && result.asShotNeutral != nil)
        result.passed = result.hasDNGDictionary && result.nativeWidth ?? 0 > 0 && result.nativeHeight ?? 0 > 0
            && shutterOK && isoOK && apertureOK && frameOK && wbOK && !capture.saveToPhotos
        return result
    }
}

private struct MobileCameraExperimentAuditCase {
    var name: String
    let mode: MobileCameraMode
    var shutter: Double? = nil
    var aperture: Float? = nil
    var iso: Float? = nil
    var automaticISO: Bool? = nil
    var automaticAperture: Bool? = nil
    var rawFormat: MobileCameraRAWFormat = .bayer
    var largest = false
    var captureDuringChange = false
    var manualWhiteBalance = false
}
#endif
