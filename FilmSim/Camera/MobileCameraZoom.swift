import Foundation

struct MobileCameraZoomOption: Identifiable, Equatable, Sendable {
    let id: String
    let displayFactor: Double
    let lensID: String
    let framingZoomFactor: Double
    let nativeZoomFactor: Double
    let detail: String?
    var title: String {
        let rounded = displayFactor.rounded()
        return (abs(displayFactor - rounded) < 0.03 ? String(Int(rounded)) : String(format: "%.1f", displayFactor)) + "×"
    }
}

/// Inputs come from virtual-device calibration and physical active formats.
/// A framing crop never changes the RAW raster or claims additional pixels.
struct MobileCameraZoomDevice: Sendable {
    let id: String
    let displayFactor: Double
    let isMain: Bool
    var secondaryNativeFactors: [Double] = []
    var canUseNativeZoom = false
}

enum MobileCameraZoom {
    static func calibratedDisplayFactors(nativeFactors: [Double], wideIndex: Int?, displayMultiplier: Double?) -> [Double] {
        let multiplier = displayMultiplier.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
        let displayed = nativeFactors.map { $0 * multiplier }
        guard let wideIndex, displayed.indices.contains(wideIndex), displayed[wideIndex] > 0 else { return displayed }
        return displayed.map { $0 / displayed[wideIndex] }
    }

    static func shouldOffer(displayFactor: Double, isPhysicalBase: Bool) -> Bool {
        guard displayFactor.isFinite, displayFactor > 0,
              (displayFactor * 10).rounded() != 9 else { return false }
        return isPhysicalBase || displayFactor >= 1
    }

    static func options(devices: [MobileCameraZoomDevice], format: MobileCameraRAWFormat) -> [MobileCameraZoomOption] {
        var result: [String: (priority: Int, option: MobileCameraZoomOption)] = [:]
        for device in devices where device.displayFactor.isFinite && device.displayFactor > 0 {
            // System native sensor modes provide additional useful presets.
            // The explicitly requested Main 2x framing also works on devices
            // without a secondary sensor mode, as a non-destructive crop.
            let factors = Set([1.0] + device.secondaryNativeFactors + (device.isMain ? [2.0] : []))
            for factor in factors where factor.isFinite && factor >= 1 && factor <= 16 {
                let display = device.displayFactor * factor
                guard shouldOffer(displayFactor: display, isPhysicalBase: factor == 1) else { continue }
                let id = String(format: "zoom-%.4f", locale: Locale(identifier: "en_US_POSIX"), display)
                let nativeSupported = factor == 1 || (format == .appleProRAW && device.canUseNativeZoom &&
                    device.secondaryNativeFactors.contains(where: { abs($0 - factor) < 0.001 }))
                let native = nativeSupported ? factor : 1
                let framing = nativeSupported ? 1 : factor
                let priority = factor == 1 ? 0 : (nativeSupported ? 1 : 2)
                let option = MobileCameraZoomOption(id: id, displayFactor: display, lensID: device.id,
                    framingZoomFactor: framing, nativeZoomFactor: native,
                    detail: framing > 1 ? "非破坏裁切取景；DNG 保留完整原始像素。" : nil)
                if result[id] == nil || priority < result[id]!.priority { result[id] = (priority, option) }
            }
        }
        return result.values.map(\.option).sorted { $0.displayFactor < $1.displayFactor }
    }
}
