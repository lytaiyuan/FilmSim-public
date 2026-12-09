import Foundation

/// The real container of a camera original. RAW keeps the DNG decode path;
/// JPEG is a first-class preserved source, never relabelled as RAW.
///
/// This lives outside `MobileCameraCaptureFraming` so Foundation-only storage
/// gates can compile the capture record without the edit/frame model stack.
enum MobileCaptureSourceFormat: String, Codable, CaseIterable, Sendable {
    case raw
    case jpeg

    var isRAW: Bool { self == .raw }
    var fileExtension: String { self == .raw ? "dng" : "jpg" }
    var displayName: String { self == .raw ? "RAW" : "JPEG" }
}
