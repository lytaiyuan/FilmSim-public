import Foundation

/// Exports the bytes the camera or importer stored: no decode, no develop, no
/// crop and no re-encode, so a RAW keeps its container and metadata and a
/// JPEG/HEIC keeps its original encoded bytes.
///
/// Photos accepts DNG (including ProRAW) and ordinary still formats. A RAW
/// container the system rejects stays in the app's exports with its original
/// name instead of being converted behind the user's back.
enum MobileOriginalExport {
    /// The name the user recognises. `filename` already came from the imported
    /// URL's last path component; the fallback covers old or repaired rows.
    static func filename(for photo: MobilePhoto) -> String {
        let display = (photo.filename as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return display.isEmpty ? photo.sourceURL.lastPathComponent : display
    }

    /// Keeps the user's own name and never overwrites an earlier file in the
    /// same run: `IMG_0001.DNG`, `IMG_0001-2.DNG`, ... The extension stays last
    /// so Photos and the share sheet still recognise the container.
    static func destination(in folder: URL, filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = folder.appendingPathComponent(filename)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = folder.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }

    /// Copies one stored original into the run's export folder. The source is
    /// read, never moved: the library keeps the only authoritative copy.
    @discardableResult
    static func copy(source: URL, filename: String, into folder: URL) throws -> URL {
        // A moved or externally deleted original is a library problem the user
        // can read, not a raw Cocoa error from the copy.
        let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard let values, values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
            throw MobileFailure.message("原片文件已缺失：\(filename)")
        }
        let target = destination(in: folder, filename: filename)
        guard source.standardizedFileURL != target.standardizedFileURL else { return target }
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}
