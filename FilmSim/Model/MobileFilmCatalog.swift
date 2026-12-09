import Foundation

/// The picker groups materials by the catalog's measured process/type fields.
/// These groups do not modify a stock's identity, rendering or paper pairing.
enum MobileFilmCategory: String, CaseIterable, Identifiable, Sendable {
    case colorNegative, reversal, blackAndWhite, cinema

    var id: Self { self }
    var title: String {
        switch self {
        case .colorNegative: "彩色负片"
        case .reversal: "反转片"
        case .blackAndWhite: "黑白负片"
        case .cinema: "电影负片"
        }
    }
    var subtitle: String {
        switch self {
        case .colorNegative: "COLOR NEGATIVE"
        case .reversal: "COLOR REVERSAL"
        case .blackAndWhite: "BLACK & WHITE"
        case .cinema: "MOTION PICTURE"
        }
    }
}

struct MobileFilmSection: Identifiable, Sendable {
    let category: MobileFilmCategory
    let stocks: [MobileStock]
    var id: MobileFilmCategory { category }
}

extension MobileStock {
    var filmCategory: MobileFilmCategory? {
        guard isFilm else { return nil }
        if isMonochrome { return .blackAndWhite }
        if isPositive { return .reversal }
        return use == "cine" ? .cinema : .colorNegative
    }

    var brand: String { name.split(separator: " ").first.map(String.init) ?? "" }

    /// The maker is shown separately on the card; processing variants keep a
    /// separate badge so the base stock's model name remains easy to scan.
    var displayTitle: String {
        let prefix = brand + " "
        let model = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
        return model.replacingOccurrences(of: #"\s+\(Push\s+\d+\)$"#, with: "", options: .regularExpression)
    }

    var pushLabel: String? {
        guard let suffix = name.range(of: #"\(Push\s+\d+\)$"#, options: .regularExpression),
              let number = name[suffix].range(of: #"\d+"#, options: .regularExpression) else { return nil }
        return "+\(name[suffix][number]) EV"
    }

    var iconAssetName: String { "film_" + id }

    /// The catalog model name contains its familiar sensitivity/illuminant
    /// token (800T, 100F, C200); this is display text, never an engine input.
    var isoLabel: String {
        guard let range = displayTitle.range(of: #"\d{2,4}[A-Za-z]?"#, options: .regularExpression) else { return "" }
        return String(displayTitle[range]).uppercased()
    }

    fileprivate var filmSearchText: String {
        let makerAlias: String = switch brand {
        case "Kodak": "柯达"
        case "Fujifilm": "富士"
        case "Ilford": "伊尔福"
        default: ""
        }
        return [name, id, brand, makerAlias, filmCategory?.title ?? "",
                filmCategory?.subtitle ?? "", pushLabel == nil ? "" : "迫冲", pushLabel ?? ""]
            .joined(separator: " ")
    }
}

enum MobileFilmCatalog {
    static func films(in catalog: [MobileStock], category: MobileFilmCategory? = nil,
                      query: String = "") -> [MobileStock] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        return catalog.filter { stock in
            guard let stockCategory = stock.filmCategory,
                  category == nil || category == stockCategory else { return false }
            guard !words.isEmpty else { return true }
            let haystack = normalized(stock.filmSearchText)
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    static func groups(in catalog: [MobileStock], category: MobileFilmCategory? = nil,
                       query: String = "") -> [MobileFilmSection] {
        let matching = films(in: catalog, category: category, query: query)
        return MobileFilmCategory.allCases.compactMap { group in
            let stocks = matching.filter { $0.filmCategory == group }
            return stocks.isEmpty ? nil : MobileFilmSection(category: group, stocks: stocks)
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
    }
}
