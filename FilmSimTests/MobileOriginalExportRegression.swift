// Isolated original-file export gate; no render engine, Photos or user library.
// python3 'Tools/check-original-export.py'
#if MOBILE_ORIGINAL_EXPORT_REGRESSION
import Foundation

private struct OriginalExportFailure: Error { let message: String }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw OriginalExportFailure(message: message) }
}

@main private enum MobileOriginalExportRegression {
    static func main() {
        do {
            try run()
            print("PASS original export: user filename, exact bytes, source retained, collisions separated, missing/empty sources refused")
        } catch {
            print("FAIL original export:", (error as? OriginalExportFailure)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilmSimOriginalExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Exports/run", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let firstBytes = Data((0..<4096).map { UInt8($0 % 251) })
        let secondBytes = Data((0..<3072).map { UInt8(($0 * 7) % 253) })
        let firstSource = root.appendingPathComponent("stored-1.dng")
        let secondSource = root.appendingPathComponent("stored-2.dng")
        try firstBytes.write(to: firstSource)
        try secondBytes.write(to: secondSource)

        let raw = MobilePhoto(id: UUID(), filename: "IMG_2450.DNG", relativeSource: "Originals/stored-1.dng",
                              width: 4032, height: 3024, isRAW: true)
        try require(MobileOriginalExport.filename(for: raw) == "IMG_2450.DNG",
                    "The original did not keep the user's filename")
        let first = try MobileOriginalExport.copy(source: firstSource,
                                                  filename: MobileOriginalExport.filename(for: raw), into: folder)
        try require(first.lastPathComponent == "IMG_2450.DNG",
                    "The first original was renamed: \(first.lastPathComponent)")
        try require(try Data(contentsOf: first) == firstBytes,
                    "The exported bytes differ from the stored original")
        try require(FileManager.default.fileExists(atPath: firstSource.path),
                    "Exporting moved or deleted the stored original")

        // A second photo may arrive with the same display name from another
        // folder; it must neither overwrite the first nor lose its own bytes.
        let second = try MobileOriginalExport.copy(source: secondSource, filename: "IMG_2450.DNG", into: folder)
        // Check the first file before the new name: a copy that reused the
        // name must be caught as an overwrite, not merely as a rename.
        try require(try Data(contentsOf: first) == firstBytes,
                    "The second copy overwrote the first original")
        try require(second.lastPathComponent == "IMG_2450-2.DNG",
                    "A name collision was not separated: \(second.lastPathComponent)")
        try require(try Data(contentsOf: second) == secondBytes,
                    "The separated copy has the wrong bytes")

        // A stored row without a display name falls back to the file on disk.
        let unnamed = MobilePhoto(id: UUID(), filename: "", relativeSource: "Originals/stored-1.dng",
                                  width: 1, height: 1, isRAW: true)
        try require(MobileOriginalExport.filename(for: unnamed) == "stored-1.dng",
                    "An empty display name did not fall back to the stored filename")

        // A missing or empty source is refused instead of exporting nothing.
        do {
            _ = try MobileOriginalExport.copy(source: root.appendingPathComponent("missing.arw"),
                                              filename: "DSC04984.ARW", into: folder)
            throw OriginalExportFailure(message: "A missing original was exported")
        } catch is MobileFailure {}
        let empty = root.appendingPathComponent("empty.nef")
        try Data().write(to: empty)
        do {
            _ = try MobileOriginalExport.copy(source: empty, filename: "DSC04985.NEF", into: folder)
            throw OriginalExportFailure(message: "An empty original was exported")
        } catch is MobileFailure {}

        try require(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("missing.arw").path),
                    "A refused original still produced a file")
    }
}
#endif
