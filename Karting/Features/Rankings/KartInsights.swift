import KartingCore
import SwiftUI

struct KartInsightSections: View {
    let number: String
    let groups: [KartPaceAdjustment.Insight]
    @Environment(\.locale) private var locale
    @State private var selected = 0

    var body: some View {
        if let group = groups.indices.contains(selected) ? groups[selected] : groups.first {
            let row = group.benchmark
            Section {
                if groups.count > 1 {
                    Picker("Выборка", selection: $selected) {
                        ForEach(groups.indices, id: \.self) { index in
                            Text(scope(groups[index].benchmark)).tag(index)
                        }
                    }
                    .pickerStyle(.menu)
                } else if let layout = row.configuration, !layout.isEmpty {
                    LabeledContent("Конфигурация", value: layout)
                }
                DataSourceNotice(row.source)
                KartReferenceTimes(row: row).id("times-\(selected)")
                if row.days > 1 { KartDailyChart(row: row).id("days-\(selected)") }
            } header: {
                Text("Аналитика карта · Эксперимент")
            } footer: {
                Text("Учитываются только заезды с известными пилотами. Рекорд в рейтинге может отличаться.")
            }
            if !group.swaps.isEmpty {
                KartSwapSection(number: number, swaps: group.swaps).id("swaps-\(selected)")
            }
            if !group.rotations.isEmpty {
                KartRotationSection(number: number, rotations: group.rotations).id("series-\(selected)")
            }
        }
    }

    private func scope(_ row: KartPaceAdjustment.Benchmark) -> String {
        let origin = row.source == .activityBoxSaved
            ? String(localized: "Сохранённые заезды", locale: locale)
            : String(localized: "Архив заездов", locale: locale)
        guard let layout = row.configuration, !layout.isEmpty else { return origin }
        return "\(origin) · \(layout)"
    }
}

private struct KartReferenceTimes: View {
    let row: KartPaceAdjustment.Benchmark

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let time = row.threeDriverMS {
                Text(ArchiveTime.formatted(time))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                Text("Минимум три пилота проехали за это время или быстрее.").font(.subheadline)
            }
            Text("Пилотов: \(row.drivers) · Дней с заездами: \(row.days)")
                .font(.caption).foregroundStyle(.secondary)
        }
        if row.threeDriverMS != nil {
            DisclosureGroup("Как получено время") {
                LabeledContent("Лучший круг в выборке", value: ArchiveTime.formatted(row.fastestMS)).monospacedDigit()
                if let second = row.secondDriverMS {
                    LabeledContent("Второй пилот", value: ArchiveTime.formatted(second)).monospacedDigit()
                }
                if let third = row.threeDriverMS {
                    LabeledContent("Третий пилот", value: ArchiveTime.formatted(third)).monospacedDigit()
                }
                Text("Берём лучший круг каждого пилота и показываем третий результат. Один пилот не может занять несколько мест.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private typealias Exchanges = KartPaceAdjustment.Crossovers

private struct KartSwapSection: View {
    let number: String
    let swaps: [Exchanges.Swap]
    @Environment(\.locale) private var locale
    @State private var index = 0

    var body: some View {
        if let pair = swaps.indices.contains(index) ? swaps[index] : swaps.first {
            Section {
                if swaps.count > 1 {
                    Picker("Обмен", selection: $index) {
                        ForEach(swaps.indices, id: \.self) { item in
                            let swap = swaps[item]
                            Text(verbatim: "№\(swap.opponent) · \(startLabel(swap.firstStart, locale: locale))").tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: "№\(number) ↔ №\(pair.opponent)").font(.headline)
                    Text(startLabel(pair.firstStart, end: pair.lastStart, locale: locale)).font(.caption).foregroundStyle(.secondary)
                    let limit = max(abs(pair.kartFirstMS), abs(pair.opponentFirstMS))
                    KartDeltaBar(label: "№\(number) → №\(pair.opponent)", gap: pair.kartFirstMS, limit: limit)
                    KartDeltaBar(label: "№\(pair.opponent) → №\(number)", gap: pair.opponentFirstMS, limit: limit)
                    LabeledContent("Средняя разница для №\(number)") { kartGap(pair.gapMS, locale: locale) }
                        .monospacedDigit().font(.subheadline.bold())
                    if pair.agree {
                        Text("Оба пилота быстрее на №\(pair.gapMS < 0 ? number : pair.opponent).").font(.subheadline)
                    } else if pair.kartFirstMS == 0 || pair.opponentFirstMS == 0 {
                        Text("Есть совпадение времён на двух картах.").font(.subheadline)
                    } else {
                        Text("Пилоты показали лучшие времена на разных картах.").font(.subheadline)
                    }
                }
            } header: {
                Text("Обмен картами")
            } footer: {
                Text("Между стартами прошло до 45 минут. Стрелки показывают порядок смены картов. Минус означает, что №\(number) был быстрее.")
            }
        }
    }
}

private struct KartRotationSection: View {
    let number: String
    let rotations: [Exchanges.Rotation]
    @Environment(\.locale) private var locale
    @State private var index = 0

    var body: some View {
        if let series = rotations.indices.contains(index) ? rotations[index] : rotations.first,
           let current = series.entries.first(where: { $0.kart == number }) {
            Section {
                if rotations.count > 1 {
                    Picker("Серия", selection: $index) {
                        ForEach(rotations.indices, id: \.self) { item in
                            Text(startLabel(rotations[item].firstStart, locale: locale)).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(startLabel(series.firstStart, end: series.lastStart, locale: locale)).font(.caption).foregroundStyle(.secondary)
                    Text("Каждый из \(series.entries.count) пилотов проехал на каждом карте.").font(.subheadline)
                    let mean = ArchiveTime.formatted(Int(series.meanMS.rounded()))
                    LabeledContent("Среднее по серии", value: mean).font(.subheadline.bold()).monospacedDigit()
                    let limit = series.entries.map { abs($0.deltaMS) }.max() ?? 0
                    ForEach(series.entries, id: \.kart) { entry in
                        KartDeltaBar(label: "№\(entry.kart)", gap: entry.deltaMS, limit: limit, emphasized: entry.kart == number)
                    }
                }
                let ranks = current.rankRange
                let range = ranks.lowerBound == ranks.upperBound ? String(ranks.lowerBound) : "\(ranks.lowerBound)–\(ranks.upperBound)"
                LabeledContent("Место №\(number) при пересчёте", value: range).monospacedDigit()
            } header: {
                Text("Полная смена картов")
            } footer: {
                Text("Минус означает, что карт быстрее среднего по серии. При пересчёте по очереди исключаем одного пилота или один заезд.")
            }
        }
    }
}

private func startLabel(_ date: Date, end: Date? = nil, locale: Locale) -> String {
    let day = date.formatted(Date.FormatStyle(locale: locale, timeZone: ArchiveTime.moscow).day().month(.abbreviated))
    let clock = ArchiveTime.displayClock.locale(locale)
    let start = date.formatted(clock)
    let finish = end.map { "–" + $0.formatted(clock) } ?? ""
    return "\(day) · \(start)\(finish)"
}

func kartGap(_ milliseconds: Double, locale: Locale) -> Text {
    let rounded = milliseconds.rounded()
    let style = FloatingPointFormatStyle<Double>.number.locale(locale).precision(.fractionLength(3)).sign(strategy: .always(includingZero: false))
    let seconds = (rounded / 1000).formatted(style)
    return Text("\(seconds) с")
}
