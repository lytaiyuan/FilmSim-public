// Isolated thumbnail cache gate; no render engine, Photos or user-library writes.
// python3 'Tools/check-thumbnail-store.py'
#if THUMBNAIL_STORE_REGRESSION
import Foundation
import CoreFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

private struct ThumbnailFailure: Error { let message: String }
private enum ThumbnailInjectedFailure: Error { case expected }
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw ThumbnailFailure(message: message) }
}
private func reject(_ operation: () throws -> Void) throws {
    do { try operation(); throw ThumbnailFailure(message: "Unsafe or invalid cache operation unexpectedly succeeded") }
    catch is MobileThumbnailStoreError {}
}
private func imageData(width: Int = 16, height: Int = 12, shade: UInt8 = 40, type: UTType = .jpeg) throws -> Data {
    let data = Data(repeating: shade, count: width*height*3)
    let provider = CGDataProvider(data: data as CFData)!
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width*3,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let result = NSMutableData()
    let writer = CGImageDestinationCreateWithData(result, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, image, nil)
    try require(CGImageDestinationFinalize(writer), "Could not encode isolated thumbnail fixture")
    return result as Data
}
private func photo(_ name: String) -> MobilePhoto {
    let id = UUID()
    var photo = MobilePhoto(id: id, filename: name, relativeSource: "Originals/\(id.uuidString).jpg",
                            width: 16, height: 12, isRAW: false, capturedAt: Date(timeIntervalSince1970: 10_000),
                            addedAt: Date(timeIntervalSince1970: 20_000))
    photo.edit.dateDate = Date(timeIntervalSince1970: 5_000)
    return photo
}
private final class ThumbnailFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("FilmSimThumbnailStore-\(UUID().uuidString)")
    let root: URL
    let outside: URL
    let photos = [photo("first.jpg"), photo("second.jpg")]
    let metadata: Data
    init() throws {
        root = base.appendingPathComponent("Library")
        outside = base.appendingPathComponent("outside-do-not-change")
        try MobileLibrary.prepare(root: root)
        for p in photos {
            try Data("owned-original-\(p.id)".utf8).write(to: root.appendingPathComponent(p.relativeSource))
            try imageData(shade: 80).write(to: root.appendingPathComponent("Thumbnails/\(p.id.uuidString).jpg"))
        }
        metadata = try JSONEncoder().encode(photos)
        try metadata.write(to: root.appendingPathComponent("library.json"))
        try Data("external-file-must-survive".utf8).write(to: outside)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func protectedFiles() throws {
        try require(try Data(contentsOf: root.appendingPathComponent("library.json")) == metadata, "Derived cache changed library metadata")
        for p in photos { try survivingPhoto(p) }
        try outsideIntact()
    }
    func survivingPhoto(_ p: MobilePhoto) throws {
        try require(try Data(contentsOf: root.appendingPathComponent(p.relativeSource)) == Data("owned-original-\(p.id)".utf8), "Cache operation changed an original")
        try require(try Data(contentsOf: root.appendingPathComponent("Thumbnails/\(p.id.uuidString).jpg")) == imageData(shade: 80),
                    "Cache operation replaced an original thumbnail")
    }
    func outsideIntact() throws {
        try require(try Data(contentsOf: outside) == Data("external-file-must-survive".utf8), "Cache followed or changed an external file")
    }
}

@main private enum MobileThumbnailStoreRegression {
    static func main() {
        do {
            try run()
            print("PASS thumbnail store: edit keys, fixed original snapshots, independent editor snapshot recovery, JPEG validation, atomic publish/prune, safe deletion/recovery and originals unchanged")
        } catch {
            print("FAIL thumbnail store:", (error as? ThumbnailFailure)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    static func run() throws {
        let p = photo("key.jpg"), key = try MobileThumbnailStore.key(for: p)
        try require(key.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }, "Cache identity is not SHA256")
        try require(try MobileThumbnailStore.key(for: p) == key, "An unchanged edit generated an unstable cache key")
        let roundTrip = try JSONDecoder().decode(MobilePhoto.self, from: JSONEncoder().encode(p))
        try require(try MobileThumbnailStore.key(for: roundTrip) == key, "Saved/reloaded edits changed the cache key")
        let editorOriginalURL = try MobileEditorSnapshotStore.url(for: p, kind: .original)
        let editorEditedURL = try MobileEditorSnapshotStore.url(for: p)
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p.edit)) as! [String: Any]
        for name in fields.keys.sorted() {
            var edited = fields
            if let number = fields[name] as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { edited[name] = !number.boolValue }
                else { edited[name] = number.doubleValue + 1 }
            } else if let string = fields[name] as? String { edited[name] = string + "-changed" }
            else if name == "curves" {
                var curves = fields[name] as! [String: Any]
                curves["rgb"] = [["x": 0.0, "y": 0.1], ["x": 1.0, "y": 1.0]]
                edited[name] = curves
            } else { throw ThumbnailFailure(message: "Add an independent mutation for new edit field \(name)") }
            var changed = p
            changed.edit = try JSONDecoder().decode(MobileEdit.self, from: JSONSerialization.data(withJSONObject: edited))
            try require(try MobileThumbnailStore.key(for: changed) != key, "Edit field \(name) did not invalidate its result thumbnail")
            try require(try MobileEditorSnapshotStore.url(for: changed, kind: .original) == editorOriginalURL,
                        "Edit field \(name) invalidated the original editor snapshot")
            try require(try MobileEditorSnapshotStore.url(for: changed) != editorEditedURL,
                        "Edit field \(name) did not invalidate its edited editor snapshot")
        }
        try verifyPictureFrameKeys(photo: p, baselineKey: key,
                                   originalSnapshotURL: editorOriginalURL,
                                   editedSnapshotURL: editorEditedURL)
        for change: (inout MobilePhoto) -> Void in [
            { $0.id = UUID() }, { $0.relativeSource = "Originals/other.jpg" }, { $0.width += 1 }, { $0.height += 1 },
            { $0.isRAW.toggle() }, { $0.capturedAt = Date(timeIntervalSince1970: 10_001) },
            { $0.captureMetadata = .init(mode: "manual", actualWhiteBalanceTemperature: 4_000) }
        ] {
            var changed = p; change(&changed)
            try require(try MobileThumbnailStore.key(for: changed) != key, "Pixel-bearing source identity did not invalidate the thumbnail")
        }
        var labels = p; labels.filename = "renamed.jpg"; labels.isFavorite.toggle(); labels.addedAt = Date()
        try require(try MobileThumbnailStore.key(for: labels) == key, "Sorting/favorite/label state unnecessarily invalidated pixels")
        let west = TimeZone(secondsFromGMT: -8*3600)!, east = TimeZone(secondsFromGMT: 8*3600)!
        try require(try MobileThumbnailStore.key(for: p, timeZone: west) == MobileThumbnailStore.key(for: p, timeZone: east),
                    "Timezone invalidated a disabled date imprint")
        var date = p; date.edit.dateEnabled = true; date.edit.dateUseShot = true
        try require(try MobileThumbnailStore.key(for: date, timeZone: west) != MobileThumbnailStore.key(for: date, timeZone: east),
                    "Date imprint timezone did not invalidate its result thumbnail")
        let westWire = try date.edit.wire(capturedAt: date.capturedAt, catalog: [], timeZone: west,
                                          filmExposureEV: MobileExposure.rawDefaultEV)
        let eastWire = try date.edit.wire(capturedAt: date.capturedAt, catalog: [], timeZone: east,
                                          filmExposureEV: MobileExposure.rawDefaultEV)
        try require(westWire != eastWire, "Rendering ignored the captured cache timezone across midnight")
        for zone in [west, east] {
            let small = try MobileThumbnailStore.url(for: date, timeZone: zone)
            let large = try MobileEditorSnapshotStore.url(for: date, timeZone: zone)
            try require(small.lastPathComponent == large.lastPathComponent, "Edited cache paths disagree on timezone")
            try require(try MobileEditorSnapshotStore.url(for: date, kind: .original, timeZone: zone) == editorOriginalURL,
                        "Timezone invalidated the fixed original snapshot")
        }
        let dark = try imageData(), light = try imageData(shade: 220)
        do {
            let f = try ThumbnailFixture(), p = f.photos[0], other = f.photos[1]
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == nil, "Missing cache appeared ready")
            let old = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            let otherURL = try MobileThumbnailStore.publish(light, for: other, root: f.root)
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == old, "Published thumbnail was not readable")
            var edit = p; edit.edit.postExposure = 1
            try require(try MobileThumbnailStore.existing(for: edit, root: f.root) == nil, "A stale edit revision was displayed as current")
            do {
                _ = try MobileThumbnailStore.publish(light, for: edit, root: f.root) { point in
                    if case .beforePublication = point { throw ThumbnailInjectedFailure.expected }
                }
                throw ThumbnailFailure(message: "Atomic publication fault did not fire")
            } catch is ThumbnailInjectedFailure {}
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == old && Data(contentsOf: old) == dark,
                        "Failed publication removed last good revision")
            try require(try MobileThumbnailStore.existing(for: edit, root: f.root) == nil, "Partial image escaped atomic publication")
            let changed = try MobileThumbnailStore.publish(light, for: edit, root: f.root) { point in
                if case .published = point { throw ThumbnailInjectedFailure.expected }
            }
            try require(try MobileThumbnailStore.existing(for: edit, root: f.root) == changed && Data(contentsOf: changed) == light,
                        "Completed publication was lost after cleanup fault")
            try require(FileManager.default.fileExists(atPath: old.path), "Post-publication cleanup fault did not retain earlier revision")
            _ = try MobileThumbnailStore.publish(light, for: edit, root: f.root)
            try require(!FileManager.default.fileExists(atPath: old.path) && (try Data(contentsOf: otherURL)) == light,
                        "Pruning removed another photo or retained superseded revisions")
            do {
                _ = try MobileThumbnailStore.publish(dark, for: edit, root: f.root) { point in
                    if case .temporarySynced = point { throw ThumbnailInjectedFailure.expected }
                }
            } catch is ThumbnailInjectedFailure {}
            try require(try Data(contentsOf: changed) == light, "Same-key interrupted replacement truncated the previous JPEG")
            _ = try MobileThumbnailStore.publish(dark, for: edit, root: f.root)
            try require(try Data(contentsOf: changed) == dark, "Same-key atomic replacement did not commit new JPEG")
            let pending = changed.deletingLastPathComponent().appendingPathComponent(".pending-\(UUID().uuidString)")
            try Data("interrupted-cache-write".utf8).write(to: pending)
            _ = try MobileThumbnailStore.publish(dark, for: edit, root: f.root)
            try require(!FileManager.default.fileExists(atPath: pending.path), "Owned interrupted cache write was not cleaned")
            try MobileThumbnailStore.remove(ids: [p.id], root: f.root)
            try require(try MobileThumbnailStore.existing(for: edit, root: f.root) == nil && MobileThumbnailStore.existing(for: other, root: f.root) == otherURL,
                        "UUID cache removal affected another photo")
            try f.protectedFiles()
        }
        do {
            let f = try ThumbnailFixture(), p = f.photos[0]
            let target = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            try Data("corrupt-cache".utf8).write(to: target)
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == nil, "Corrupt cache was reported ready")
            _ = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            for invalid in [Data(), Data(dark.dropLast(7)), try imageData(width: 513, height: 1), try imageData(type: .png),
                            Data(repeating: 0, count: MobileThumbnailStore.maximumJPEGByteCount+1)] {
                try reject { _ = try MobileThumbnailStore.publish(invalid, for: p, root: f.root) }
                try require(try Data(contentsOf: target) == dark, "Invalid JPEG overwrote a valid thumbnail")
            }
            try Data(repeating: 0, count: MobileThumbnailStore.maximumJPEGByteCount+1).write(to: target)
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == nil, "Oversized cache was read as a valid thumbnail")
            try f.protectedFiles()
        }
        do {
            let f = try ThumbnailFixture(), p = f.photos[0]
            let target = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            try FileManager.default.removeItem(at: target)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: f.outside)
            try reject { _ = try MobileThumbnailStore.existing(for: p, root: f.root) }
            try reject { _ = try MobileThumbnailStore.publish(light, for: p, root: f.root) }
            try reject { try MobileThumbnailStore.remove(ids: [p.id], root: f.root) }
            try f.protectedFiles()
        }
        do {
            let f = try ThumbnailFixture(), p = f.photos[0]
            let cache = f.root.appendingPathComponent("EditedThumbnails")
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent().appendingPathComponent("OutsideCache"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: cache.deletingLastPathComponent().appendingPathComponent("OutsideCache"))
            try reject { _ = try MobileThumbnailStore.publish(dark, for: p, root: f.root) }
            try reject { try MobileThumbnailStore.remove(ids: [p.id], root: f.root) }
            try f.protectedFiles()
        }
        do {
            let f = try ThumbnailFixture(), p = f.photos[0], other = f.photos[1]
            let target = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            let otherURL = try MobileThumbnailStore.publish(light, for: other, root: f.root)
            let kinds: [MobileEditorSnapshotStore.Kind] = [.original, .edited]
            let snapshots = try kinds.map { try MobileEditorSnapshotStore.publish(dark, for: p, kind: $0, root: f.root) }
            let otherSnapshots = try kinds.map { try MobileEditorSnapshotStore.publish(light, for: other, kind: $0, root: f.root) }
            do {
                _ = try MobileLibraryDeletion.delete(photos: f.photos, ids: [p.id], root: f.root) { point in
                    if case .beforeMetadataCommit = point { throw ThumbnailInjectedFailure.expected }
                }
            } catch is ThumbnailInjectedFailure {}
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == target, "Rolled-back deletion removed the edited thumbnail")
            for snapshot in snapshots {
                try require(try Data(contentsOf: snapshot) == dark, "Rolled-back deletion removed an editor snapshot")
            }
            try f.protectedFiles()
            let remaining = try MobileLibraryDeletion.delete(photos: f.photos, ids: [p.id], root: f.root) { point in
                if case .committed = point { throw ThumbnailInjectedFailure.expected }
            }
            try require(remaining == [other] && !FileManager.default.fileExists(atPath: target.path), "Committed deletion retained its edited thumbnail")
            for snapshot in snapshots {
                try require(!FileManager.default.fileExists(atPath: snapshot.path), "Committed deletion retained an editor snapshot")
            }
            // A deferred delete journal must also remove a stale derived cache
            // recreated after its first cleanup, without restoring originals.
            _ = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            for kind in kinds {
                _ = try MobileEditorSnapshotStore.publish(dark, for: p, kind: kind, root: f.root)
            }
            try MobileLibraryDeletion.recover(root: f.root)
            try require(try MobileThumbnailStore.existing(for: p, root: f.root) == nil && Data(contentsOf: otherURL) == light,
                        "Committed deletion recovery retained stale derived pixels or removed a survivor")
            for snapshot in snapshots {
                try require(!FileManager.default.fileExists(atPath: snapshot.path), "Deletion recovery retained a stale editor snapshot")
            }
            for snapshot in otherSnapshots {
                try require(try Data(contentsOf: snapshot) == light, "Deletion recovery removed a surviving editor snapshot")
            }
            try require(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent(p.relativeSource).path), "Cache recovery resurrected a deleted original")
            try f.survivingPhoto(other); try f.outsideIntact()
        }
        do {
            let f = try ThumbnailFixture(), p = f.photos[0], other = f.photos[1]
            let target = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
            let foreign = target.deletingLastPathComponent().appendingPathComponent("foreign-do-not-delete.txt")
            try Data("foreign-cache-folder-file".utf8).write(to: foreign)
            let remaining = try MobileLibraryDeletion.delete(photos: f.photos, ids: [p.id], root: f.root)
            try require(remaining == [other], "Derived cleanup failure failed an authoritative photo deletion")
            try require(try Data(contentsOf: foreign) == Data("foreign-cache-folder-file".utf8), "Cache cleanup removed an unknown file")
            try require(try MobileLibrary.load(root: f.root) == [other], "Derived cleanup obstruction made the committed library unloadable")
            try f.survivingPhoto(other); try f.outsideIntact()
        }
        try verifyPictureFrameStorage()
        try verifyEditorSnapshots(original: dark, edited: light)
    }

    /// A non-empty pictureFrame and every nested mount field are part of the
    /// finished-result identity. The fixed original snapshot path and the
    /// unframed behaviour must not change.
    private static func verifyPictureFrameKeys(photo: MobilePhoto, baselineKey: String,
                                               originalSnapshotURL: URL,
                                               editedSnapshotURL: URL) throws {
        var frame = MobileFrameSettings()
        frame.enabled = true
        frame.presetID = "museumBlack"
        frame.setMargin(140, for: "museumBlack")
        frame.setText(MobileFrameTextOverride(mode: .custom, value: "海湾小屋"),
                      for: .title, presetID: "museumBlack")
        frame.setText(MobileFrameTextOverride(mode: .custom, value: "3 / 25"),
                      for: .edition, presetID: "signedEdition")
        frame.setSwitch(.genericCaption, on: true, presetID: "museumBlack")
        frame.acrylicBacking = .charcoal
        frame.signature.kind = .text
        frame.signature.text = "Li Yang"
        frame.signature.widthPercent = 16
        var framed = photo
        framed.edit.pictureFrame = frame
        let framedKey = try MobileThumbnailStore.key(for: framed)
        try require(framedKey != baselineKey,
                    "A non-empty pictureFrame did not invalidate its result thumbnail")
        try require(try MobileThumbnailStore.key(for: framed) == framedKey,
                    "An unchanged pictureFrame generated an unstable cache key")
        let roundTrip = try JSONDecoder().decode(MobilePhoto.self,
                                                 from: JSONEncoder().encode(framed))
        try require(try MobileThumbnailStore.key(for: roundTrip) == framedKey,
                    "Saved/reloaded pictureFrame changed the cache key")
        let restored = roundTrip.edit.pictureFrame
        try require(restored?.enabled == true && restored?.presetID == "museumBlack",
                    "Saved/reloaded pictureFrame lost its identity")
        try require(restored?.margin(for: "museumBlack") == 140,
                    "Saved/reloaded pictureFrame lost its margin")
        try require(restored?.textOverride(.title, presetID: "museumBlack").value == "海湾小屋",
                    "Saved/reloaded pictureFrame lost its text")
        try require(restored?.signature.text == "Li Yang"
                        && restored?.signature.widthPercent == 16,
                    "Saved/reloaded pictureFrame lost its signature")
        try require(try MobileEditorSnapshotStore.url(for: framed, kind: .original)
                        == originalSnapshotURL,
                    "pictureFrame invalidated the fixed original editor snapshot")
        try require(try MobileEditorSnapshotStore.url(for: framed) != editedSnapshotURL,
                    "pictureFrame did not invalidate the edited editor snapshot")

        // Clearing the mount again restores the old unframed identity exactly.
        var cleared = framed
        cleared.edit.pictureFrame = nil
        try require(try MobileThumbnailStore.key(for: cleared) == baselineKey,
                    "Clearing pictureFrame did not restore the original cache key")
        try require(try MobileEditorSnapshotStore.url(for: cleared) == editedSnapshotURL,
                    "Clearing pictureFrame did not restore the edited snapshot path")
        try require(try MobileEditorSnapshotStore.url(for: cleared, kind: .original)
                        == originalSnapshotURL,
                    "Clearing pictureFrame changed the fixed original snapshot path")

        // Every nested mount field participates in the result identity. The
        // last mutations touch settings the selected preset does not use.
        let mutations: [(String, (inout MobileFrameSettings) -> Void)] = [
            ("enabled flag", { $0.enabled = false }),
            ("preset ID", { $0.presetID = "trayFrame" }),
            ("selected margin", { $0.setMargin(135, for: "museumBlack") }),
            ("unused preset margin", { $0.setMargin(140, for: "naturalOak") }),
            ("shared text", {
                $0.setText(MobileFrameTextOverride(mode: .hidden, value: "海湾小屋"),
                           for: .title, presetID: "museumBlack")
            }),
            ("unused template text", {
                $0.setText(MobileFrameTextOverride(mode: .custom, value: "9 / 99"),
                           for: .edition, presetID: "signedEdition")
            }),
            ("switch", { $0.setSwitch(.genericCaption, on: false, presetID: "museumBlack") }),
            ("acrylic backing", { $0.acrylicBacking = .sage }),
            ("signature kind", { $0.signature.kind = .png }),
            ("signature text", { $0.signature.text = "Other" }),
            ("signature width", { $0.signature.widthPercent = 30 }),
            ("signature opacity", { $0.signature.opacityPercent = 60 }),
            ("signature offsets", {
                $0.signature.offsetX = 10
                $0.signature.offsetY = -10
            }),
            ("signature anchor/font", {
                $0.signature.anchor = .center
                $0.signature.font = .system
            }),
            ("signature trim/own line", {
                $0.signature.trimTransparentPadding = false
                $0.signature.ownLine = true
            }),
            ("signature tint", { $0.signature.pngTint = .black })
        ]
        for (name, mutate) in mutations {
            var changedFrame = frame
            mutate(&changedFrame)
            var changed = framed
            changed.edit.pictureFrame = changedFrame
            try require(try MobileThumbnailStore.key(for: changed) != framedKey,
                        "Nested pictureFrame field \(name) did not invalidate its result thumbnail")
            try require(try MobileEditorSnapshotStore.url(for: changed, kind: .original)
                            == originalSnapshotURL,
                        "Nested pictureFrame field \(name) invalidated the original editor snapshot")
            try require(try MobileEditorSnapshotStore.url(for: changed) != editedSnapshotURL,
                        "Nested pictureFrame field \(name) did not invalidate the edited editor snapshot")
        }
    }

    /// Framed and unframed revisions key different cache files and pruning
    /// never touches library originals.
    private static func verifyPictureFrameStorage() throws {
        let f = try ThumbnailFixture()
        let p = f.photos[0]
        let dark = try imageData()
        let light = try imageData(shade: 220)
        let unframed = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
        var framed = p
        var frame = MobileFrameSettings()
        frame.enabled = true
        frame.setText(MobileFrameTextOverride(mode: .custom, value: "海湾"),
                      for: .title, presetID: "museumBlack")
        framed.edit.pictureFrame = frame
        let framedURL = try MobileThumbnailStore.publish(light, for: framed, root: f.root)
        try require(framedURL != unframed,
                    "A framed revision reused the unframed thumbnail path")
        try require(try MobileThumbnailStore.existing(for: framed, root: f.root) == framedURL,
                    "The framed thumbnail was not readable at its key")
        try require(try MobileThumbnailStore.existing(for: p, root: f.root) == nil,
                    "The superseded unframed thumbnail was still reported current")
        try f.protectedFiles()
        // Returning to the unframed edit restores the old path and pixels.
        let unframedAgain = try MobileThumbnailStore.publish(dark, for: p, root: f.root)
        try require(unframedAgain == unframed,
                    "The unframed thumbnail key changed after a framed revision")
        try require(try Data(contentsOf: unframedAgain) == dark,
                    "The unframed thumbnail revision was not restored")
        try require(try MobileThumbnailStore.existing(for: framed, root: f.root) == nil,
                    "The superseded framed revision was still current")
        try f.protectedFiles()
    }

    private static func verifyEditorSnapshots(original: Data, edited: Data) throws {
        let f = try ThumbnailFixture(), p = f.photos[0]
        var edit = p
        edit.edit.flipHorizontal = true
        edit.edit.postExposure = 1
        let baseline = try imageData(shade: 110)
        let originalURL = try MobileEditorSnapshotStore.publish(original, for: p, kind: .original, root: f.root)
        let oldEditedURL = try MobileEditorSnapshotStore.publish(baseline, for: p, root: f.root)
        let editedURL = try MobileEditorSnapshotStore.url(for: edit, root: f.root)
        try require(try MobileEditorSnapshotStore.existing(for: edit, kind: .original, root: f.root) == originalURL,
                    "An edit prevented the editor from finding its original snapshot")
        try require(try MobileEditorSnapshotStore.existing(for: edit, root: f.root) == nil,
                    "The current edit reused a stale edited snapshot")
        _ = try MobileEditorSnapshotStore.publish(edited, for: edit, kind: .original, root: f.root)
        try require(try Data(contentsOf: originalURL) == original, "An original snapshot was overwritten after an edit")

        try FileManager.default.createDirectory(at: editedURL, withIntermediateDirectories: false)
        try reject { _ = try MobileEditorSnapshotStore.publish(edited, for: edit, root: f.root) }
        try require(try Data(contentsOf: oldEditedURL) == baseline, "Failure to publish an edited snapshot removed the last good edit")
        try FileManager.default.removeItem(at: editedURL)
        _ = try MobileEditorSnapshotStore.publish(edited, for: edit, root: f.root)
        try require(!FileManager.default.fileExists(atPath: oldEditedURL.path), "An edited revision was not pruned after replacement")
        try require(try Data(contentsOf: originalURL) == original, "Publishing a changed edit rewrote the original editor snapshot")

        let originalSnapshot = (MobileEditorSnapshotStore.Kind.original, originalURL, original)
        let editedSnapshot = (MobileEditorSnapshotStore.Kind.edited, editedURL, edited)
        for ((kind, url, pixels), (_, otherURL, otherPixels)) in [(originalSnapshot, editedSnapshot), (editedSnapshot, originalSnapshot)] {
            try Data(pixels.dropLast(7)).write(to: url)
            try require(try MobileEditorSnapshotStore.existing(for: edit, kind: kind, root: f.root) == nil,
                        "A corrupt \(kind) editor snapshot was reported ready")
            try require(MobileEditorSnapshotStore.image(for: edit, kind: kind, root: f.root) == nil,
                        "The editor decoded a corrupt \(kind) snapshot")
            _ = try MobileEditorSnapshotStore.publish(pixels, for: edit, kind: kind, root: f.root)
            let decoded = MobileEditorSnapshotStore.image(for: edit, kind: kind, root: f.root)
            try require(decoded?.width == p.width && decoded?.height == p.height && (try Data(contentsOf: url)) == pixels,
                        "The corrupt \(kind) snapshot was not repaired")
            try require(try Data(contentsOf: otherURL) == otherPixels, "Repairing the \(kind) editor snapshot changed the other snapshot")
        }
        try f.protectedFiles()
    }
}
#endif
