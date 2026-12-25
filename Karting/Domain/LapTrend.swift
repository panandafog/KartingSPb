import KartingCore
import Foundation

extension ProgressPeriod {
    var title: String {
        switch self {
        case .day: String(localized: "День")
        case .week: String(localized: "Неделя")
        case .month: String(localized: "Месяц")
        case .year: String(localized: "Год")
        case .all: String(localized: "Все")
        }
    }
}
