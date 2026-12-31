import KartingCore
import Foundation

extension DriverResult {
    var resultLabel: String {
        if let publishedName { return publishedName.localizedDriverName }
        return kart.map { String(localized: "Карт №\($0)") } ?? String(localized: "Без имени")
    }

    // The label already includes the kart number for anonymous results.
    var secondaryKart: String? { publishedName == nil ? nil : kart }
}

extension ResultFact {
    var localizedLabel: String { label.localizedResultText }

    var localizedValue: String {
        switch label {
        case "Направление", "Погода", "Зачёт": value.localizedResultText
        default: value
        }
    }
}

extension LapResult {
    var localizedLabels: [String] { labels.map(\.localizedResultText) }
}

extension String {
    // Archive facts and lap flags keep their original keys for matching and comparisons.
    var localizedResultText: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }

    var localizedDriverName: String { self == "Без имени" ? String(localized: "Без имени") : self }
}
