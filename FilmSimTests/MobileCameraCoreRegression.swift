// xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
//   'FilmSim/Camera/MobileCameraTypes.swift' \
//   'FilmSim/Model/MobileCaptureSourceFormat.swift' \
//   'FilmSim/Camera/MobileCameraExposurePolicy.swift' \
//   'FilmSim/Camera/MobileCameraZoom.swift' \
//   'FilmSim/Camera/MobileCameraWhiteBalance.swift' \
//   'FilmSim/Camera/MobileCameraLevel.swift' \
//   'FilmSim/Camera/MobileCameraLiveHistogram.swift' \
//   'FilmSim/Camera/MobileCapturePreferences.swift' \
//   'FilmSimTests/MobileCameraCoreRegression.swift' -o /tmp/filmsim-camera-core
// /tmp/filmsim-camera-core
import Foundation

@main
enum MobileCameraCoreRegression {
    static func require(_ value: @autoclosure () -> Bool, _ message: String) {
        guard value() else { fatalError(message) }
    }

    static func main() throws {
        var checks = 0
        var fixedLens = MobileCameraCapabilities()
        fixedLens.supportsRAW = true
        fixedLens.supportsCustomExposure = true
        fixedLens.manualWhiteBalance = true
        fixedLens.exposureSupport.manual = true
        fixedLens.exposureSupport.shutterPriorityFixedApertureAutoISO = true
        var fixedS = MobileCameraSettings()
        fixedS.mode = .shutterPriority
        fixedS.automaticISO = false
        require(MobileCameraExposurePolicy(settings: fixedS, capabilities: fixedLens).fixedISOAvailable,
                "Fixed-aperture S must expose real fixed ISO without silently changing the selected priority mode")
        require(fixedS.clamped(to: fixedLens).mode == .shutterPriority,
                "Fully fixed S must retain its selected priority mode")
        let fixedSPolicy = MobileCameraExposurePolicy(settings: fixedS.clamped(to: fixedLens), capabilities: fixedLens)
        require(fixedSPolicy.validationError == nil && fixedSPolicy.isManualShutterPriority && !fixedSPolicy.canAdjustExposureBias,
                "Fixed-aperture S with fixed ISO must expose neutral manual metering")
        checks += 1
        let range: ClosedRange<Float> = 25...3_200
        // Independent scene model: measured brightness is proportional to ISO at a fixed shutter.
        // Exercise both signs and multiple orders of magnitude, not only a single happy-path value.
        for initial: Float in [25, 50, 100, 400, 1_600, 3_200] {
            for target: Float in [25, 100, 400, 1_600, 3_200] {
                var iso = initial
                for _ in 0..<120 {
                    let offset = log2(iso / target)
                    let next = MobileCameraExposure.meteredISO(current: iso, offset: offset, range: range)
                    require(range.contains(next), "metering escaped hardware ISO range")
                    require(abs(log2(next / iso)) <= 2.0001, "metering escaped its coarse correction bound")
                    iso = next
                }
                require(abs(log2(iso / target)) <= 0.081, "S metering failed to converge toward the target")
                checks += 1
            }
        }
        require(MobileCameraExposure.meteredISO(current: 25, offset: 8, range: range) == 25,
                "bright clipped scene must stop at minimum ISO")
        require(MobileCameraExposure.meteredISO(current: 3_200, offset: -8, range: range) == 3_200,
                "dark clipped scene must stop at maximum ISO")
        require(MobileCameraExposure.meteredISO(current: 100, offset: .nan, range: range) == 100,
                "invalid meter sample must not poison ISO")
        require(MobileCameraExposure.clamp(Double.nan, to: 0.001...1) == 0.001,
                "invalid setting must be made finite before AVFoundation")
        checks += 4

        let durationRange: ClosedRange<Double> = (1.0 / 8_000)...1
        for initial in [1.0 / 8_000, 1.0 / 1_000, 1.0 / 125, 1.0 / 15, 1.0] {
            for target in [1.0 / 4_000, 1.0 / 500, 1.0 / 60, 0.25, 1.0] {
                var duration = initial
                for _ in 0..<120 {
                    // Fixed ISO and aperture: scene brightness is proportional
                    // to exposure duration; the meter already includes EV bias.
                    let next = MobileCameraExposure.meteredShutter(current: duration, offset: Float(log2(duration / target)), range: durationRange)
                    require(durationRange.contains(next) && abs(log2(next / duration)) <= 2.0001,
                            "A shutter meter escaped range or bounded EV step")
                    duration = next
                }
                require(abs(log2(duration / target)) <= 0.081, "A fixed-ISO shutter meter failed to converge")
                checks += 1
            }
        }
        let irisRange: ClosedRange<Float> = 1.48...4
        for initial: Float in [1.48, 1.8, 2.13, 3.37, 4] {
            for target: Float in [1.48, 1.8, 2.13, 3.37, 4] {
                var iris = initial
                for _ in 0..<120 {
                    // Fixed shutter and ISO: brightness is inversely
                    // proportional to f-number squared.
                    let offset = 2 * log2(target / iris)
                    let next = MobileCameraExposure.meteredAperture(current: iris, offset: offset, range: irisRange)
                    require(irisRange.contains(next) && abs(2 * log2(next / iris)) <= 2.0001,
                            "S aperture meter escaped range or bounded EV step")
                    iris = next
                }
                require(abs(2 * log2(iris / target)) <= 0.081, "S fixed-ISO aperture meter failed to converge")
                checks += 1
            }
        }
        require(MobileCameraExposure.meteredShutter(current: 1.0 / 8_000, offset: 8, range: durationRange) == durationRange.lowerBound &&
                MobileCameraExposure.meteredShutter(current: 1, offset: -8, range: durationRange) == 1,
                "A shutter meter did not stop at physical endpoints")
        require(MobileCameraExposure.meteredAperture(current: 4, offset: 8, range: irisRange) == 4 &&
                MobileCameraExposure.meteredAperture(current: 1.48, offset: -8, range: irisRange) == 1.48,
                "S iris meter did not stop at physical endpoints")
        require(MobileCameraExposure.meteredShutter(current: 0.01, offset: .nan, range: durationRange) == 0.01 &&
                MobileCameraExposure.meteredAperture(current: 2.13, offset: .infinity, range: irisRange) == 2.13,
                "Invalid metering sample poisoned fixed-ISO control")
        var biasedDuration = 1.0 / 500
        for _ in 0..<120 {
            biasedDuration = MobileCameraExposure.meteredShutter(current: biasedDuration,
                offset: Float(log2(biasedDuration / (1.0 / 125)) - 1), range: durationRange)
        }
        require(abs(log2(biasedDuration / (2.0 / 125))) <= 0.081, "Meter EV bias was ignored or counted twice")
        checks += 4

        // Scene radiance changes by four stops. The old 1/3-EV slew still
        // leaves more than two stops of error after these three valid samples.
        for target: Float in [100, 1_600] {
            var iso: Float = target == 100 ? 1_600 : 100
            for _ in 0..<3 { iso = MobileCameraExposure.meteredISO(current: iso, offset: log2(iso / target), range: range) }
            require(abs(log2(iso / target)) < 0.3, "Large scene change still follows the old slow 1/3-EV slew")
            checks += 1
        }
        require(abs(MobileCameraExposure.meteringCorrectionEV(offset: 0.2)) < 0.2 &&
                MobileCameraExposure.meteringCorrectionEV(offset: 0.05) == 0,
                "Near-target metering must damp corrections and keep a noise deadband")
        checks += 1
        var samples = MobileCameraMeterSampleGate()
        samples.acknowledge(at: 10)
        require(!samples.consume(now: 10.01, frameDuration: 1.0 / 30, pendingSetter: false),
                "Meter consumed a pre-ACK/previous-frame exposure readback")
        require(!samples.consume(now: 10.1, frameDuration: 1.0 / 30, pendingSetter: true),
                "Meter issued a second correction before the native setter ACK")
        require(samples.consume(now: 10.1, frameDuration: 1.0 / 30, pendingSetter: false),
                "Unchanged but physically eligible quiet-window readback was starved")
        require(!samples.consume(now: 10.11, frameDuration: 1.0 / 30, pendingSetter: false),
                "A fast timer reused the same integration interval")
        samples.acknowledge(at: 10.12)
        require(!samples.consume(now: 10.2, frameDuration: 0.5, pendingSetter: false),
                "Long integration was treated like a fresh 30fps meter sample")
        checks += 5

        require(MobileCameraExposureTiming.shouldRetryCaptureSettings(requiresResynchronization: true,
            hasNativeBatch: false, hasPendingBatch: false, matchesDesired: true),
                "Retrying the same failed target kept waiting for a discarded ACK")
        require(!MobileCameraExposureTiming.shouldRetryCaptureSettings(requiresResynchronization: false,
            hasNativeBatch: false, hasPendingBatch: false, matchesDesired: true),
                "A normal shutter request replayed acknowledged exposure/WB")
        require(!MobileCameraExposureTiming.shouldRetryCaptureSettings(requiresResynchronization: true,
            hasNativeBatch: true, hasPendingBatch: false, matchesDesired: true) &&
                !MobileCameraExposureTiming.shouldRetryCaptureSettings(requiresResynchronization: true,
            hasNativeBatch: false, hasPendingBatch: true, matchesDesired: true),
                "Error recovery duplicated existing native or pending work")
        require(!MobileCameraExposureTiming.shouldRetryCaptureSettings(requiresResynchronization: true,
            hasNativeBatch: false, hasPendingBatch: false, matchesDesired: false),
                "A cancelled/obsolete target was resurrected by retry recovery")
        checks += 4

        let frameRanges = [(1.0 / 60)...(1.0 / 15)]
        require(MobileCameraExposureTiming.restoredFrameDuration(current: 1, minimum: 1.0 / 60,
            exposure: 1.0 / 125, preferred: 1.0 / 30, supported: frameRanges, automatic: false) == 1.0 / 30,
                "Short exposure did not release the sticky long frame duration")
        require(MobileCameraExposureTiming.restoredFrameDuration(current: 1, minimum: 1.0 / 60,
            exposure: 0.5, preferred: 1.0 / 30, supported: frameRanges, automatic: false) == nil,
                "Frame recovery shortened a valid long exposure outside video frame ranges")
        require(MobileCameraExposureTiming.restoredFrameDuration(current: 1, minimum: 1.0 / 60,
            exposure: 1.0 / 125, preferred: 1.0 / 30, supported: frameRanges, automatic: true) == nil,
                "Frame recovery wrote a native property owned by automatic frame rate")
        require(MobileCameraExposureTiming.restoredFrameDuration(current: 1, minimum: 1.0 / 20,
            exposure: 1.0 / 125, preferred: 1.0 / 30, supported: frameRanges, automatic: false) == 1.0 / 20,
                "Frame recovery crossed active minimum frame duration")
        require(MobileCameraExposureTiming.restoredFrameDuration(current: 1, minimum: .nan,
            exposure: 0.01, preferred: 1.0 / 30, supported: frameRanges, automatic: false) == nil,
                "Invalid native timing reached a frame setter")
        require(MobileCameraExposureTiming.timeout(exposureSeconds: 4) > MobileCameraExposureTiming.timeout(exposureSeconds: 0.01) &&
                MobileCameraExposureTiming.timeout(exposureSeconds: 100) == 20,
                "Exposure wait must allow long integrations but remain bounded")
        require(MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: 0.01) == 10,
                "Capture watchdog must stay above the acknowledgement timeout floor")
        require(MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: 4)
                > MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: 0.01),
                "Capture watchdog must extend for longer integrations")
        require(MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: 600) == 60,
                "Capture watchdog must remain bounded for very long exposures")
        require(MobileCameraExposureTiming.captureCompletionTimeout(exposureSeconds: .nan) == 10,
                "Invalid exposure must fall back to the bounded minimum")
        checks += 10
        let shortDeadline = MobileCameraExposureTiming.extendedDeadline(startedAt: 100, currentDeadline: 104, exposureSeconds: 1)
        require(shortDeadline == 106, "A meter that lengthened its shutter retained the stale short-exposure deadline")
        require(MobileCameraExposureTiming.extendedDeadline(startedAt: 100, currentDeadline: shortDeadline, exposureSeconds: 0.01) == 106,
                "A shorter intermediate exposure moved an established deadline backwards")
        var boundedDeadline = 104.0
        for _ in 0..<100 {
            boundedDeadline = MobileCameraExposureTiming.extendedDeadline(startedAt: 100, currentDeadline: boundedDeadline, exposureSeconds: 20)
        }
        require(boundedDeadline == 120, "Repeated meter steps reset the wait origin or exceeded the twenty-second total bound")
        checks += 3

        require(MobileCameraExposure.isAtLimit(current: 3.99, offset: 3, range: 1.48...4, inverse: true),
                "Quantized aperture endpoint kept replaying a bound target and could never settle")
        require(!MobileCameraExposure.isAtLimit(current: 3.99, offset: -3, range: 1.48...4, inverse: true),
                "Wrong-direction aperture endpoint was falsely accepted as hardware limited")
        require(!MobileCameraExposure.isAtLimit(current: 2.8, offset: 3, range: 1.48...4, inverse: true),
                "Usable exposure headroom was falsely reported as a hardware limit")
        checks += 3

        var variableAperture = MobileCameraCapabilities()
        variableAperture.supportsRAW = true
        variableAperture.supportsCustomExposure = true
        variableAperture.variableAperture = true
        variableAperture.apertureRange = 1.4...4.0
        variableAperture.exposureSupport.manual = true
        variableAperture.exposureSupport.shutterPriorityAutoApertureAutoISO = true
        variableAperture.exposureSupport.shutterPriorityAutoApertureFixedISO = false
        variableAperture.exposureSupport.shutterPriorityFixedApertureAutoISO = true
        var autoS = MobileCameraSettings()
        autoS.mode = .shutterPriority
        autoS.automaticISO = true
        autoS.automaticAperture = true
        autoS.aperture = 2.8
        autoS.iso = 100
        let fixedISOS = try MobileCameraExposurePolicy(settings: autoS, capabilities: variableAperture)
            .applying(.automaticISO(false))
        require(!fixedISOS.automaticAperture,
                "Fixing ISO must not keep an automatic aperture that the platform cannot serve")
        let inheritedAperture = MobileCameraExposurePolicy.inheritingFixedAperture(
            previous: autoS, next: fixedISOS, actualAperture: 1.48, capabilities: variableAperture)
        require(abs(inheritedAperture.aperture - 1.48) < 0.001,
                "Automatic-to-fixed aperture transition kept a stale draft value instead of the live aperture")
        require(MobileCameraExposurePolicy(settings: inheritedAperture, capabilities: variableAperture).validationError == nil,
                "Aperture inheritance produced an invalid S tuple")
        let explicitAperture = MobileCameraExposurePolicy.inheritingFixedAperture(
            previous: autoS, next: autoS, actualAperture: 4.0, capabilities: variableAperture)
        require(explicitAperture.aperture == autoS.aperture,
                "Aperture inheritance overwrote a tuple that stayed automatic in both states")
        checks += 4

        var settled = MobileCameraExposureSnapshot()
        settled.actualShutterSeconds = 0.008; settled.actualISO = 398.769; settled.actualAperture = 2.799
        settled.fixedParametersMatch = true; settled.targetOffset = 3
        settled.strategy = .fixed
        var fixedTracker = MobileCameraExposureStabilityTracker()
        require(!fixedTracker.observe(settled, now: 1, frameDuration: 0.04) &&
                fixedTracker.observe(settled, now: 1.12, frameDuration: 0.04),
                "Fixed M/S metering telemetry required zero EV or lost its observation window")
        var autoTracker = MobileCameraExposureStabilityTracker()
        settled.strategy = .nativeAutomatic
        require(!autoTracker.observe(settled, now: 1, frameDuration: 0.04) &&
                !autoTracker.observe(settled, now: 2, frameDuration: 0.04),
                "Native auto exposure was declared ready with a large target error")
        settled.atLimit = true
        require(!autoTracker.observe(settled, now: 3, frameDuration: 0.04) &&
                autoTracker.observe(settled, now: 3.12, frameDuration: 0.04),
                "Stable hardware-limited exposure could never finish the bounded gate")
        settled.atLimit = false; settled.targetOffset = 0.05; settled.pendingSetter = true
        require(!autoTracker.observe(settled, now: 4, frameDuration: 0.04), "In-flight setter bypassed exposure stability")
        settled.pendingSetter = false; settled.fixedParametersMatch = false
        require(!autoTracker.observe(settled, now: 5, frameDuration: 0.04), "Rejected fixed ISO/shutter tuple bypassed stability")
        settled.fixedParametersMatch = true; settled.actualISO = .nan
        require(!autoTracker.observe(settled, now: 6, frameDuration: 0.04), "Invalid device values were treated as stable exposure")
        checks += 6

        // These are user-requested camera boundaries, not an AE target test.
        // Continuous requested 0.13292489 can resolve to a valid 0.125 preview
        // integration (> the old0.08EV getter tolerance) and still be shootable.
        let userShutter = 0.13292489389021472
        var userManual = MobileCameraSettings()
        userManual.mode = .manual; userManual.shutterSeconds = userShutter
        userManual.iso = 55; userManual.aperture = 3.9175003
        require(abs(log2(0.125 / userShutter)) > 0.08, "Boundary fixture stopped exercising the old false rejection")
        require(MobileCameraExposureTiming.captureReady(settings: userManual, latestAcknowledged: true, pendingCommand: false,
            shutter: 0.125, iso: 55, aperture: 3.9175003),
                "M minimum ISO/closed aperture/roughly1/8 was rejected despite a legal acknowledged target")
        var userS = userManual; userS.mode = .shutterPriority; userS.automaticISO = true
        require(MobileCameraExposureTiming.captureReady(settings: userS, latestAcknowledged: true, pendingCommand: false,
            shutter: 1.0 / 30, iso: 55, aperture: 1.48),
                "Native S long shutter was rejected because preview integration is shorter than the still request")
        require(!MobileCameraExposureTiming.captureReady(latestAcknowledged: false, pendingCommand: false,
            shutter: 0.125, iso: 55, aperture: 4), "A stale acknowledged revision was allowed to trigger the shutter")
        require(!MobileCameraExposureTiming.captureReady(latestAcknowledged: true, pendingCommand: true,
            shutter: 0.125, iso: 55, aperture: 4), "A pending native command bypassed the final parameter barrier")
        require(!MobileCameraExposureTiming.captureReady(latestAcknowledged: true, pendingCommand: false,
            shutter: .nan, iso: 55, aperture: 4), "Invalid actual parameters were declared ready")
        let shortACKBudget = MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: 0.125)
        require(shortACKBudget >= 3 && shortACKBudget > 0.794,
                "Native ACK budget expired before the observed first-buffer callback for1/8 exposure")
        require(MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: userShutter) >= 3,
                "Continuous roughly1/8 request retained the too-short native ACK budget")
        require(MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: 1) >= 3 &&
                MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: 1) > shortACKBudget,
                "Two in-flight long integrations have no additional ACK allowance")
        require(MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: 100) == 20,
                "Native ACK wait must remain bounded for extreme exposure values")
        require(MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: .nan) == 3 &&
                MobileCameraExposureTiming.captureAcknowledgementTimeout(exposureSeconds: -1) == 3,
                "Invalid exposure duration bypassed the safe bounded ACK budget")
        checks += 11

        let continuousAPEX = MobileCameraExposure.preciseShutter(exposureTime: 0.125, apex: 2.91053438458)
        require(continuousAPEX.map { abs($0 - 0.132997) < 0.000_01 } == true,
                "Nominal EXIF1/8 concealed the precise continuous APEX integration")
        require(MobileCameraExposure.preciseShutter(exposureTime: 1.0 / 121, apex: 6.921915).map { $0 < 0.009 } == true,
                "A true short-frame APEX exposure was rewritten to the requested long shutter")
        require(MobileCameraExposure.preciseShutter(exposureTime: 0.125, apex: .nan) == 0.125,
                "Invalid APEX did not fall back to valid EXIF ExposureTime")
        require(MobileCameraExposure.preciseShutter(exposureTime: .nan, apex: nil) == nil,
                "Invalid DNG exposure was replaced with invented metadata")
        require(!MobileCameraExposureTiming.frameTimeAvailable(syncHostSeconds: 100.2, nowHostSeconds: 100) &&
                MobileCameraExposureTiming.frameTimeAvailable(syncHostSeconds: 100.2, nowHostSeconds: 100.2),
                "Callback arrival was mistaken for the SDK's future first-effective-frame time")
        require(MobileCameraExposureTiming.frameTimeAvailable(syncHostSeconds: nil, nowHostSeconds: 100),
                "Missing clock correlation invented a permanent future-frame wait")
        let meterCommand = UUID(), exposureCommand = UUID(), balanceCommand = UUID()
        var commandOwners: Set<UUID> = [meterCommand, exposureCommand, balanceCommand]
        require(MobileCameraExposureTiming.retireSoftwareMeter(meterCommand, pending: &commandOwners) &&
                commandOwners == [exposureCommand, balanceCommand],
                "Changing exposure ownership stranded the old meter or cleared required native/WB ACKs")
        require(!MobileCameraExposureTiming.retireSoftwareMeter(meterCommand, pending: &commandOwners) &&
                commandOwners == [exposureCommand, balanceCommand],
                "A retired software callback affected a newer command owner")
        checks += 8

        require(MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 4, variableAperture: false,
            irisAutomaticallyAdjusted: false, durationSeconds: 0.125, iso: 400),
                "Numeric fixed-lens exposure still used the new iris setter")
        require(MobileCameraExposure.usesTwoParameterSetter(aperture: 2.8, currentAperture: 2.799, variableAperture: true,
            irisAutomaticallyAdjusted: false, durationSeconds: 0.125, iso: 400),
                "Quantized locked iris prevented the duration/ISO setter")
        require(!MobileCameraExposure.usesTwoParameterSetter(aperture: 2.8, currentAperture: 2.8, variableAperture: true,
            irisAutomaticallyAdjusted: true, durationSeconds: 0.125, iso: 400),
                "The legacy setter silently left an automatically moving iris unlocked")
        require(!MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 1.48, variableAperture: true,
            irisAutomaticallyAdjusted: false, durationSeconds: 0.125, iso: 400),
                "The legacy setter discarded a requested physical iris change")
        require(!MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 4, variableAperture: false,
            irisAutomaticallyAdjusted: false, durationSeconds: 0, iso: 400) &&
            !MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 4, variableAperture: false,
            irisAutomaticallyAdjusted: false, durationSeconds: .nan, iso: 400),
                "An automatic/invalid duration was treated as a numeric legacy target")
        require(!MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 4, variableAperture: false,
            irisAutomaticallyAdjusted: false, durationSeconds: 0.125, iso: 0) &&
            !MobileCameraExposure.usesTwoParameterSetter(aperture: 4, currentAperture: 4, variableAperture: false,
            irisAutomaticallyAdjusted: false, durationSeconds: 0.125, iso: .nan),
                "Automatic/invalid ISO was silently converted to fully numeric exposure")
        let failedExposure = UUID(), failedBalance = UUID(), newerExposure = UUID(), newerBalance = UUID()
        let batchOwners: [UUID: UInt64] = [failedExposure: 10, failedBalance: 10, newerExposure: 11, newerBalance: 11]
        require(MobileCameraExposureTiming.failedCommandIDs(owners: batchOwners, failedRevisions: [10]) == [failedExposure, failedBalance],
                "Failed native batch left ghost commands or retired a newer exposure/WB owner")
        require(MobileCameraExposureTiming.failedCommandIDs(owners: batchOwners, failedRevisions: []) == [],
                "An unrelated completion retired live native commands")
        let survivingOwners = batchOwners.filter { $0.value != 10 }
        require(MobileCameraExposureTiming.failedCommandIDs(owners: survivingOwners, failedRevisions: [10]) == [],
                "A late callback retired a command after its failed owner had already been removed")
        checks += 9

        require(MobileCameraExposureTiming.frameTimeAvailable(syncHostSeconds: 100, nowHostSeconds: 200) &&
                !MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: 100, deliveredSessionSeconds: 99.875),
                "Passing the ACK wall-clock time was mistaken for actual new-frame delivery")
        require(!MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: nil, deliveredSessionSeconds: nil),
                "AUTO without a callback clock accepted an output generation that had delivered no frame")
        require(MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: 100, deliveredSessionSeconds: 100) &&
                MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: 100, deliveredSessionSeconds: 100.125),
                "The first effective delivered frame did not release the shutter gate")
        require(!MobileCameraExposureTiming.deliveredFrameAvailable(syncSessionSeconds: 100, deliveredSessionSeconds: .nan),
                "Invalid sample timestamp was accepted as a sensor frame")
        var deliveredFrames = MobileCameraFrameDeliveryState()
        let previousGeneration = deliveredFrames.generation
        require(deliveredFrames.observe(seconds: 100, generation: previousGeneration), "Current frame generation rejected its first delivery")
        deliveredFrames.reset()
        require(!deliveredFrames.observe(seconds: 101, generation: previousGeneration) && deliveredFrames.latestSeconds == nil,
                "A late frame from a stopped camera or previous lens satisfied the new gate")
        require(deliveredFrames.observe(seconds: 102, generation: deliveredFrames.generation) &&
                !deliveredFrames.observe(seconds: 101, generation: deliveredFrames.generation),
                "Reordered frame delivery moved the capture fence backwards")
        require(deliveredFrames.count == 2 && deliveredFrames.latestSeconds == 102,
                "Rejected old samples inflated the actual delivered-frame count")
        checks += 8

        var longS = MobileCameraSettings()
        longS.mode = .shutterPriority; longS.shutterSeconds = 0.125
        longS.automaticISO = true; longS.automaticAperture = false
        require(MobileCameraExposureTiming.usesSoftwareISO(settings: longS, activeMaximum: 0.125, baselineFrame: 1.0 / 15),
                "Prior manual long exposure hid the native streaming cap from fixed-aperture S")
        longS.shutterSeconds = 1.0 / 250
        require(!MobileCameraExposureTiming.usesSoftwareISO(settings: longS, activeMaximum: 1.0 / 15, baselineFrame: 1.0 / 15),
                "Short native S was unnecessarily changed to the software controller")
        longS.shutterSeconds = 0.125; longS.automaticAperture = true
        require(!MobileCameraExposureTiming.usesSoftwareISO(settings: longS, activeMaximum: 1.0 / 15, baselineFrame: 1.0 / 15),
                "Long-S compatibility changed the user's automatic aperture ownership")
        longS.automaticAperture = false; longS.automaticISO = false
        require(!MobileCameraExposureTiming.usesSoftwareISO(settings: longS, activeMaximum: 1.0 / 15, baselineFrame: 1.0 / 15),
                "Fixed-ISO S lost its user-owned ISO")
        longS.mode = .manual; longS.automaticISO = true
        require(!MobileCameraExposureTiming.usesSoftwareISO(settings: longS, activeMaximum: 1.0 / 15, baselineFrame: 1.0 / 15),
                "Manual exposure was replaced by software automatic ISO")
        let startupExposure = UUID(), batchedExposure = UUID(), requiredWB = UUID()
        var unbatchedOwners: Set<UUID> = [startupExposure, batchedExposure, requiredWB]
        require(MobileCameraExposureTiming.retireUnbatchedCommands([startupExposure], pending: &unbatchedOwners) == 1 &&
                unbatchedOwners == [batchedExposure, requiredWB],
                "AUTO inherited a cancelled startup command or retirement cleared real native/WB ACKs")
        require(MobileCameraExposureTiming.retireUnbatchedCommands([startupExposure], pending: &unbatchedOwners) == 0 &&
                unbatchedOwners == [batchedExposure, requiredWB],
                "A late startup callback changed newer command ownership")
        require(MobileCameraExposureTiming.retireUnbatchedCommands([], pending: &unbatchedOwners) == 0 &&
                unbatchedOwners == [batchedExposure, requiredWB],
                "Retiring an empty domain changed another parameter owner")
        checks += 8

        var hybridSettings = MobileCameraSettings()
        hybridSettings.mode = .shutterPriority; hybridSettings.automaticISO = true
        hybridSettings.automaticAperture = false; hybridSettings.shutterSeconds = 0.125
        require(MobileCameraExposureTiming.hybridPreviewShutter(settings: hybridSettings, activeMaximum: 0.125,
            baselineFrame: 1.0 / 15, range: 0.0001...1) == 1.0 / 15,
                "Long S inherited a previous manual frame duration instead of restoring a responsive native preview")
        require(MobileCameraExposureTiming.hybridPreviewShutter(settings: hybridSettings, activeMaximum: 1.0 / 60,
            baselineFrame: 1.0 / 15, range: 0.0001...1) == 1.0 / 60,
                "Hybrid preview exceeded the native exposure limit")
        hybridSettings.shutterSeconds = 1.0 / 250
        require(MobileCameraExposureTiming.hybridPreviewShutter(settings: hybridSettings, activeMaximum: 1.0 / 15,
            baselineFrame: 1.0 / 15, range: 0.0001...1) == nil,
                "Short native S was unnecessarily routed through hybrid capture")
        hybridSettings.shutterSeconds = 0.125; hybridSettings.automaticAperture = true
        require(MobileCameraExposureTiming.hybridPreviewShutter(settings: hybridSettings, activeMaximum: 1.0 / 15,
            baselineFrame: 1.0 / 15, range: 0.0001...1) == nil,
                "Hybrid capture changed automatic iris ownership")
        hybridSettings.automaticAperture = false; hybridSettings.automaticISO = false
        require(MobileCameraExposureTiming.hybridPreviewShutter(settings: hybridSettings, activeMaximum: 1.0 / 15,
            baselineFrame: 1.0 / 15, range: 0.0001...1) == nil,
                "Hybrid capture changed a user-fixed ISO")
        checks += 5
        // Independent exposure invariant: brightness at a fixed iris is ISO*t.
        // A native short preview and its numeric long still must agree on it.
        for requested in [0.125, 0.13292489389021472, 0.5] {
            let plan = MobileCameraExposureTiming.hybridStillISO(previewISO: 3_200, previewShutter: 1.0 / 60,
                requestedShutter: requested, range: 10...51_200)
            require(plan != nil && plan?.limited == false && abs(Double(plan!.iso) * requested - 3_200.0 / 60) < 0.0001,
                    "Hybrid ISO conversion changed the fixed-iris exposure product")
            checks += 1
        }
        let lowerPlan = MobileCameraExposureTiming.hybridStillISO(previewISO: 55, previewShutter: 1.0 / 60,
            requestedShutter: 0.5, range: 55...51_200)
        require(lowerPlan?.iso == 55 && lowerPlan?.limited == true,
                "Hybrid ISO below the sensor minimum was presented as an achievable prediction")
        let upperPlan = MobileCameraExposureTiming.hybridStillISO(previewISO: 51_200, previewShutter: 0.125,
            requestedShutter: 1.0 / 60, range: 55...51_200)
        require(upperPlan?.iso == 51_200 && upperPlan?.limited == true,
                "Hybrid conversion escaped the hardware ISO maximum")
        require(MobileCameraExposureTiming.hybridStillISO(previewISO: .nan, previewShutter: 1.0 / 60,
            requestedShutter: 0.125, range: 55...51_200) == nil &&
            MobileCameraExposureTiming.hybridStillISO(previewISO: 400, previewShutter: 0,
            requestedShutter: 0.125, range: 55...51_200) == nil,
                "Invalid preview values invented a numeric still exposure")
        checks += 3

        var nativeWindow = MobileCameraNativeSettingsWindow()
        nativeWindow.enqueue(1)
        require(nativeWindow.takeNext() == 1, "Leading native setting was delayed")
        nativeWindow.enqueue(2)
        require(nativeWindow.takeNext() == 2 && nativeWindow.inFlight.count == 2,
                "A newer slider target still waited for the previous native ACK")
        nativeWindow.enqueue(3); nativeWindow.enqueue(4)
        require(nativeWindow.takeNext() == nil && nativeWindow.pendingRevision == 4,
                "Rapid controls accumulated historical native commands instead of replacing the pending target")
        nativeWindow.acknowledge(1)
        require(nativeWindow.takeNext() == 4 && nativeWindow.inFlight == [2, 4],
                "Freed native slot replayed an obsolete slider target")
        nativeWindow.reset()
        require(nativeWindow.inFlight.isEmpty && nativeWindow.pendingRevision == nil,
                "Stopped camera retained queued native control work")
        checks += 5
        settled.actualISO = 400; settled.isAdjustingExposure = true
        require(!autoTracker.observe(settled, now: 7, frameDuration: 0.04) &&
                !autoTracker.observe(settled, now: 7.2, frameDuration: 0.04), "Active native AE bypassed the stability window")
        settled.isAdjustingExposure = false
        var driftingTracker = MobileCameraExposureStabilityTracker()
        require(!driftingTracker.observe(settled, now: 8, frameDuration: 0.04), "Single readback was treated as stable")
        settled.actualISO = 400 * pow(2, 0.05)
        require(!driftingTracker.observe(settled, now: 8.04, frameDuration: 0.04), "Partial stability window completed too early")
        settled.actualISO = 400 * pow(2, 0.1)
        require(!driftingTracker.observe(settled, now: 8.08, frameDuration: 0.04), "Cumulative slow AE drift passed a pairwise-only stability test")
        checks += 4

        let shutterGate = MobileCameraCaptureSubmissionGate()
        let pendingEpoch = shutterGate.current()
        let pendingSubmit = DispatchQueue(label: "FilmSim.CameraCoreRegression.queued-shutter")
        let releaseSubmit = DispatchSemaphore(value: 0)
        let finishedSubmit = DispatchSemaphore(value: 0)
        let submitted = MobileCameraCoreSubmissionProbe()
        pendingSubmit.async {
            releaseSubmit.wait()
            _ = shutterGate.submit(ifCurrent: pendingEpoch) { submitted.increment() }
            finishedSubmit.signal()
        }
        // Reproduce Close arriving while the shutter work is already queued.
        shutterGate.invalidate()
        releaseSubmit.signal()
        require(finishedSubmit.wait(timeout: .now() + 2) == .success && submitted.count == 0,
                "Queued shutter submitted after synchronous Close/setting cancellation")
        let nextEpoch = shutterGate.current()
        require(shutterGate.submit(ifCurrent: nextEpoch) { submitted.increment() }, "A new explicit shutter could not submit after cancellation")
        shutterGate.invalidate()
        require(submitted.count == 1 && !shutterGate.submit(ifCurrent: nextEpoch) { submitted.increment() },
                "Cancellation discarded a submitted original or allowed the same shutter to submit twice")
        checks += 3

        var routing = MobileCameraCapabilities()
        routing.variableAperture = true
        routing.exposureSupport.aperturePriorityMeteredShutter = true
        routing.exposureSupport.shutterPriorityMeteredAperture = true
        var priority = MobileCameraSettings()
        priority.mode = .aperturePriority; priority.automaticISO = false
        require(MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy() == .softwareShutter,
                "Fixed-ISO A fallback lost its shutter-only ownership")
        routing.exposureSupport.aperturePriorityFixedISONative = true
        require(MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy() == .nativeAutomatic,
                "Supported native A was incorrectly replaced by software metering")
        priority.mode = .shutterPriority; priority.automaticAperture = true
        require(MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy() == .softwareAperture,
                "Fixed-ISO S fallback lost its aperture-only ownership")
        routing.exposureSupport.shutterPriorityAutoApertureFixedISONative = true
        require(MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy() == .nativeAutomatic,
                "Supported native S was incorrectly replaced by software metering")
        priority.automaticAperture = false; priority.automaticISO = true
        require(MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy(nativeISOAutomatic: false) == .softwareISO &&
                MobileCameraExposurePolicy(settings: priority, capabilities: routing).strategy(nativeISOAutomatic: true) == .nativeAutomatic,
                "S automatic ISO did not distinguish the native controller from its fallback")
        checks += 5

        var capabilities = MobileCameraCapabilities()
        capabilities.supportsRAW = true
        capabilities.supportsCustomExposure = true
        capabilities.exposureSupport = .init(aperturePriorityAutoISO: true, aperturePriorityFixedISO: true,
            shutterPriorityAutoApertureAutoISO: true, shutterPriorityFixedApertureAutoISO: true,
            shutterPriorityAutoApertureFixedISO: true, manual: true)
        capabilities.isoRange = range
        capabilities.shutterRange = 0.001...0.5
        capabilities.apertureStops = [1.8]
        capabilities.apertureRange = 1.8...1.8
        capabilities.manualWhiteBalance = true
        capabilities.supportedFlashModes = [.off, .auto, .on]
        var settings = MobileCameraSettings()
        settings.mode = .shutterPriority
        settings.shutterSeconds = 30
        settings.iso = .infinity
        settings.flash = .on
        settings.whiteBalanceAuto = false
        settings.whiteBalanceTemperature = .nan
        settings.whiteBalanceTint = 500
        let safe = settings.clamped(to: capabilities)
        require(safe.shutterSeconds == 0.5 && safe.iso == range.lowerBound, "hardware settings not clamped")
        require(safe.flash == .off && !safe.whiteBalanceAuto, "manual WB/exposure cannot silently enable flash")
        require(safe.whiteBalanceTemperature == 2_000 && safe.whiteBalanceTint == 150, "WB input not made finite")
        require(safe.aperture == 1.8, "fixed physical aperture must replace unsupported draft value")
        settings.automaticISO = false
        require(settings.clamped(to: capabilities).mode == .shutterPriority &&
                MobileCameraExposurePolicy(settings: settings, capabilities: capabilities).validationError == nil,
                "fixed shutter+ISO on fixed lens must remain valid S manual exposure")
        capabilities.variableAperture = true
        capabilities.nativeAperturePriority = true
        capabilities.apertureStops = [1.48, 1.8, 2.8, 4]
        capabilities.apertureRange = 1.48...4
        settings.aperture = 3.9
        require(settings.clamped(to: capabilities).mode == .shutterPriority, "variable aperture can remain the automatic S freedom")
        require(settings.clamped(to: capabilities).aperture == 3.9, "continuous aperture must not snap to recommended stops")
        capabilities.manualWhiteBalance = false
        require(settings.clamped(to: capabilities).whiteBalanceAuto, "unsupported custom WB must restore AWB")
        checks += 8

        capabilities.manualWhiteBalance = true
        for aperture: Float in [1.49, 1.61, 2.13, 2.4, 3.9] {
            settings.aperture = aperture
            require(settings.clamped(to: capabilities).aperture == aperture, "intermediate physical aperture was quantized")
            checks += 1
        }
        settings.aperture = 8
        require(settings.clamped(to: capabilities).aperture == 4, "aperture must clamp only at physical maximum")
        settings.aperture = .nan
        require(settings.clamped(to: capabilities).aperture == 1.48, "invalid aperture must stay inside physical bounds")

        // Hardware readbacks have physical tolerances, while AVFoundation's
        // native-A capability query rejects inputs outside the nominal range.
        // The Main camera's measured f/4.001393 must probe its supported f/4.
        for (readback, expected): (Float, Float) in [(4.001393, 4), (1.479, 1.48), (2.1306689, 2.1306689), (4, 4), (1.48, 1.48), (.nan, 1.48)] {
            let probe = MobileCameraExposure.apertureCapabilityProbe(readback: readback, range: capabilities.apertureRange)
            require(probe == expected && capabilities.apertureRange.contains(probe),
                    "native A capability probe must accept bounded readback without quantizing intermediate apertures")
            checks += 1
        }
        let small = MobileCameraPhotoDimensions(width: 4_032, height: 3_024)
        let large = MobileCameraPhotoDimensions(width: 8_064, height: 6_048)
        require(MobileCameraPhotoDimensions.ordered([small, large, small, .init(width: 0, height: 3_024)]) == [large, small],
                "native dimensions should be validated, deduplicated and highest first")
        capabilities.rawFormats = [.bayer, .appleProRAW]
        capabilities.rawFormatDimensions = [.bayer: [small], .appleProRAW: [large, small]]
        capabilities.photoDimensions = [small]
        settings.rawFormat = .bayer; settings.photoDimensionsID = large.id
        let bayer = settings.clamped(to: capabilities)
        require(bayer.rawFormat == .bayer && bayer.photoDimensionsID == small.id,
                "Bayer must not silently turn into ProRAW or claim processed-only high resolution")
        settings.rawFormat = .appleProRAW; settings.photoDimensionsID = nil
        require(settings.clamped(to: capabilities).photoDimensionsID == large.id,
                "explicit ProRAW should default to highest supported native dimensions")
        settings.photoDimensionsID = small.id
        require(settings.clamped(to: capabilities).photoDimensionsID == small.id, "explicit supported lower size was ignored")
        settings.photoDimensionsID = "unavailable"
        require(settings.clamped(to: capabilities).photoDimensionsID == large.id, "removed format dimension must recover to supported maximum")
        require(large.pixelCount == 48_771_072 && large.title.contains("8064"), "native size title must retain actual sensor dimensions")
        let serializable = settings.clamped(to: capabilities)
        var oldObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(serializable)) as! [String: Any]
        oldObject.removeValue(forKey: "rawFormat"); oldObject.removeValue(forKey: "photoDimensionsID")
        let oldSettings = try JSONDecoder().decode(MobileCameraSettings.self, from: JSONSerialization.data(withJSONObject: oldObject))
        require(oldSettings.rawFormat == .bayer && oldSettings.photoDimensionsID == nil && oldSettings.mode == settings.mode,
                "legacy preferences must keep prior controls and default to standard RAW")
        checks += 9

        // The discrete slider is the only path that selects a stop. Capability
        // clamping and the programmatic mutation API above stay continuous.
        let canonicalISO = MobileCameraExposureStops.isoStops(in: 25...3_200)
        let canonicalShutter = MobileCameraExposureStops.shutterStops(in: (14.0 / 1_000_000)...1)
        require(canonicalISO.contains(100) && canonicalISO.contains(200) && canonicalISO.contains(400) &&
                canonicalISO.contains(800) && canonicalISO.contains(1_600),
                "Canonical ISO full stops were missing from the user-facing scale")
        require(canonicalShutter.contains(1.0 / 125) && canonicalShutter.contains(1.0 / 250) &&
                canonicalShutter.contains(1.0 / 10_000) && canonicalShutter.contains(1.0 / 12_500) &&
                canonicalShutter.contains(1.0 / 16_000) && canonicalShutter.contains(1.0 / 64_000),
                "Canonical or fast shutter stops were missing from the user-facing scale")
        require(MobileCameraExposureStops.iso(137, in: 25...3_200) == 125,
                "The UI stop selector must resolve an arbitrary ISO to a conventional stop")
        require(MobileCameraExposureStops.shutter(0.007, in: 0.001...0.5) == 1.0 / 160,
                "The UI stop selector must resolve an arbitrary shutter to a conventional stop")
        let hardwareStops: [Float] = [1.48, 1.8, 2.8, 4]
        let selectedAperture = MobileCameraExposureStops.aperture(2.13, in: 1.48...4, hardware: hardwareStops)
        require(selectedAperture == 1.8,
                "The UI stop selector must prefer the active lens's hardware aperture stops")
        require(MobileCameraExposureStops.aperture(selectedAperture, in: 1.48...4, hardware: hardwareStops) == selectedAperture,
                "Re-selecting an accepted stop must be stable instead of replaying a setter")
        checks += 6

        // Format-dependent endpoints: a slider entry must never lie outside the
        // current format, including a non-standard physical limit.
        require(MobileCameraExposureStops.shutter(30, in: 0.001...0.5) == 0.5 &&
                MobileCameraExposureStops.shutter(0.000_01, in: 0.001...0.5) == 0.001,
                "The shutter selector escaped the active format's duration range")
        require(MobileCameraExposureStops.iso(1, in: 25...3_200) == 25 &&
                MobileCameraExposureStops.iso(100_000, in: 25...3_200) == 3_200,
                "The ISO selector escaped the active format's sensitivity range")
        require(MobileCameraExposureStops.aperture(8, in: 1.48...4, hardware: hardwareStops) == 4 &&
                MobileCameraExposureStops.aperture(1, in: 1.48...4, hardware: hardwareStops) == 1.48,
                "The aperture selector escaped the active lens range")
        let narrowStops = MobileCameraExposureStops.shutterStops(in: (1.0 / 4_000)...0.25)
        require(narrowStops.first == 1.0 / 4_000 && !narrowStops.contains(1.0 / 8_000) &&
                MobileCameraExposureStops.shutter(1.0 / 8_000, in: (1.0 / 4_000)...0.25) == 1.0 / 4_000,
                "A stop from a wider format leaked into a narrower active format")
        let filteredApertures = MobileCameraExposureStops.apertureStops(in: 1.48...4, hardware: [1.48, 1.8, 2.8, 5.6])
        require(filteredApertures == [1.48, 1.8, 2.8, 4],
                "Hardware aperture stops outside the active range leaked into the selector")
        checks += 5

        // Every LY Phone format accepts a 14 microsecond minimum. The fast end
        // of the table must stay dense enough that no edge jump exceeds one EV.
        let fastRange = (14.0 / 1_000_000)...0.5
        let fastStops = MobileCameraExposureStops.shutterStops(in: fastRange)
        require(fastStops.first == 14.0 / 1_000_000 && fastStops.contains(1.0 / 64_000) &&
                MobileCameraExposureStops.shutter(14.0 / 1_000_000, in: fastRange) == 14.0 / 1_000_000 &&
                MobileCameraExposureStops.shutter(1.0 / 64_000, in: fastRange) == 1.0 / 64_000,
                "The 14 microsecond format endpoint or 1/64000 stop was not selectable")
        var largestFastGap = 0.0
        for (previous, next) in zip(fastStops, fastStops.dropFirst()) {
            largestFastGap = max(largestFastGap, log2(next / previous))
        }
        require(largestFastGap <= 0.5, "The fast shutter table left a gap larger than 1/2 EV")
        require(MobileCameraExposureLabel.shutter(1.0 / 2.5) == "1/2.5" &&
                MobileCameraExposureLabel.shutter(1.0 / 1.6) == "1/1.6" &&
                MobileCameraExposureLabel.shutter(1.0 / 125) == "1/125" &&
                MobileCameraExposureLabel.shutter(1.0 / 64_000) == "1/64000",
                "Shutter labels rounded a conventional fractional or fast denominator")
        require(MobileCameraExposureLabel.shutter(0.8) == "0.8 秒",
                "A sub-second exposure was mislabeled as 1/1")
        checks += 2

        // Programmatic/diagnostic callers keep exact non-stop values; only the
        // UI slider resolves to the table.
        var continuous = MobileCameraSettings()
        continuous.mode = .manual
        continuous.automaticISO = false
        continuous.automaticAperture = false
        continuous.iso = 100
        continuous.shutterSeconds = 1.0 / 125
        continuous.aperture = 2.8
        let exactISO = try MobileCameraExposurePolicy(settings: continuous, capabilities: capabilities)
            .applying(.iso(137)).iso
        require(exactISO == 137, "Programmatic exposure API unexpectedly quantized an exact caller value")
        checks += 1

        func policy(_ value: MobileCameraSettings) -> MobileCameraExposurePolicy { .init(settings: value, capabilities: capabilities) }
        func rejects(_ action: MobileCameraExposureMutation, _ value: MobileCameraSettings) -> Bool {
            do { _ = try policy(value).applying(action); return false } catch { return true }
        }
        var exposure = MobileCameraSettings()
        require(rejects(.shutter(0.1), exposure) && rejects(.iso(200), exposure) && rejects(.aperture(2.13), exposure),
                "AUTO must not hand manual parameters to hidden M transitions")
        exposure = try policy(exposure).applying(.mode(.aperturePriority))
        require(exposure.mode == .aperturePriority && policy(exposure).automaticShutter && !policy(exposure).automaticAperture,
                "A must own aperture and leave shutter automatic")
        require(rejects(.shutter(0.1), exposure), "A shutter edit was accepted")
        exposure = try policy(exposure).applying(.aperture(2.13))
        exposure = try policy(exposure).applying(.automaticISO(false))
        exposure = try policy(exposure).applying(.iso(200))
        exposure = try policy(exposure).applying(.exposureBias(1))
        require(exposure.mode == .aperturePriority && exposure.aperture == 2.13 && exposure.iso == 200 &&
                policy(exposure).automaticShutter && exposure.exposureBias == 1,
                "A fixed ISO or EV changed aperture ownership or mode")
        let manual = try policy(exposure).applying(.mode(.manual))
        require(!policy(manual).automaticShutter && !policy(manual).automaticAperture && !policy(manual).automaticISO &&
                manual.exposureBias == 0 && !policy(manual).canAdjustExposureBias,
                "M must fix all three values and clear the prior compensation target")
        require(rejects(.exposureBias(-1), manual) && rejects(.automaticISO(true), manual) && rejects(.automaticAperture(true), manual),
                "M admitted compensation or an automatic exposure freedom")
        exposure = try policy(manual).applying(.mode(.shutterPriority))
        require(policy(exposure).automaticAperture && policy(exposure).automaticISO && !policy(exposure).automaticShutter,
                "S default automatic freedoms are wrong")
        exposure = try policy(exposure).applying(.automaticISO(false))
        require(policy(exposure).automaticAperture && !policy(exposure).automaticISO,
                "S fixed ISO must use an available automatic aperture")
        let manualS = try policy(exposure).applying(.automaticAperture(false))
        require(policy(manualS).isManualShutterPriority && !policy(manualS).canAdjustExposureBias && manualS.mode == .shutterPriority,
                "Explicitly fully fixed S must preserve mode and show neutral metering")
        exposure = try policy(exposure).applying(.automaticISO(true))
        exposure = try policy(exposure).applying(.automaticAperture(false))
        exposure = try policy(exposure).applying(.aperture(3.37))
        let fixedISOWithIris = try policy(exposure).applying(.automaticISO(false))
        require(fixedISOWithIris.mode == .shutterPriority && policy(fixedISOWithIris).automaticAperture,
                "S fixed ISO must free supported iris without silently switching to M")
        var noFixedISO = capabilities
        noFixedISO.exposureSupport.aperturePriorityFixedISO = false
        var limitedA = MobileCameraSettings(); limitedA.mode = .aperturePriority
        let limitedPolicy = MobileCameraExposurePolicy(settings: limitedA, capabilities: noFixedISO)
        require(!limitedPolicy.fixedISOAvailable && !limitedPolicy.canToggleISOAutomatic,
                "UI advertised an ISO tuple rejected by the active format")
        checks += 10
        var irisOnlyS = capabilities
        irisOnlyS.exposureSupport.shutterPriorityAutoApertureAutoISO = false
        irisOnlyS.exposureSupport.shutterPriorityFixedApertureAutoISO = false
        let supportedS = try MobileCameraExposurePolicy(settings: manual, capabilities: irisOnlyS).applying(.mode(.shutterPriority))
        require(supportedS.automaticAperture && !supportedS.automaticISO && supportedS.mode == .shutterPriority,
                "S must select a supported native auto-aperture/fixed-ISO tuple when it is the only available freedom")
        checks += 1

        let zoomDevices: [MobileCameraZoomDevice] = [
            .init(id: "ultra", displayFactor: 0.5, isMain: false),
            .init(id: "wide", displayFactor: 1, isMain: true, secondaryNativeFactors: [2], canUseNativeZoom: true)
        ]
        let bayerZooms = MobileCameraZoom.options(devices: zoomDevices, format: .bayer)
        let proZooms = MobileCameraZoom.options(devices: zoomDevices, format: .appleProRAW)
        require(bayerZooms.map(\.displayFactor) == [0.5, 1, 2], "Dual-lens rail invented or omitted device/calibrated presets")
        require(bayerZooms.allSatisfy { $0.nativeZoomFactor == 1 }, "Bayer used forbidden digital hardware zoom")
        require(bayerZooms.last?.framingZoomFactor == 2 && proZooms.last?.nativeZoomFactor == 2 && proZooms.last?.framingZoomFactor == 1,
                "Bayer framing or ProRAW native crop was misrepresented/doubled")
        require(bayerZooms.map(\.id) == proZooms.map(\.id), "RAW format switch silently changed selected field of view")
        let single = MobileCameraZoom.options(devices: [.init(id: "single", displayFactor: 1, isMain: true)], format: .bayer)
        require(single.map(\.displayFactor) == [1, 2], "Single-camera device advertised non-existent ultra/tele presets")
        let tele = MobileCameraZoom.options(devices: zoomDevices + [.init(id: "tele", displayFactor: 3, isMain: false)], format: .bayer)
        require(tele.last?.displayFactor == 3 && tele.last?.lensID == "tele" && tele.last?.framingZoomFactor == 1,
                "Real tele calibration was replaced by a hardcoded model multiplier")
        checks += 6

        let calibrated = MobileCameraZoom.calibratedDisplayFactors(nativeFactors: [1, 2, 8], wideIndex: 1, displayMultiplier: 0.45)
        require(calibrated == [0.5, 1, 4], "Display calibration must normalize physical Main to 1x even if raw display API yields 0.9x")
        let calibratedRail = MobileCameraZoom.options(devices: [
            .init(id: "ultra", displayFactor: calibrated[0], isMain: false, secondaryNativeFactors: [1.7837837934]),
            .init(id: "wide", displayFactor: calibrated[1], isMain: true, secondaryNativeFactors: [2]),
            .init(id: "tele", displayFactor: calibrated[2], isMain: false, secondaryNativeFactors: [2])
        ], format: .bayer)
        require(calibratedRail.map(\.displayFactor) == [0.5, 1, 2, 4, 8] && !calibratedRail.contains(where: { $0.title == "0.9×" }),
                "Derived ultra-wide 0.9x must be removed without deleting Main1x/2x or real tele presets")
        require(!MobileCameraZoom.shouldOffer(displayFactor: 0.8918918967, isPhysicalBase: false),
                "Retained fallback resurrected the removed 0.9x preset")
        var aBeforeSwitch = MobileCameraSettings()
        aBeforeSwitch.mode = .aperturePriority; aBeforeSwitch.whiteBalanceAuto = false
        aBeforeSwitch.whiteBalanceSelection = .fluorescent; aBeforeSwitch.whiteBalanceTemperature = 4_000; aBeforeSwitch.whiteBalanceTint = 10
        let fixedSwitch = MobileCameraExposurePolicy.settingsAfterLensChange(aBeforeSwitch, capabilities: fixedLens)
        require(fixedSwitch.mode == .auto && !fixedSwitch.whiteBalanceAuto && fixedSwitch.whiteBalanceSelection == .fluorescent &&
                fixedSwitch.whiteBalanceTemperature == 4_000 && fixedSwitch.whiteBalanceTint == 10,
                "A to fixed lens must switch AUTO while preserving the requested WB pair/preset")
        require(MobileCameraExposurePolicy.settingsAfterLensChange(aBeforeSwitch, capabilities: capabilities).mode == .aperturePriority,
                "A on the same variable physical lens must survive a framing-only zoom")
        var fallback = capabilities
        fallback.exposureSupport.aperturePriorityFixedISONative = false
        fallback.exposureSupport.shutterPriorityAutoApertureFixedISONative = false
        fallback.exposureSupport.aperturePriorityMeteredShutter = true
        fallback.exposureSupport.shutterPriorityMeteredAperture = true
        let fallbackPolicy = MobileCameraExposurePolicy(settings: aBeforeSwitch, capabilities: fallback)
        let lockedA = try fallbackPolicy.applying(.automaticISO(false))
        require(!lockedA.automaticISO && MobileCameraExposurePolicy(settings: lockedA, capabilities: fallback).automaticShutter &&
                !fallback.exposureSupport.aperturePriorityFixedISONative && fallback.exposureSupport.aperturePriorityMeteredShutter,
                "Software A shutter ownership must remain distinguishable from unsupported native priority")
        checks += 6

        let currentWB = MobileCameraWhiteBalanceValues(temperature: 4_000, tint: 10)
        require(MobileCameraWhiteBalanceValues.enteringManual(from: currentWB, automatic: true,
            measured: .init(temperature: 4_875, tint: -7.5)) == .init(temperature: 4_875, tint: -7.5),
            "AWB to manual must inherit the measured pair")
        require(MobileCameraWhiteBalanceValues.enteringManual(from: currentWB, automatic: false,
            measured: .init(temperature: 5_500, tint: 0)) == currentWB,
            "Preset to manual must preserve its requested pair instead of stale hardware readings")
        for measured: MobileCameraWhiteBalanceValues? in [nil, .init(temperature: .nan, tint: 4), .init(temperature: 4_875, tint: .nan)] {
            require(MobileCameraWhiteBalanceValues.enteringManual(from: currentWB, automatic: true, measured: measured) == currentWB,
                    "Missing/nonfinite WB must fall back as one pair")
            checks += 1
        }
        let wbBytes = try JSONEncoder().encode(aBeforeSwitch)
        let wbDecoded = try JSONDecoder().decode(MobileCameraSettings.self, from: wbBytes)
        require(wbDecoded.whiteBalanceSelection == .fluorescent && wbDecoded.whiteBalanceTemperature == 4_000 && wbDecoded.whiteBalanceTint == 10,
                "Preset selection and parameter pair did not survive settings serialization")
        var legacyWB = try JSONSerialization.jsonObject(with: wbBytes) as! [String: Any]
        legacyWB.removeValue(forKey: "whiteBalanceSelection")
        let legacyWBDecoded = try JSONDecoder().decode(MobileCameraSettings.self, from: JSONSerialization.data(withJSONObject: legacyWB))
        require(legacyWBDecoded.whiteBalanceSelection == nil && !legacyWBDecoded.whiteBalanceAuto &&
                legacyWBDecoded.whiteBalanceTemperature == 4_000 && legacyWBDecoded.whiteBalanceTint == 10,
                "Legacy WB preferences were overwritten by the new preset selector")
        checks += 4

        var descriptorBefore = MobileCameraSettings()
        descriptorBefore.mode = .manual; descriptorBefore.automaticISO = false; descriptorBefore.automaticAperture = false
        descriptorBefore.whiteBalanceAuto = false; descriptorBefore.whiteBalanceTemperature = 4_000; descriptorBefore.whiteBalanceTint = 10
        descriptorBefore.rawFormat = .bayer; descriptorBefore.photoDimensionsID = small.id
        var descriptorAfter = descriptorBefore
        descriptorAfter.rawFormat = .appleProRAW
        let rawChange = MobileCameraSettingsChangePlan(previous: descriptorBefore, next: descriptorAfter)
        require(!rawChange.applyExposure && !rawChange.applyWhiteBalance && rawChange.captureDescriptorChanged,
                "RAW-only selection must not replay unchanged manual exposure or WB setters")
        descriptorAfter.photoDimensionsID = large.id
        let sizeChange = MobileCameraSettingsChangePlan(previous: descriptorBefore, next: descriptorAfter)
        require(!sizeChange.applyExposure && !sizeChange.applyWhiteBalance,
                "Photo dimensions change must not restart AE/WB")
        let forced = MobileCameraSettingsChangePlan(previous: descriptorBefore, next: descriptorAfter, forceNative: true)
        require(forced.applyExposure && forced.applyWhiteBalance, "Start/lens recovery must still support forced native parameter synchronization")
        var wbDraft = descriptorAfter; wbDraft.whiteBalanceTint = -7.5
        let combined = MobileCameraSettingsChangePlan(previous: descriptorBefore, next: wbDraft)
        require(!combined.applyExposure && combined.applyWhiteBalance, "A format choice dropped an unapplied WB draft")
        require(MobileCameraCaptureSelection.dimensionsID(currentID: small.id, supported: [large, small], rememberedID: nil) == small.id,
                "First Bayer12 to ProRAW must preserve supported12MP")
        require(MobileCameraCaptureSelection.dimensionsID(currentID: small.id, supported: [large, small], rememberedID: large.id) == large.id,
                "Explicit per-format ProRAW48 preference was ignored")
        require(MobileCameraCaptureSelection.dimensionsID(currentID: large.id, supported: [small], rememberedID: "removed") == small.id,
                "Unsupported format dimension must fall back to the smallest legal native request")
        var pending = MobileCameraSettingsIntentQueue()
        pending.enqueue(descriptorBefore)
        let firstIntent = pending.takeLatest()!
        pending.enqueue(descriptorAfter)
        pending.enqueue(wbDraft)
        let latestIntent = pending.takeLatest()!
        require(firstIntent.version == 1 && latestIntent.version == 3 && latestIntent.settings == wbDraft && pending.coalescedCount == 1,
                "Concurrent settings requests lost the newest draft or replayed an obsolete pending selection")
        require(pending.takeLatest() == nil, "Settings worker replayed a drained request")
        pending.enqueue(descriptorBefore); pending.discardPending()
        require(pending.takeLatest() == nil, "Stopped camera retained pending settings work")
        checks += 10

        require(MobileCameraWhiteBalanceGainValidation.accepts(red: 1, green: 1, blue: 1, maximum: 1),
                "WB gain validator rejected the exact minimum boundary")
        require(MobileCameraWhiteBalanceGainValidation.accepts(red: 4, green: 2, blue: 1, maximum: 4),
                "WB gain validator rejected a valid device readback")
        checks += 2
        for invalid: Float in [0, -1, 0.999, .nan, .infinity, -.infinity, 4.001] {
            for (red, green, blue): (Float, Float, Float) in [(invalid, 1, 1), (1, invalid, 1), (1, 1, invalid)] {
                require(!MobileCameraWhiteBalanceGainValidation.accepts(red: red, green: green, blue: blue, maximum: 4),
                        "Unsupported WB gain reached the Objective-C conversion boundary")
                checks += 1
            }
        }
        for invalidMaximum: Float in [0, -1, 0.999, .nan, .infinity, -.infinity] {
            require(!MobileCameraWhiteBalanceGainValidation.accepts(red: 1, green: 1, blue: 1, maximum: invalidMaximum),
                    "Invalid WB maximum reached the native converter or range constructor")
            checks += 1
        }

        // Logical route policy: rear stays RAW, ordinary front prefers real RAW
        // and only falls back to an honestly labelled JPEG, while the Duo's
        // injected front policy always records JPEG.
        require(MobileCameraRoutePolicy.rawWhenAvailable.route(position: .rear,
            availableRAWFormats: [.bayer], jpegAvailable: true)?.sourceFormat == .raw,
            "Rear route lost RAW when JPEG was also available")
        require(MobileCameraRoutePolicy.rawWhenAvailable.route(position: .rear,
            availableRAWFormats: [], jpegAvailable: true) == nil,
            "Rear route silently fell back to JPEG")
        require(MobileCameraRoutePolicy.rawWhenAvailable.route(position: .front,
            availableRAWFormats: [.bayer, .appleProRAW], jpegAvailable: true)?.sourceFormat == .raw,
            "Ordinary front ignored an available AVFoundation RAW format")
        require(MobileCameraRoutePolicy.rawWhenAvailable.route(position: .front,
            availableRAWFormats: [.appleProRAW], jpegAvailable: true)?.sourceFormat == .raw,
            "Ordinary front ignored ProRAW when it was the offered RAW format")
        let frontJPEG = MobileCameraRoutePolicy.rawWhenAvailable.route(position: .front,
            availableRAWFormats: [], jpegAvailable: true)
        require(frontJPEG?.sourceFormat == .jpeg && frontJPEG?.isRAW == false,
                "Ordinary front without RAW was not represented as JPEG")
        require(MobileCameraRoutePolicy.jpegFront.route(position: .front,
            availableRAWFormats: [.bayer, .appleProRAW], jpegAvailable: true)?.sourceFormat == .jpeg,
            "Duo logical front policy did not force JPEG")
        require(MobileCameraRoutePolicy.jpegFront.route(position: .rear,
            availableRAWFormats: [.bayer], jpegAvailable: true)?.sourceFormat == .raw,
            "Duo rear policy did not retain RAW")
        require(MobileCameraRoutePolicy.jpegFront.route(position: .front,
            availableRAWFormats: [], jpegAvailable: false) == nil,
            "A front route was invented without a physical supported format")
        require(MobileCaptureSourceFormat.raw.fileExtension == "dng" && MobileCaptureSourceFormat.raw.isRAW &&
                MobileCaptureSourceFormat.jpeg.fileExtension == "jpg" && !MobileCaptureSourceFormat.jpeg.isRAW,
                "Capture source formats have incorrect container semantics")
        checks += 8

        var remembered = MobileCameraSettings()
        remembered.mode = .manual
        remembered.automaticISO = false
        remembered.automaticAperture = false
        remembered.shutterSeconds = 1.0 / 30
        remembered.iso = 800
        remembered.flash = .on
        remembered.whiteBalanceAuto = false
        remembered.whiteBalanceTemperature = 4_200
        remembered.whiteBalanceTint = 7
        remembered.rawFormat = .appleProRAW
        remembered.photoDimensionsID = large.id
        remembered.exposureBias = 0.7
        let reset = MobileCameraStartupPolicy.applied(remembered, remember: false)
        require(reset.mode == .auto && reset.automaticISO && reset.automaticAperture && reset.flash == .off,
                "default camera startup did not force AUTO, automatic ISO/aperture and flash off")
        require(reset.shutterSeconds == remembered.shutterSeconds && reset.iso == remembered.iso &&
                reset.exposureBias == remembered.exposureBias &&
                reset.whiteBalanceAuto == remembered.whiteBalanceAuto &&
                reset.whiteBalanceTemperature == remembered.whiteBalanceTemperature &&
                reset.whiteBalanceTint == remembered.whiteBalanceTint &&
                reset.rawFormat == remembered.rawFormat &&
                reset.photoDimensionsID == remembered.photoDimensionsID,
                "default camera startup discarded remembered lens-format/WB/manual values")
        require(MobileCameraStartupPolicy.applied(remembered, remember: true) == remembered,
                "remember camera startup changed the saved settings")
        checks += 3

        let suite = "FilmSim.CameraCoreRegression.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        require(MobileCapturePreferences.load(store: defaults).saveOriginalsToPhotos, "camera originals should default on")
        require(!MobileCapturePreferences.load(store: defaults).rememberCameraSettings,
                "remember camera settings should default off")
        MobileCapturePreferences(saveOriginalsToPhotos: false).save(store: defaults)
        require(!MobileCapturePreferences.load(store: defaults).saveOriginalsToPhotos, "explicit off must survive reload")
        let snapshot = MobileCapturePreferences.load(store: defaults).saveOriginalsToPhotos
        MobileCapturePreferences(saveOriginalsToPhotos: true).save(store: defaults)
        require(!snapshot, "a submitted capture must retain its own Photos intent")
        for malformed: Any in ["false", "true", 0, 1, 2, [true], Data([1])] {
            defaults.set(malformed, forKey: MobileCapturePreferences.saveOriginalsKey)
            require(MobileCapturePreferences.load(store: defaults).saveOriginalsToPhotos,
                    "malformed/non-boolean preference must use the safe product default")
        }
        defaults.set(false, forKey: "FilmSim.export.saveToPhotos")
        defaults.removeObject(forKey: MobileCapturePreferences.saveOriginalsKey)
        require(MobileCapturePreferences.load(store: defaults).saveOriginalsToPhotos,
                "export preferences must not change camera-original saving")
        MobileCapturePreferences(rememberCameraSettings: true).save(store: defaults)
        require(MobileCapturePreferences.load(store: defaults).rememberCameraSettings,
                "enabled remember-camera-settings did not survive reload")
        for malformed: Any in ["false", "true", 0, 1, 2, [true], Data([1])] {
            defaults.set(malformed, forKey: MobileCapturePreferences.rememberCameraSettingsKey)
            require(!MobileCapturePreferences.load(store: defaults).rememberCameraSettings,
                    "malformed remember-camera-settings did not default off")
        }
        defaults.removeObject(forKey: MobileCapturePreferences.rememberCameraSettingsKey)
        require(!MobileCapturePreferences.load(store: defaults).rememberCameraSettings,
                "removed remember-camera-settings did not default off")
        checks += 9

        // Camera guides: the three switches share one preference record and
        // default off, and malformed values keep the documented default.
        require(!MobileCapturePreferences.load(store: defaults).showsGrid &&
                !MobileCapturePreferences.load(store: defaults).showsLevel &&
                !MobileCapturePreferences.load(store: defaults).showsHistogram,
                "camera guides must default off")
        MobileCapturePreferences(showsGrid: true, showsLevel: true, showsHistogram: true).save(store: defaults)
        let guides = MobileCapturePreferences.load(store: defaults)
        require(guides.showsGrid && guides.showsLevel && guides.showsHistogram,
                "enabled camera guides did not survive reload")
        require(guides.saveOriginalsToPhotos && !guides.rememberCameraSettings,
                "saving camera guides changed unrelated camera preferences")
        for key in [MobileCapturePreferences.showsGridKey, MobileCapturePreferences.showsLevelKey,
                    MobileCapturePreferences.showsHistogramKey] {
            for malformed: Any in ["false", "true", 0, 1, 2, [true], Data([1])] {
                defaults.set(malformed, forKey: key)
                let loaded = MobileCapturePreferences.load(store: defaults)
                let value = key == MobileCapturePreferences.showsGridKey ? loaded.showsGrid
                    : (key == MobileCapturePreferences.showsLevelKey ? loaded.showsLevel : loaded.showsHistogram)
                require(!value, "malformed camera guide preference did not default off")
            }
            defaults.removeObject(forKey: key)
        }
        checks += 5

        // A padded BGRA row proves the sampler uses bytesPerRow rather than a
        // tightly packed assumption. All four channels advance once per sample.
        let histogramWidth = 64, histogramHeight = 48, histogramRowBytes = histogramWidth * 4 + 16
        var pixels = [UInt8](repeating: 0, count: histogramRowBytes * histogramHeight)
        for y in 0..<histogramHeight {
            for x in 0..<histogramWidth {
                let offset = y * histogramRowBytes + x * 4
                pixels[offset] = 10       // B
                pixels[offset + 1] = 20   // G
                pixels[offset + 2] = 30   // R
                pixels[offset + 3] = 255
            }
        }
        let live = pixels.withUnsafeBufferPointer { buffer in
            MobileCameraHistogramSampler.histogram(baseAddress: buffer.baseAddress!,
                rowBytes: histogramRowBytes, width: histogramWidth, height: histogramHeight)
        }
        require(live != nil, "uniform BGRA buffer must produce a live histogram")
        let histogram = live!
        require(histogram.sampleCount == histogramWidth * histogramHeight,
                "sampler skipped pixels of a buffer smaller than its sampling cap")
        require(histogram.bins.reduce(0) { $0 + Int($1) } == histogram.sampleCount * 4,
                "every sample must increment exactly one bin per channel")
        require(histogram.red[30 >> 2] == UInt32(histogram.sampleCount) &&
                histogram.bins[MobileCameraLiveHistogram.binCount + (20 >> 2)] == UInt32(histogram.sampleCount) &&
                histogram.bins[2 * MobileCameraLiveHistogram.binCount + (10 >> 2)] == UInt32(histogram.sampleCount),
                "RGB bins were assigned to the wrong channel")
        let luma = (54 * 30 + 183 * 20 + 19 * 10) >> 8
        require(histogram.bins[3 * MobileCameraLiveHistogram.binCount + (luma >> 2)] == UInt32(histogram.sampleCount),
                "Rec.709 luma bin does not match the sampled color")
        require(histogram.maximumBin == UInt32(histogram.sampleCount),
                "histogram drawing scale should use the tallest channel")
        require(MobileCameraHistogramSampler.histogram(baseAddress: pixels.withUnsafeBufferPointer { $0.baseAddress! },
                    rowBytes: histogramWidth * 4 - 1, width: histogramWidth, height: histogramHeight) == nil &&
                MobileCameraHistogramSampler.histogram(baseAddress: pixels.withUnsafeBufferPointer { $0.baseAddress! },
                    rowBytes: histogramRowBytes, width: 0, height: histogramHeight) == nil,
                "invalid pixel buffers must not fabricate a histogram")
        require(MobileCameraLiveHistogram(bins: [1, 2, 3], sampleCount: 1) == nil,
                "histogram must reject a truncated bin record")
        require(MobileCameraLiveHistogram(bins: [UInt32](repeating: 0, count: MobileCameraLiveHistogram.binTotal),
                    sampleCount: 1) == nil,
                "histogram must reject an all-zero record")
        // The viewfinder's framing zoom crops the center of the sensor. The
        // histogram must sample the same visible center instead of the full FOV.
        var centered = [UInt8](repeating: 0, count: histogramRowBytes * histogramHeight)
        for y in 12..<36 {
            for x in 16..<48 {
                let offset = y * histogramRowBytes + x * 4
                centered[offset] = 0       // B
                centered[offset + 1] = 0   // G
                centered[offset + 2] = 255 // R
                centered[offset + 3] = 255
            }
        }
        func sampleCenter(_ fraction: Double) -> MobileCameraLiveHistogram? {
            centered.withUnsafeBufferPointer { buffer in
                MobileCameraHistogramSampler.histogram(baseAddress: buffer.baseAddress!,
                    rowBytes: histogramRowBytes, width: histogramWidth, height: histogramHeight,
                    cropFraction: fraction)
            }
        }
        let fullFrame = sampleCenter(1)
        let centerCrop = sampleCenter(0.5)
        require(fullFrame?.sampleCount == histogramWidth * histogramHeight &&
                fullFrame?.red[255 >> 2] == 768,
                "full-frame sampling must include the wider field of view")
        require(centerCrop?.sampleCount == 768 &&
                centerCrop?.red[255 >> 2] == UInt32(centerCrop!.sampleCount) &&
                centerCrop?.red[0] == 0 &&
                centerCrop?.bins[3 * MobileCameraLiveHistogram.binCount] == 0,
                "framing-crop sampling must ignore pixels outside the centered viewfinder")
        require(sampleCenter(2)?.sampleCount == histogramWidth * histogramHeight &&
                sampleCenter(0)?.sampleCount == 6,
                "crop fraction must clamp into a small valid center window")
        // The 64×48 buffer above always samples every pixel; exercise the
        // sparse stepping path with a buffer whose short side yields step 2.
        let largeWidth = 400, largeHeight = 200, largeRowBytes = largeWidth * 4
        var largePixels = [UInt8](repeating: 0, count: largeRowBytes * largeHeight)
        for index in stride(from: 0, to: largePixels.count, by: 4) {
            largePixels[index] = 120; largePixels[index + 1] = 80
            largePixels[index + 2] = 40; largePixels[index + 3] = 255
        }
        let stepped = largePixels.withUnsafeBufferPointer { buffer in
            MobileCameraHistogramSampler.histogram(baseAddress: buffer.baseAddress!,
                rowBytes: largeRowBytes, width: largeWidth, height: largeHeight)
        }
        require(stepped?.sampleCount == 20_000 &&
                stepped?.red[40 >> 2] == 20_000 &&
                stepped?.bins[MobileCameraLiveHistogram.binCount + (80 >> 2)] == 20_000,
                "sparse sampling with step > 1 must keep a uniform grid and channel bins")
        checks += 11

        // Level math: positive roll is a clockwise horizon. The same gravity
        // sample must read level after a +90/180 degree window rotation.
        let level = MobileCameraLevelGuide.rollDegrees(gravityX: 0, gravityY: -1, gravityZ: 0,
                                                       windowRotationDegrees: 0)
        require(level != nil && abs(level!) < 1e-9, "portrait level gravity must be a level horizon")
        let rolled = MobileCameraLevelGuide.rollDegrees(gravityX: sin(20 * .pi / 180),
                                                        gravityY: -cos(20 * .pi / 180), gravityZ: 0,
                                                        windowRotationDegrees: 0)
        require(rolled != nil && abs(rolled! - 20) < 1e-9,
                "clockwise device roll must produce a positive horizon roll")
        require(MobileCameraLevelGuide.isLevel(0.5) && !MobileCameraLevelGuide.isLevel(0.7),
                "level tolerance boundary moved")
        require(MobileCameraLevelGuide.isLevel(180) && MobileCameraLevelGuide.isLevel(-179.8) &&
                !MobileCameraLevelGuide.isLevel(90) && !MobileCameraLevelGuide.isLevel(.infinity),
                "upside-down and vertical horizons must use the undirected line tolerance")
        let landscapeLevel = MobileCameraLevelGuide.rollDegrees(gravityX: -1, gravityY: 0, gravityZ: 0,
                                                                windowRotationDegrees: 90)
        let landscapeRolled = MobileCameraLevelGuide.rollDegrees(gravityX: 1, gravityY: 0, gravityZ: 0,
                                                                 windowRotationDegrees: -90)
        require(landscapeLevel != nil && abs(landscapeLevel!) < 1e-9 &&
                landscapeRolled != nil && abs(landscapeRolled!) < 1e-9,
                "native landscape windows must read level from the sideways gravity sample")
        let upsideDown = MobileCameraLevelGuide.rollDegrees(gravityX: 0, gravityY: 1, gravityZ: 0,
                                                            windowRotationDegrees: 180)
        require(upsideDown != nil && abs(upsideDown!) < 1e-9,
                "upside-down portrait window must read level from reversed gravity")
        require(MobileCameraLevelGuide.rollDegrees(gravityX: 0, gravityY: 0, gravityZ: -1,
                                                   windowRotationDegrees: 0) == nil,
                "a flat screen must hide the horizon guide")
        require(MobileCameraLevelGuide.rollDegrees(gravityX: .nan, gravityY: -1, gravityZ: 0,
                                                   windowRotationDegrees: 0) == nil,
                "invalid motion samples must not move the horizon guide")
        let mirrored = MobileCameraLevelGuide.rollDegrees(gravityX: sin(-30 * .pi / 180),
                                                          gravityY: -cos(-30 * .pi / 180), gravityZ: 0,
                                                          windowRotationDegrees: 0)
        require(mirrored != nil && abs(mirrored! + 30) < 1e-9,
                "counter-clockwise device roll must produce a negative horizon roll")
        checks += 8

        // The browsing frame: a compact phone locks its window to portrait and
        // rotates its chrome, so a level landscape pose rolls ±90° in window
        // coordinates. The gold state and spoken angle must use the viewing
        // frame, not the raw window roll.
        let compactLandscape = MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: -90,
                                                                         viewingRotationDegrees: 90)
        let compactLandscapeOff = MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: -88,
                                                                            viewingRotationDegrees: 90)
        let compactOtherSide = MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: 90,
                                                                         viewingRotationDegrees: -90)
        require(compactLandscape != nil && abs(compactLandscape!) < 1e-9 &&
                MobileCameraLevelGuide.isLevel(compactLandscape!) &&
                compactLandscapeOff != nil && abs(compactLandscapeOff! - 2) < 1e-9 &&
                !MobileCameraLevelGuide.isLevel(compactLandscapeOff!) &&
                compactOtherSide != nil && abs(compactOtherSide!) < 1e-9,
                "compact landscape level must use the rotated viewing frame")
        require(MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: 180, viewingRotationDegrees: 0) == 0 &&
                MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: 170, viewingRotationDegrees: 0) == -10 &&
                MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: -170, viewingRotationDegrees: 0) == 10 &&
                MobileCameraLevelGuide.viewingRollDegrees(rollDegrees: .nan, viewingRotationDegrees: 0) == nil,
                "viewing roll folding must stay in the undirected (-90, 90] range")
        let wrappedSmoothing = MobileCameraLevelGuide.smoothedRollDegrees(previous: 179, sample: -179)
        require(wrappedSmoothing != nil && abs(wrappedSmoothing! - 179.7) < 1e-9,
                "smoothed roll must take the short arc across ±180° instead of sweeping through zero")
        require(MobileCameraLevelGuide.smoothedRollDegrees(previous: nil, sample: 10) == 10 &&
                MobileCameraLevelGuide.smoothedRollDegrees(previous: 10, sample: .nan) == nil,
                "smoothed roll must seed and reject invalid samples")
        checks += 3
        print("Camera core regression passed: \(checks) scenarios; metering signs, convergence, bounds, modes, WB, flash, Photos preferences and live guides")
    }
}

private final class MobileCameraCoreSubmissionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func increment() { lock.lock(); value += 1; lock.unlock() }
}
