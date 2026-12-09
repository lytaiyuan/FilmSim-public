import Foundation
import CoreGraphics

/// A viewfinder selection over an unchanged camera original. Coordinates are
/// normalized in the EXIF-oriented image, shared by review and initial edits.
enum MobileCameraCaptureFraming {
    static func zoomFactor(_ value: Double?) -> Double {
        guard let value, value.isFinite, value > 1 else { return 1 }
        // Match the output geometry's minimum normalized crop dimension.
        return min(10_000, value)
    }

    static func normalizedCrop(framingZoomFactor: Double?) -> CGRect {
        let side = 1 / zoomFactor(framingZoomFactor)
        let origin = (1 - side) / 2
        return CGRect(x: origin, y: origin, width: side, height: side)
    }

    /// Called only when publishing a new capture record. Recovery must retain
    /// the existing edit instead of reapplying this camera default.
    static func initialEdit(framingZoomFactor: Double?) -> MobileEdit {
        let crop = normalizedCrop(framingZoomFactor: framingZoomFactor)
        var edit = MobileEdit()
        edit.cropX = crop.minX; edit.cropY = crop.minY
        edit.cropWidth = crop.width; edit.cropHeight = crop.height
        return edit
    }
}
