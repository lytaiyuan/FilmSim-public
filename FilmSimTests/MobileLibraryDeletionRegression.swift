// Isolated filesystem fixtures only. No real library or Photos access:
// xcrun swiftc -D LIBRARY_DELETION_REGRESSION -parse-as-library \
//   -target arm64-apple-macos15.0 -warnings-as-errors -strict-concurrency=complete \
//   -module-cache-path /tmp/filmsim-delete-cache \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Storage/MobileLibrary.swift' \
//   'FilmSim/Storage/MobileCaptureStore.swift' \
//   'FilmSim/Storage/MobileThumbnailStore.swift' \
//   'FilmSim/Storage/MobilePhotoLibrarySaver.swift' \
//   'FilmSim/Storage/MobileLibraryDeletion.swift' \
//   'FilmSimTests/MobileLibraryDeletionRegression.swift' \
//   -o /tmp/filmsim-delete-check
// /tmp/filmsim-delete-check
#if LIBRARY_DELETION_REGRESSION
import Foundation
import Darwin

private struct DeletionRegressionFailure: Error { let message: String }
private enum DeletionInjectedFailure: Error { case expected }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw DeletionRegressionFailure(message: message) }
}

private final class DeletionFixture {
    let base: URL
    let root: URL
    let outside: URL
    let photos: [MobilePhoto]
    let originalBytes: [UUID: Data]
    let originalMetadata: Data
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-delete-regression-\(UUID().uuidString)")
        root = base.appendingPathComponent("Library")
        outside = base.appendingPathComponent("Outside-source.jpg")
        for name in ["Originals", "Thumbnails", "Exports"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        var values: [MobilePhoto] = [], bytes: [UUID: Data] = [:]
        for index in 0..<3 {
            let id = UUID(), source = "Originals/\(id.uuidString).jpg"
            values.append(MobilePhoto(id: id, filename: "fixture-\(index).jpg", relativeSource: source,
                width: 12, height: 9, isRAW: false, capturedAt: Date(timeIntervalSince1970: 1_700_000_000)))
            let data = Data("original-copy-\(index)-\(id)".utf8)
            bytes[id] = data
            try data.write(to: root.appendingPathComponent(source))
            try Data("thumbnail-\(index)".utf8).write(to: root.appendingPathComponent("Thumbnails/\(id.uuidString).jpg"))
            try data.write(to: root.appendingPathComponent("Exports/\(id.uuidString).jpg"))
        }
        photos = values; originalBytes = bytes
        originalMetadata = try JSONEncoder().encode(values)
        try originalMetadata.write(to: root.appendingPathComponent("library.json"))
        try Data("external-original-must-survive".utf8).write(to: outside)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func original(_ index: Int) -> URL { root.appendingPathComponent(photos[index].relativeSource) }
    func thumb(_ index: Int) -> URL { root.appendingPathComponent("Thumbnails/\(photos[index].id.uuidString).jpg") }
    func transactions() throws -> [URL] {
        let parent = root.appendingPathComponent(".DeletionTransactions")
        guard FileManager.default.fileExists(atPath: parent.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
    }
    func records() throws -> [MobilePhoto] {
        try JSONDecoder().decode([MobilePhoto].self, from: Data(contentsOf: root.appendingPathComponent("library.json")))
    }
    func intact() throws {
        try require(try Data(contentsOf: root.appendingPathComponent("library.json")) == originalMetadata, "Rollback changed metadata bytes")
        for index in photos.indices {
            try require(try Data(contentsOf: original(index)) == originalBytes[photos[index].id], "Rollback lost original bytes")
            try require(FileManager.default.fileExists(atPath: thumb(index).path), "Rollback lost a thumbnail")
        }
        try protectedFiles()
    }
    func protectedFiles() throws {
        try require(try Data(contentsOf: outside) == Data("external-original-must-survive".utf8), "External original changed")
        for photo in photos {
            try require(try Data(contentsOf: root.appendingPathComponent("Exports/\(photo.id.uuidString).jpg")) == originalBytes[photo.id], "Exports were deleted")
        }
    }
    func leaveUncommittedTransaction() throws {
        do {
            _ = try MobileLibraryDeletion.delete(photos: photos, ids: [photos[0].id], root: root) { point in
                if case .beforeMetadataCommit = point {
                    try FileManager.default.moveItem(at: self.root.appendingPathComponent("Originals"), to: self.root.appendingPathComponent("OriginalsHeld"))
                    try Data("filesystem-blocker".utf8).write(to: self.root.appendingPathComponent("Originals"))
                    throw DeletionInjectedFailure.expected
                }
            }
            throw DeletionRegressionFailure(message: "Obstructed rollback unexpectedly succeeded")
        } catch is MobileLibraryDeletionError {}
        try require(try transactions().count == 1, "Failed rollback lost its journal")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Originals"))
        try FileManager.default.moveItem(at: root.appendingPathComponent("OriginalsHeld"), to: root.appendingPathComponent("Originals"))
    }
}

@main private enum MobileLibraryDeletionRegression {
    static func main() {
        do { try run(); print("PASS library deletion: batch/ghosts, app-only paths, symlinks, rollback, interrupted recovery, metadata backup, committed autosave and collision safety") }
        catch { print("FAIL library deletion:", (error as? DeletionRegressionFailure)?.message ?? String(describing: error)); exit(1) }
    }
    static func run() throws {
        do {
            let fixture = try DeletionFixture()
            let ids: Set<UUID> = [fixture.photos[0].id, fixture.photos[2].id]
            let remaining = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: ids, root: fixture.root)
            try require(remaining == [fixture.photos[1]] && (try fixture.records()) == remaining, "Batch metadata/result mismatch")
            for index in [0,2] {
                try require(!FileManager.default.fileExists(atPath: fixture.original(index).path) &&
                    !FileManager.default.fileExists(atPath: fixture.thumb(index).path), "Committed app copy survived deletion")
            }
            try require(try fixture.transactions().isEmpty, "Successful delete retained quarantine")
            try fixture.protectedFiles()
            let unchanged = try MobileLibraryDeletion.delete(photos: remaining, ids: [UUID()], root: fixture.root)
            try require(unchanged == remaining, "Unselected records changed")
        }
        do {
            let fixture = try DeletionFixture()
            try FileManager.default.removeItem(at: fixture.original(0)); try FileManager.default.removeItem(at: fixture.thumb(0))
            let remaining = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root)
            try require(remaining.count == 2 && (try fixture.records()) == remaining, "Ghost record could not be removed")
            try fixture.protectedFiles()
        }
        for boundary in [0,1] {
            let fixture = try DeletionFixture()
            do {
                _ = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: Set(fixture.photos.map(\.id)), root: fixture.root) { point in
                    if boundary == 0, case .staged(1) = point { throw DeletionInjectedFailure.expected }
                    if boundary == 1, case .beforeMetadataCommit = point { throw DeletionInjectedFailure.expected }
                }
                throw DeletionRegressionFailure(message: "Injected precommit failure was ignored")
            } catch is DeletionInjectedFailure {}
            try fixture.intact(); try require(try fixture.transactions().isEmpty, "Rolled-back delete retained a transaction")
        }
        if geteuid() != 0 {
            let fixture = try DeletionFixture()
            defer { _ = Darwin.chmod(fixture.root.path, S_IRWXU) }
            do {
                _ = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root) { point in
                    if case .beforeMetadataCommit = point {
                        guard Darwin.chmod(fixture.root.path, S_IRUSR | S_IXUSR) == 0 else {
                            throw DeletionRegressionFailure(message: "Cannot inject metadata rename failure")
                        }
                    }
                }
                throw DeletionRegressionFailure(message: "Metadata rename into a read-only directory succeeded")
            } catch is MobileLibraryDeletionError {}
            _ = Darwin.chmod(fixture.root.path, S_IRWXU)
            try fixture.intact(); try require(try fixture.transactions().isEmpty, "Real metadata write failure was not rolled back")
        }
        for source in ["../Outside-source.jpg", "/tmp/outside.jpg", "Exports/file.jpg", "Originals/\(UUID().uuidString).jpg"] {
            let fixture = try DeletionFixture()
            var invalid = fixture.photos; invalid[0].relativeSource = source
            do {
                _ = try MobileLibraryDeletion.delete(photos: invalid, ids: Set(invalid.map(\.id)), root: fixture.root)
                throw DeletionRegressionFailure(message: "Unsafe source path was accepted")
            } catch is MobileLibraryDeletionError {}
            try fixture.intact()
        }
        do {
            let fixture = try DeletionFixture()
            try FileManager.default.removeItem(at: fixture.original(0))
            try FileManager.default.createSymbolicLink(at: fixture.original(0), withDestinationURL: fixture.outside)
            do {
                _ = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root)
                throw DeletionRegressionFailure(message: "Symbolic link was treated as an app original")
            } catch is MobileLibraryDeletionError {}
            try fixture.protectedFiles()
            try require(try fixture.records() == fixture.photos, "Rejected symlink deletion changed records")
        }
        for leaf in ["Originals", "library.json"] {
            let fixture = try DeletionFixture()
            let url = fixture.root.appendingPathComponent(leaf)
            try FileManager.default.moveItem(at: url, to: fixture.root.appendingPathComponent(leaf + ".held"))
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: fixture.outside)
            do {
                _ = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root)
                throw DeletionRegressionFailure(message: "Symlink parent/metadata was accepted")
            } catch is MobileLibraryDeletionError {}
            try fixture.protectedFiles()
        }
        do {
            let fixture = try DeletionFixture()
            let externalDirectory = fixture.base.appendingPathComponent("External-folder")
            try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
            let externalCopy = externalDirectory.appendingPathComponent(fixture.original(0).lastPathComponent)
            let protected = Data("external-file-with-a-matching-UUID".utf8)
            try protected.write(to: externalCopy)
            do {
                _ = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root) { point in
                    if case .prepared = point {
                        try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("Originals"), to: fixture.root.appendingPathComponent("OriginalsHeld"))
                        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("Originals"), withDestinationURL: externalDirectory)
                    }
                }
                throw DeletionRegressionFailure(message: "A replaced source directory redirected deletion outside the library")
            } catch is MobileLibraryDeletionError {}
            try require(try Data(contentsOf: externalCopy) == protected, "A directory replaced after preflight lost an external file")
            try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Originals"))
            try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("OriginalsHeld"), to: fixture.root.appendingPathComponent("Originals"))
            try MobileLibraryDeletion.recover(root: fixture.root)
            try fixture.intact()
        }
        for removeMetadata in [false, true] {
            let fixture = try DeletionFixture()
            try fixture.leaveUncommittedTransaction()
            if removeMetadata { try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("library.json")) }
            try MobileLibraryDeletion.recover(root: fixture.root)
            try fixture.intact(); try require(try fixture.transactions().isEmpty, "Recovery did not finish rollback")
        }
        do {
            let fixture = try DeletionFixture()
            let remaining = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root) { point in
                if case .committed = point { throw DeletionInjectedFailure.expected }
            }
            try require(remaining.count == 2 && (try fixture.transactions()).count == 1, "Postcommit cleanup failure looked like a failed deletion")
            var edited = remaining; edited[0].edit.postExposure = 0.75
            try JSONEncoder().encode(edited).write(to: fixture.root.appendingPathComponent("library.json"), options: .atomic)
            try MobileLibraryDeletion.recover(root: fixture.root)
            try require(try fixture.records() == edited && fixture.transactions().isEmpty, "Changed remaining metadata resurrected a committed deletion")
            try require(!FileManager.default.fileExists(atPath: fixture.original(0).path), "Committed source was restored")
            try fixture.protectedFiles()
        }
        do {
            let fixture = try DeletionFixture()
            var marker: URL?
            let remaining = try MobileLibraryDeletion.delete(photos: fixture.photos, ids: [fixture.photos[0].id], root: fixture.root) { point in
                if case .committed = point {
                    marker = try fixture.transactions().first!.appendingPathComponent("unknown-do-not-delete")
                    try Data("foreign-private-file".utf8).write(to: marker!)
                }
            }
            try MobileLibraryDeletion.recover(root: fixture.root)
            try require(try fixture.records() == remaining && fixture.transactions().count == 1,
                        "Committed cleanup obstruction blocked usable metadata or lost the journal")
            try require(try Data(contentsOf: marker!) == Data("foreign-private-file".utf8), "Recovery deleted an unknown file")
            try FileManager.default.removeItem(at: marker!)
            try MobileLibraryDeletion.recover(root: fixture.root)
            try require(try fixture.transactions().isEmpty, "Resolved committed cleanup did not finish")
        }
        do {
            let fixture = try DeletionFixture()
            try fixture.leaveUncommittedTransaction()
            let replacement = Data("new-file-must-not-be-overwritten".utf8)
            try replacement.write(to: fixture.original(0))
            do {
                try MobileLibraryDeletion.recover(root: fixture.root)
                throw DeletionRegressionFailure(message: "Recovery overwrote a newer existing file")
            } catch is MobileLibraryDeletionError {}
            try require(try Data(contentsOf: fixture.original(0)) == replacement && fixture.transactions().count == 1,
                        "Recovery collision lost one of the files or its journal")
            try fixture.protectedFiles()
        }
    }
}
#endif
