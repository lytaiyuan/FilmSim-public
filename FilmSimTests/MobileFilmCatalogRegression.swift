// Foundation-only catalog gate. Run Tools/check-film-catalog.py.
#if FILM_CATALOG_REGRESSION
import Foundation

private struct CatalogFailure: Error { let message: String }
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CatalogFailure(message: message) }
}

@main private enum MobileFilmCatalogRegression {
    static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw CatalogFailure(message: "Pass catalog and icon manifest paths") }
            try run(catalogURL: URL(fileURLWithPath: CommandLine.arguments[1]),
                    manifestURL: URL(fileURLWithPath: CommandLine.arguments[2]))
            print("PASS film catalog: 25 stocks, data-driven categories, search, guide coverage, identity and icon coverage")
        } catch {
            print("FAIL film catalog:", (error as? CatalogFailure)?.message ?? String(describing: error))
            exit(1)
        }
    }

    static func run(catalogURL: URL, manifestURL: URL) throws {
        let catalog = try MobileStock.decode(Data(contentsOf: catalogURL))
        let groups = MobileFilmCatalog.groups(in: catalog)
        try require(groups.map(\.category) == [.colorNegative, .reversal, .blackAndWhite, .cinema], "Category order differs")
        try require(groups.map { $0.stocks.count } == [12, 4, 4, 5], "Current catalog groups lost a stock")
        let films = catalog.filter(\.isFilm)
        let allIDs = groups.flatMap(\.stocks).map(\.id)
        try require(allIDs.count == 25 && Set(allIDs) == Set(films.map(\.id)), "Group coverage differs from the real film catalog")
        try require(Set(allIDs).count == allIDs.count, "A stock appears in multiple categories")
        for group in groups {
            try require(group.stocks.map(\.id) == films.filter { $0.filmCategory == group.category }.map(\.id), "Catalog order changed within a group")
        }

        let unknownCinema = MobileStock(id: "future_stock", name: "New Maker 320T", isFilm: true,
                                        isMonochrome: false, isPositive: false, targetPrint: nil, use: "cine")
        let misleadingName = MobileStock(id: "kodak_vision3_future", name: "Vision3 Example 320", isFilm: true,
                                        isMonochrome: false, isPositive: false, targetPrint: nil)
        let monoCinema = MobileStock(id: "future_mono", name: "New Maker 200", isFilm: true,
                                     isMonochrome: true, isPositive: true, targetPrint: nil, use: "cine")
        let paper = MobileStock(id: "future_print", name: "New Maker Paper", isFilm: false,
                                isMonochrome: false, isPositive: false, targetPrint: nil, use: "cine")
        try require(unknownCinema.filmCategory == .cinema, "Unknown cine stock was classified from an ID allowlist")
        try require(misleadingName.filmCategory == .colorNegative, "Film ID overrode the catalog use field")
        try require(monoCinema.filmCategory == .blackAndWhite, "Monochrome category did not take precedence")
        try require(paper.filmCategory == nil, "Print stock entered a film category")
        try require(MobileFilmCatalog.groups(in: [paper]).isEmpty, "Empty film groups were exposed")

        let olderCatalog = Data(#"{"stocks":[{"id":"new","name":"Maker 100","stage":"filming","type":"negative"}]}"#.utf8)
        let decodedOlder = try MobileStock.decode(olderCatalog)
        try require(decodedOlder.first?.use == "still", "Older catalogs lost their default still use")
        try require(catalog.filter { $0.use == "cine" && $0.isFilm }.count == 5, "Catalog use was dropped during decode")

        let portra800 = MobileFilmCatalog.films(in: catalog, query: " 800\tPORTRA\n")
        try require(portra800.map(\.id) == ["kodak_portra_800", "kodak_portra_800_push1", "kodak_portra_800_push2"], "Tokenized/reversed model search differs")
        try require(MobileFilmCatalog.films(in: catalog, query: "富士 400").count == 2, "Chinese maker alias search failed")
        try require(MobileFilmCatalog.films(in: catalog, query: "黑白").count == 4, "Chinese category search failed")
        try require(MobileFilmCatalog.films(in: catalog, query: "迫冲").count == 2, "Push search failed")
        try require(MobileFilmCatalog.films(in: catalog, category: .reversal, query: "kodak").count == 2, "Combined category/search filtering differs")
        try require(MobileFilmCatalog.groups(in: catalog, query: "no-stock-matches-this").isEmpty, "Empty search retained section headers")
        try require(MobileFilmCatalog.films(in: catalog, query: " \n").count == 25, "Whitespace search lost films")

        let push = films.first { $0.id == "kodak_portra_800_push1" }!
        try require(push.brand == "Kodak" && push.displayTitle == "Portra 800" && push.pushLabel == "+1 EV", "Push stock lost its natural model name/badge")
        for (id, expected) in [("fujifilm_c200", "200"), ("fujifilm_neopan_acros_100_ii", "100"),
                               ("ilford_hp5_plus_400", "400"), ("cinestill_800t", "800T"),
                               ("fujifilm_provia_100f", "100F")] {
            try require(films.first { $0.id == id }?.isoLabel == expected, "Wrong sensitivity token for \(id)")
        }
        // The split library renders a curated guide beside the list. Every
        // filming stock must have exactly one entry, so a catalog addition
        // cannot silently open an empty introduction.
        try require(Set(MobileFilmGuide.introductions.keys) == Set(films.map(\.id)),
                    "Film guide coverage differs from the filming catalog")
        try require(MobileFilmGuide.introductions.count == films.count, "Film guide carries duplicate entries")
        for film in films {
            guard let guide = film.introduction else {
                throw CatalogFailure(message: "Missing film guide for \(film.id)")
            }
            try require(!guide.technicalLine.isEmpty, "Empty technical line for \(film.id)")
            try require(guide.technicalLine.contains("·"), "Technical line lost its separators for \(film.id)")
            try require(!guide.paragraphs.isEmpty && guide.paragraphs.allSatisfy { !$0.isEmpty },
                        "Empty guide paragraph for \(film.id)")
        }
        try require(MobileFilmGuide.introductions["kodak_portra_800_push2"]?.technicalLine == "EI 3200 · C-41 · 推两档",
                    "Push guide lost its exposure/process summary")
        try require(MobileFilmGuide.introductions["kodak_tri_x_400"]?.technicalLine == "ISO 400 · 黑白负片",
                    "Black-and-white guide lost its medium summary")
        try require(MobileFilmGuide.introduction(forID: "not_a_stock") == nil,
                    "Unknown stock resolved a guide entry")

        struct Icon: Decodable { let id: String; let assetName: String }
        struct Manifest: Decodable { let icons: [Icon] }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        try require(Set(manifest.icons.map(\.id)) == Set(films.map(\.id)), "Film catalog and delivered vector inventory differ")
        for film in films {
            try require(manifest.icons.first { $0.id == film.id }?.assetName == film.iconAssetName, "Wrong icon identity for \(film.id)")
        }
    }
}
#endif
