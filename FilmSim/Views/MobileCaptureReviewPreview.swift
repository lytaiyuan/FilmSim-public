import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Owns the one bounded review-preview decode. The confirmation action cancels
/// and awaits it before the library commit starts its own RAW thumbnail decode,
/// so a large DNG is never decoded twice concurrently. The preview is still only
/// a display derivative and never touches the original bytes.
@MainActor
final class MobileCaptureReviewPreviewWork {
    private var task: Task<Data, Error>?
    private var generation: UInt64 = 0

    func start(url: URL, framingZoomFactor: Double?) -> (task: Task<Data, Error>, generation: UInt64) {
        task?.cancel()
        generation &+= 1
        let worker = Task.detached(priority: .userInitiated) {
            try Self.previewData(url, framingZoomFactor: framingZoomFactor)
        }
        task = worker
        return (worker, generation)
    }

    func finish(generation: UInt64) {
        if self.generation == generation { task = nil }
    }

    /// Cancel the in-flight preview and wait for the ImageIO call to unwind.
    /// ImageIO cannot be interrupted mid-decode, so awaiting is what keeps the
    /// save path from starting a second full RAW decode concurrently.
    func cancelAndWait() async {
        let current = task
        task = nil
        generation &+= 1
        current?.cancel()
        _ = try? await current?.value
    }

    /// Crop the already-bounded actual still proxy with the same centered
    /// framing crop as the ImageIO fallback. The centered crop commutes with
    /// EXIF orientation, so the proxy stays unrotated and UIImage applies that
    /// orientation exactly once. No encode or file IO is performed.
    nonisolated static func nativeImage(
        _ preview: MobileCaptureNativePreview,
        framingZoomFactor: Double?
    ) -> UIImage? {
        guard preview.image.width > 0, preview.image.height > 0,
              max(preview.image.width, preview.image.height) <= MobileCaptureNativePreview.maximumDimension else {
            return nil
        }
        let crop = MobileCameraCaptureFraming.normalizedCrop(framingZoomFactor: framingZoomFactor)
        let display: CGImage
        if crop.width < 1 {
            let width = CGFloat(preview.image.width)
            let height = CGFloat(preview.image.height)
            let pixels = CGRect(x: crop.minX * width, y: crop.minY * height,
                                width: crop.width * width, height: crop.height * height).integral
            guard pixels.width >= 1, pixels.height >= 1,
                  let framed = preview.image.cropping(to: pixels) else { return nil }
            display = framed
        } else {
            display = preview.image
        }
        return UIImage(cgImage: display, scale: 1, orientation: UIImage.Orientation(preview.orientation))
    }

    nonisolated private static func previewData(_ url: URL, framingZoomFactor: Double?) throws -> Data {
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              max(thumbnail.width, thumbnail.height) <= 1_600 else {
            throw MobileFailure.message("无法生成原片预览。")
        }
        try Task.checkCancellation()
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MobileFailure.message("无法生成原片预览。")
        }
        let crop = MobileCameraCaptureFraming.normalizedCrop(framingZoomFactor: framingZoomFactor)
        let display: CGImage
        if crop.width < 1 {
            let pixels = CGRect(x: crop.minX * CGFloat(thumbnail.width), y: crop.minY * CGFloat(thumbnail.height),
                                width: crop.width * CGFloat(thumbnail.width), height: crop.height * CGFloat(thumbnail.height))
            guard let framed = thumbnail.cropping(to: pixels.integral) else { throw MobileFailure.message("无法读取取景裁切预览。") }
            display = framed
        } else { display = thumbnail }
        CGImageDestinationAddImage(destination, display, [
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyOrientation: 1
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message("无法生成原片预览。") }
        return bytes as Data
    }
}

/// A bounded display derivative of the frozen source. It is never an editor input
/// and never replaces or rewrites the captured original. When the accepted shot
/// carries a native proxy, that actual same-shot image is preferred; the ImageIO
/// path remains the fallback for simulator and recovered staged sources.
@MainActor
struct MobileCaptureReviewPreview: View {
    let capture: MobileStagedCapture
    let nativePreview: MobileCaptureNativePreview?
    let work: MobileCaptureReviewPreviewWork
    @Environment(\.mobileCameraControlRotation) private var rotation
    @State private var image: UIImage?
    @State private var message: String?
    @State private var reload = 0

    var body: some View {
        ZStack {
            Color.black
            if let image {
                GeometryReader { geometry in
                    // EXIF is already normalized. Compensate only this display
                    // for the camera's portrait-locked window, just like its UI.
                    let swapsAxes = abs(rotation.degrees.truncatingRemainder(dividingBy: 180)) == 90
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: swapsAxes ? geometry.size.height : geometry.size.width,
                               height: swapsAxes ? geometry.size.width : geometry.size.height)
                        .rotationEffect(rotation)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .accessibilityLabel(capture.metadata.sourceFormat == .jpeg ? "已拍摄的 JPEG 原片" : "已拍摄的 DNG 原片")
                }
            } else if let message {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 26))
                    Text(message).font(.system(size: 12)).multilineTextAlignment(.center)
                    Button("重试预览") { reload += 1 }.frame(minWidth: 88, minHeight: 44)
                        .accessibilityIdentifier("camera-review-preview-retry")
                }.padding(24).frame(maxWidth: 240).foregroundStyle(MobileTheme.secondary)
                    .mobileCameraRotatingContent()
            } else {
                ProgressView("正在读取原片预览").font(.system(size: 12)).tint(.white)
                    .mobileCameraRotatingContent()
            }
        }
        .clipped()
        .accessibilityIdentifier("camera-review-preview")
        .task(id: "\(capture.id)-\(reload)") {
            image = nil; message = nil
            // A proxy that does not own this exact accepted UUID is never used.
            let sameShot = nativePreview.flatMap { $0.captureID == capture.id ? $0 : nil }
            if let sameShot,
               let nativeImage = MobileCaptureReviewPreviewWork.nativeImage(
                   sameShot, framingZoomFactor: capture.metadata.framingZoomFactor) {
                image = nativeImage
                return
            }
            // Missing/wrong-UUID/oversized/crop-failed native data falls back to
            // the existing bounded ImageIO derivative.
            let started = work.start(url: capture.fileURL,
                                     framingZoomFactor: capture.metadata.framingZoomFactor)
            defer { work.finish(generation: started.generation) }
            do {
                let bytes = try await withTaskCancellationHandler {
                    try await started.task.value
                } onCancel: { started.task.cancel() }
                try Task.checkCancellation()
                guard let result = UIImage(data: bytes) else { throw MobileFailure.message("无法读取原片预览。") }
                image = result
            } catch is CancellationError {
                // A retake, close or save cannot publish an older capture's derivative.
            } catch {
                guard !Task.isCancelled else { return }
                message = "暂时无法显示预览，原片仍已保留。请重试预览或分享原片。"
            }
        }
    }
}

private extension UIImage.Orientation {
    /// Semantically equivalent UIImage orientation for an EXIF orientation.
    init(_ orientation: CGImagePropertyOrientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        default: self = .up
        }
    }
}
