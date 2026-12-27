import KartingCore
import SwiftUI

struct ClubHoursView: View {
    @Environment(\.locale) private var locale
    let hours: ClubDashboardItem.Schedule?
    let failedHours: Bool

    var body: some View {
        DisclosureGroup {
            DataSourceNotice(.activityBoxClub)
            if failedHours {
                Text("Не удалось загрузить часы работы.")
            } else if let hours {
                if hours.days.isEmpty { Text("Нет расписания") }
                ForEach(Array(hours.days.enumerated()), id: \.offset) { _, day in
                    LabeledContent(day.weekdayName(in: locale), value: day.displayHours(closed: hours.closed))
                        .fontWeight(day.isCurrent == true ? .bold : .regular)
                }
            } else {
                LoadingIndicator("Загрузка…")
            }
        } label: {
            LabeledContent("Часы работы", value: todayHours)
        }
        .disclosureGroupStyle(ClubHoursDisclosureStyle())
    }

    private var todayHours: String {
        guard !failedHours, let hours, let today = hours.days.first(where: { $0.isCurrent == true }) else { return "" }
        return today.displayHours(closed: hours.closed)
    }
}

private struct ClubHoursDisclosureStyle: DisclosureGroupStyle {
    @ScaledMetric private var iconSize: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation { configuration.isExpanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .frame(width: iconSize)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(configuration.isExpanded ? Text("Свернуть") : Text("Показать расписание"))
        if configuration.isExpanded { configuration.content }
    }
}

extension ClubDashboardItem.Schedule.Day {
    // The dashboard sends weekday names, not a weekday number or a guaranteed week order.
    private static let weekdays: [String: Int] = {
        var result: [String: Int] = [:]
        var calendar = Calendar(identifier: .gregorian)
        for language in ["ru", "en"] {
            calendar.locale = Locale(identifier: language)
            for symbols in [calendar.weekdaySymbols, calendar.shortWeekdaySymbols] {
                for (index, name) in symbols.enumerated() {
                    result[name.lowercased().trimmingCharacters(in: .punctuationCharacters)] = index
                }
            }
        }
        return result
    }()

    func weekdayName(in locale: Locale) -> String {
        let key = day.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters)
        guard let index = Self.weekdays[key.lowercased()] else { return day }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols[index].capitalized(with: locale)
    }

    func displayHours(closed: String?) -> String {
        guard let text = value ?? closed else { return "—" }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "closed", "закрыто", "выходной": return String(localized: "Закрыто")
        default: return text
        }
    }
}
