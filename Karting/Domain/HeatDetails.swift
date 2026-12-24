import KartingCore
import Foundation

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
