import KartingCore
import SwiftUI

struct KartsView: View {
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var api
    let track: RaceTrack
    @Binding var period: TimingPeriod
    @Environment(TabSnapshots.self) private var snapshots
    let isSelected: Bool
    var trends = false
    var insights = false
    @AppStorage("kartRankingSort") private var sort = SortOrder.best
    @AppStorage("kartPaceMethod") private var method = KartPaceAdjustment.Method.balanced
    @AppStorage("kartPaceMinimumDrivers") private var filterDrivers = false
    @State private var results: [TimingRankingScope: Snapshot] = [:]
    @State private var activeLoads: [TimingRankingScope: UUID] = [:]

    private var scope: TimingRankingScope { TimingRankingScope(track: track, period: period) }
    private var usesActivityBox: Bool { api == .activityBox }

    var body: some View {
        List {
            Section {
                TimingPeriodPicker(period: $period)
                Picker("Сортировка", selection: $sort) {
                    Text("По лучшему").tag(SortOrder.best)
                    Text("По среднему").tag(SortOrder.average)
                    Text("С поправкой").tag(SortOrder.adjusted)
                }
                .pickerStyle(.segmented)
                if sort == .adjusted {
                    Picker("Метод расчёта", selection: $method) {
                        ForEach([KartPaceAdjustment.Method.balanced, .recent, .classic], id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    Toggle("От 3 пилотов", isOn: $filterDrivers)
                    Text(method.hint).font(.footnote).foregroundStyle(.secondary)
                }
            }
            rankingSection(scope)
        }
        .refreshable { await load(scope, refresh: true) }
        .refreshTab(id: isSelected ? scope : nil, every: 300) { [scope] in
            await load(scope)
        }
    }

    private func rankingSection(_ scope: TimingRankingScope) -> some View {
        Section {
            if let snapshot = results[scope], !snapshot.entries.isEmpty || activeLoads[scope] == nil {
                if !snapshot.entries.isEmpty {
                    if sort == .adjusted {
                        adjustedRows(snapshot.entries, scope: scope)
                    } else {
                        DataSourceNotice(sources: snapshot.sources)
                        rows(ordered(snapshot.entries), scope: scope)
                    }
                    if snapshot.canRetry {
                        Button("Повторить загрузку") { Task { await load(scope, refresh: true) } }
                    }
                } else if let failure = snapshot.failure {
                    LoadErrorView(message: failure) { Task { await load(scope, refresh: true) } }
                } else if snapshot.signInRequired {
                    Text("Войдите в аккаунт клуба на вкладке «Профиль».").foregroundStyle(.secondary)
                } else {
                    Text("Результатов за этот период пока нет").foregroundStyle(.secondary)
                }
            } else {
                LoadingRows("Загрузка рейтинга картов…", .kart, count: 6)
            }
        } header: {
            Text("Рейтинг картов")
        } footer: {
            if sort == .adjusted {
                Text("Сравнение по одному пилоту и дню с учётом известной конфигурации. Минус означает, что карт быстрее середины своей группы.")
            } else {
                Text("Среднее рассчитано из лучших кругов карта в каждом заезде. Рекорды без привязки к заезду учитываются в лучшем времени.")
            }
        }
    }

    @ViewBuilder private func adjustedRows(_ entries: [CombinedKartRanking], scope: TimingRankingScope) -> some View {
        let ranked = entries.filter { ($0.adjustments[method]?.drivers ?? 0) >= (filterDrivers ? 3 : 1) }
        let groups = Dictionary(grouping: ranked, by: { $0.adjustments[method]?.group ?? 0 })
        let unranked = entries.count - groups.values.reduce(0) { $0 + $1.count }
        if groups.isEmpty {
            if filterDrivers {
                Text("Нет картов со сравнениями от трёх пилотов. Попробуйте увеличить период или снять фильтр.").foregroundStyle(.secondary)
            } else {
                Text("Нет сопоставимых заездов с подтверждёнными пилотами.").foregroundStyle(.secondary)
            }
        }
        ForEach(groups.keys.sorted(), id: \.self) { group in
            let entries = groups[group, default: []].sorted {
                ($0.adjustments[method]?.percent ?? 0, Int($0.id) ?? Int.max, $0.id) <
                    ($1.adjustments[method]?.percent ?? 0, Int($1.id) ?? Int.max, $1.id)
            }
            if groups.count > 1 { Text("Группа сравнения \(group)").font(.headline) }
            DataSourceNotice(sources: entries.first?.adjustments[method]?.sources ?? [])
            rows(entries, scope: scope)
        }
        if !groups.isEmpty, unranked > 0 {
            Text("Без оценки: \(unranked)").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func rows(_ entries: [CombinedKartRanking], scope: TimingRankingScope) -> some View {
        let best = LapTimeScale(entries.map(\.bestLap))
        let average = LapTimeScale(entries.compactMap(\.averageLap))
        return ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            NavigationLink {
                if sort != .adjusted, !usesActivityBox, let archive = entry.archive {
                    TimingProfileView(reference: archive, initialPeriod: scope.period, rankingInsights: entry.insights)
                } else {
                    CombinedKartView(track: scope.track, period: scope.period, entry: entry, method: method,
                                     fleet: results[scope]?.entries ?? [],
                                     showTrends: trends && sort == .adjusted && period != .day, showInsights: insights)
                }
            } label: {
                kartRow(entry, rank: index + 1, best: best, average: average)
            }
        }
    }

    private func kartRow(_ entry: CombinedKartRanking, rank: Int, best: LapTimeScale, average: LapTimeScale) -> some View {
        let ranked = sort != .average || entry.averageLap != nil
        let name = String(localized: "Карт №\(entry.id)")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(ranked ? "\(rank). \(name)" : name).fontWeight(ranked && rank == 1 ? .semibold : .regular)
                Spacer()
                if sort == .adjusted, let adjusted = entry.adjustments[method] {
                    Text(adjusted.formatted).monospacedDigit()
                } else if let count = entry.heatCount {
                    Text("Заездов: \(count)").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                if sort == .adjusted, let adjusted = entry.adjustments[method] {
                    Text("Пилотов: \(adjusted.drivers) · Сопоставлений: \(adjusted.comparisons)")
                } else {
                    Text("Лучший \(ArchiveTime.formatted(entry.bestLap))").lapTint(entry.bestLap, in: best)
                    Spacer()
                    Text(String(localized: "Среднее \(entry.averageLap.map(ArchiveTime.formatted) ?? "—")"))
                        .lapTint(entry.averageLap, in: average)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            if sort == .adjusted, trends, let change = entry.trend?.change {
                Text("Изменение темпа · \(change.formatted)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func ordered(_ entries: [CombinedKartRanking]) -> [CombinedKartRanking] {
        entries.sorted { lhs, rhs in
            let first = sort == .average ? lhs.averageLap ?? Int.max : lhs.bestLap
            let second = sort == .average ? rhs.averageLap ?? Int.max : rhs.bestLap
            return (first, lhs.bestLap, Int(lhs.id) ?? Int.max, lhs.id) < (second, rhs.bestLap, Int(rhs.id) ?? Int.max, rhs.id)
        }
    }

    private func load(_ scope: TimingRankingScope, refresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        activeLoads[scope] = request
        defer { if activeLoads[scope] == request { activeLoads[scope] = nil } }
        async let archive = archiveInputs(for: scope, refresh: refresh)
        async let activity = usesActivityBox ? activityInputs(for: scope, refresh: refresh) : ActivityInputs()
        let (publicData, boxData) = await (archive, activity)
        guard !Task.isCancelled, activeLoads[scope] == request else { return }
        if let rows = publicData.rows, publicData.failure == nil, !publicData.cached {
            snapshots.karts.save(rows, for: scope)
        }
        let entries = await Task.detached(priority: .userInitiated) { [trends, insights] in
            KartRankingMerge.entries(archive: publicData.rows ?? [], finishes: boxData.finishes, observed: boxData.observations,
                                     published: boxData.published, for: scope, includeTrends: trends, includeInsights: insights)
        }.value
        guard !Task.isCancelled, activeLoads[scope] == request else { return }
        results[scope] = Snapshot(entries: entries, failure: publicData.failure ?? boxData.failure, signInRequired: boxData.signInRequired)
    }

    private func archiveInputs(for scope: TimingRankingScope, refresh: Bool) async -> ArchiveInputs {
        let cached = snapshots.karts.value(for: scope)
        if !refresh, let cached { return ArchiveInputs(rows: cached, cached: true) }
        do {
            return ArchiveInputs(rows: try await services.pilots.kartRankings(for: scope))
        } catch {
            return ArchiveInputs(rows: cached, failure: error.localizedDescription)
        }
    }

    private func activityInputs(for scope: TimingRankingScope, refresh: Bool) async -> ActivityInputs {
        async let observations = services.activityBoxKartObservations.kartStatistics(for: scope.period, on: scope.track)
        async let finishes = services.activityBoxObservedRaces.recordedRaces(on: scope.track)
        var inputs = ActivityInputs()
        do {
            if !refresh, let cached = snapshots.boxPilots.value(for: scope) {
                inputs.published = ActivityBoxKartRecord.group(cached)
            } else if let ranking = try await services.activityBoxAccounts.pilotRankings(on: scope.track, period: scope.period) {
                try Task.checkCancellation()
                snapshots.boxPilots.save(ranking, for: scope)
                inputs.published = ActivityBoxKartRecord.group(ranking)
            } else {
                inputs.signInRequired = true
            }
        } catch {
            inputs.failure = String(localized: "Не удалось загрузить рекорды клуба.")
        }
        inputs.observations = await observations
        inputs.finishes = await finishes
        return inputs
    }

    private struct ArchiveInputs {
        var rows: [KartRanking]?
        var cached = false
        var failure: String?
    }

    private struct ActivityInputs {
        var observations: [ActivityBoxObservedKart] = []
        var finishes: [ActivityBoxObservedRace] = []
        var published: [ActivityBoxKartRecord] = []
        var failure: String?
        var signInRequired = false
    }

    private struct Snapshot {
        let entries: [CombinedKartRanking]
        let failure: String?
        let signInRequired: Bool

        var sources: [DataSource] {
            entries.flatMap(\.sources).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }

        var canRetry: Bool { failure != nil || entries.contains(where: \.missingArchiveSample) }
    }

    private enum SortOrder: String {
        case best, average, adjusted
    }
}

private struct CombinedKartView: View {
    @Environment(\.demo) private var demo
    let track: RaceTrack
    let period: TimingPeriod
    let entry: CombinedKartRanking
    let method: KartPaceAdjustment.Method
    let fleet: [CombinedKartRanking]
    let showTrends: Bool
    let showInsights: Bool

    var body: some View {
        List {
            Section(period.title) {
                DataSourceNotice(sources: entry.sources)
                LabeledContent("Лучший круг", value: ArchiveTime.formatted(entry.bestLap)).monospacedDigit()
                if let average = entry.averageLap {
                    LabeledContent("Среднее по заездам", value: ArchiveTime.formatted(average)).monospacedDigit()
                }
                if let count = entry.heatCount { LabeledContent("Заездов", value: String(count)) }
            }
            if let adjusted = entry.adjustments[method] {
                Section("С поправкой на пилота") {
                    DataSourceNotice(sources: adjusted.sources)
                    LabeledContent("Метод расчёта") { Text(method.label) }
                    LabeledContent("Пилотов в сравнении", value: adjusted.drivers.formatted())
                    LabeledContent("Разница с группой", value: adjusted.formatted).monospacedDigit()
                    if showInsights {
                        let scores = fleet.compactMap { $0.adjustments[method] }.filter { $0.group == adjusted.group }
                        KartGroupPlot(current: adjusted.percent, values: scores.map(\.percent))
                    }
                    LabeledContent("Сопоставлений", value: adjusted.comparisons.formatted())
                }
            }
            if showInsights { KartInsightSections(number: entry.id, groups: entry.insights) }
            if showTrends { KartTrendSection(trend: entry.trend) }
            KartMatchSection(number: entry.id, matches: entry.matches, showVotes: showInsights)
            Section("Заезды") {
                if entry.heats.isEmpty { Text("Нет заездов с подтверждённым временем круга.").foregroundStyle(.secondary) }
                let scale = LapTimeScale(entry.heats.map(\.lapTime))
                ForEach(entry.heats) { result in
                    switch result.origin {
                    case .archive(let heat, _):
                        RaceLink(item: .archived(heat, on: track, bestLap: result.lapTime), scale: scale)
                    case .activityBox(let race):
                        RaceLink(item: .observed(race, bestLap: result.lapTime), scale: scale)
                    }
                }
            }
        }
        .navigationTitle("Карт №\(entry.id) · \(demo.name(for: track))")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct KartTrendSection: View {
    let trend: KartPaceAdjustment.Trend?

    var body: some View {
        Section {
            if let trend, let change = trend.change {
                Text(trend.daysPerWindow == 6 ? LocalizedStringKey("Последние 6 полных дней к предыдущим 6")
                     : LocalizedStringKey("Последние 3 полных дня к предыдущим 3"))
                    .font(.subheadline).foregroundStyle(.secondary)
                LabeledContent("Изменение времени круга", value: change.formatted).monospacedDigit()
                LabeledContent("Пилотов раньше и сейчас") {
                    Text("\(change.earlierDrivers) → \(change.recentDrivers)")
                }
                if change.percent != 0 {
                    LabeledContent("Совпадение по направлению") {
                        Text("\(change.agreeing) из \(change.opponents)")
                    }
                }
            } else {
                Text("Для оценки изменения темпа мало сопоставимых заездов.").foregroundStyle(.secondary)
            }
            if let trend {
                DisclosureGroup("Частые соперники") {
                    Text("Минимум три общих заезда в разные дни. Карты могут быть разных классов.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(trend.peers, id: \.kart) { peer in
                        LabeledContent("Карт №\(peer.kart)") { Text("Общих заездов: \(peer.heats)") }
                    }
                }
            }
        } header: {
            Text("Динамика карта · Эксперимент")
        } footer: {
            if trend?.change != nil {
                Text("Минус означает ускорение относительно тех же картов. Учитываем порядок заездов. Состав пилотов мог измениться.")
            }
        }
    }
}

private extension KartPaceAdjustment.Trend.Change {
    var formatted: String {
        (percent / 100).formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    }
}

private struct KartMatchSection: View {
    let number: String
    let matches: [KartPaceAdjustment.HeadToHead]
    let showVotes: Bool
    @State private var opponent: String?

    var body: some View {
        if let match = matches.first(where: { $0.opponent == opponent }) ?? matches.first {
            Section {
                Picker("Сравнить с", selection: Binding(get: { match.opponent }, set: { opponent = $0 })) {
                    ForEach(matches, id: \.opponent) { row in
                        Text("Карт №\(row.opponent)").tag(row.opponent)
                    }
                }
                .pickerStyle(.menu)
                LabeledContent("Разница для №\(number)") { gap(match.gapMS) }
                if showVotes {
                    KartVoteBar(number: number, match: match)
                } else {
                    LabeledContent("Быстрее на №\(number)", value: String(localized: "\(match.wins) из \(match.drivers)"))
                    LabeledContent("Быстрее на №\(match.opponent)", value: String(localized: "\(match.losses) из \(match.drivers)"))
                    if match.ties > 0 { LabeledContent("Одинаковое время", value: String(localized: "\(match.ties) из \(match.drivers)")) }
                }
                if let earlier = match.earlier {
                    LabeledContent("Сначала №\(number) · пилотов \(earlier.drivers)") { gap(earlier.gapMS) }
                }
                if let later = match.later {
                    LabeledContent("Сначала №\(match.opponent) · пилотов \(later.drivers)") { gap(later.gapMS) }
                }
            } header: {
                Text("Прямое сравнение")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if match.drivers < 3 { Text("Меньше трёх общих пилотов. Данных мало.").bold() }
                    if let first = match.earlier?.gapMS, let second = match.later?.gapMS,
                       min(first, second) < 0, max(first, second) > 0 {
                        Text("При обратном порядке заездов быстрее оказался другой карт.").bold()
                    }
                    Text("Один пилот даёт один голос. Показана медианная разница за один и тот же день. Минус означает, что выбранный карт быстрее.")
                }
            }
        }
    }

    private func gap(_ ms: Int) -> some View {
        let seconds = (Double(ms) / 1000).formatted(.number.precision(.fractionLength(3)).sign(strategy: .always(includingZero: false)))
        return Text("\(seconds) с").monospacedDigit()
    }
}

private extension KartPaceAdjustment.Score {
    var formatted: String {
        (percent / 100).formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    }
}

struct TimingPeriodPicker: View {
    @Binding var period: TimingPeriod

    var body: some View {
        Picker("Период", selection: $period) {
            ForEach(TimingPeriod.allCases) { period in
                Text(period.title).tag(period)
            }
        }
        .pickerStyle(.segmented)
    }
}

private extension KartPaceAdjustment.Method {
    var label: LocalizedStringKey {
        switch self {
        case .balanced: "Сбалансированный"
        case .recent: "Свежие заезды"
        case .classic: "Классический"
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .balanced: "У больших разрывов меньше вес. При малом числе сравнений оценка ближе к среднему по группе."
        case .recent: "Как в сбалансированном режиме, но каждые два дня вес старых заездов уменьшается вдвое."
        case .classic: "Все дни равнозначны. Один необычно медленный заезд может сильно повлиять на оценку."
        }
    }
}
