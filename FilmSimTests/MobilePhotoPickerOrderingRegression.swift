// Metadata-only gate: no Photos permission, user library or file fixtures.
// xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
//   -module-cache-path /tmp/filmsim-picker-order-cache \
//   'FilmSim/Storage/MobilePhotoPickerLibrary.swift' \
//   'FilmSimTests/MobilePhotoPickerOrderingRegression.swift' \
//   -o /tmp/filmsim-picker-order-check
// /tmp/filmsim-picker-order-check
import Foundation

private final class PickerAssetFixture: NSObject {
    let id: String
    let isRAW: Bool
    @objc dynamic let addedDate: Date?
    @objc dynamic let creationDate: Date?
    @objc dynamic let modificationDate: Date?

    init(_ id: String, added: TimeInterval?, shot: TimeInterval?, modified: TimeInterval?, raw: Bool) {
        self.id = id; self.isRAW = raw
        addedDate = added.map(Date.init(timeIntervalSince1970:))
        creationDate = shot.map(Date.init(timeIntervalSince1970:))
        modificationDate = modified.map(Date.init(timeIntervalSince1970:))
    }
}

private struct PickerOrderFailure: Error, CustomStringConvertible {
    let description: String
}

@main
private enum MobilePhotoPickerOrderingRegression {
    static func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw PickerOrderFailure(description: message) }
    }

    static func main() throws {
        // Fixture order stands for the library's own order, which is what the
        // unsorted PhotoKit fetch returns. "batch-*" share one addition second
        // the way a card offload, restore or sync does; "legacy-*" have no
        // addition date (older iOS, older imports) and must still sort by the
        // best date they do have instead of being buried at the end.
        let fixtures = [
            PickerAssetFixture("added-early", added: 500, shot: 900, modified: 950, raw: true),
            PickerAssetFixture("added-late", added: 1_000, shot: 100, modified: 200, raw: false),
            PickerAssetFixture("batch-early", added: 700, shot: 300, modified: 300, raw: true),
            PickerAssetFixture("batch-late", added: 700, shot: 500, modified: 500, raw: false),
            PickerAssetFixture("batch-middle", added: 700, shot: 400, modified: 400, raw: true),
            PickerAssetFixture("legacy-modified", added: nil, shot: 600, modified: 800, raw: false),
            PickerAssetFixture("legacy-created", added: nil, shot: 650, modified: nil, raw: true),
            PickerAssetFixture("dateless", added: nil, shot: nil, modified: nil, raw: false)
        ]
        let entries = fixtures.enumerated().map { position, asset in
            MobilePhotoPickerIndexEntry(item: .init(id: asset.id, filename: asset.id, isRAW: asset.isRAW),
                                        addedDate: asset.addedDate, modificationDate: asset.modificationDate,
                                        creationDate: asset.creationDate, fetchedPosition: position)
        }
        let expected = ["added-late", "legacy-modified", "batch-late", "batch-middle", "batch-early",
                        "legacy-created", "added-early", "dateless"]
        let ordered = MobilePhotoPickerOrdering.ordered(entries)
        try require(ordered.map(\.item.id) == expected,
                    "Newest addition first, with modification/creation fallbacks and dateless last, is wrong")
        try require(MobilePhotoPickerOrdering.ordered(Array(entries.reversed())).map(\.item.id) == expected,
                    "Order must not depend on the order PhotoKit happened to return")

        // The whole point of the change: what counts is when the photo entered
        // the library, not when it was shot or last edited.
        let early = try requireIndex(ordered, "added-early"), late = try requireIndex(ordered, "added-late")
        try require(late < early, "A recent addition with an old shot must outrank an old addition shot recently")

        // A shared addition second keeps the newest shot first.
        try require(ordered.filter { $0.addedDate == Date(timeIntervalSince1970: 700) }.map(\.item.id) ==
                    ["batch-late", "batch-middle", "batch-early"],
                    "A batch that shares one addition second must stay newest-shot first")

        // Fallbacks: addition date, then modification, then shooting date.
        func effective(_ id: String) throws -> Date {
            let entry = try unwrapFixture(entries.first { $0.item.id == id })
            return MobilePhotoPickerOrdering.effectiveAddedDate(entry)
        }
        let legacyModified = try effective("legacy-modified")
        let legacyCreated = try effective("legacy-created")
        let dateless = try effective("dateless")
        try require(legacyModified == Date(timeIntervalSince1970: 800),
                    "A missing addition date must fall back to the modification date")
        try require(legacyCreated == Date(timeIntervalSince1970: 650),
                    "A missing addition and modification date must fall back to the shooting date")
        try require(dateless == .distantPast,
                    "An asset without any date must sort last")

        try require(ordered.map(\.item).filter(\.isRAW).map(\.id) ==
                    ["batch-middle", "batch-early", "legacy-created", "added-early"],
                    "RAW filtering must preserve addition order")
        for entry in ordered {
            try require(fixtures[entry.fetchedPosition].id == entry.item.id,
                        "Reordered item no longer references its original PHFetchResult thumbnail slot")
        }
        let importOrder = MobilePhotoPickerOrdering.importOrder(ordered.map(\.item.id))
        try require(Array(importOrder.reversed()) == expected,
                    "A batch import must add photos back-to-front so the library keeps the picker order")
        try require(MobilePhotoPickerOrdering.importOrder([]).isEmpty, "Empty selection should import nothing")
        try require(MobilePhotoPickerOrdering.ordered([]).isEmpty, "Empty library should remain empty")
        let single = [entries[0]]
        try require(MobilePhotoPickerOrdering.ordered(single).map(\.item) == single.map(\.item),
                    "Single-item library changed")
        print("PASS picker ordering: newest library addition first, newest-shot within a shared addition second, modification/creation fallbacks, RAW order, fetched thumbnail positions, import order, empty/single library")
    }

    private static func requireIndex(_ ordered: [MobilePhotoPickerIndexEntry], _ id: String) throws -> Int {
        guard let index = ordered.firstIndex(where: { $0.item.id == id }) else {
            throw PickerOrderFailure(description: "Missing fixture \(id)")
        }
        return index
    }
}

private func unwrapFixture<T>(_ value: T?) throws -> T {
    guard let value else { throw PickerOrderFailure(description: "Expected a fixture value") }
    return value
}
