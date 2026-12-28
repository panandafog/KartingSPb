import KartingCore
import SwiftUI

struct RankingsView: View {
    @Binding var track: RaceTrack
    let isSelected: Bool
    @Environment(\.archiveAPI) private var api
    @AppStorage("experimentalKartTrends") private var kartTrends = false
    @AppStorage("experimentalKartInsights") private var kartInsights = false
    @AppStorage("rankingCategory") private var category = Category.pilots
    @AppStorage("kartRankingPeriod") private var kartPeriod = TimingPeriod.fortnight

    var body: some View {
        NavigationStack {
            Group {
                switch category {
                case .pilots:
                    if track == .primo {
                        PrimoRecordsView(isSelected: isSelected)
                    } else {
                        PilotsView(track: track, isSelected: isSelected, usesActivityBox: usesActivityBox)
                    }
                case .karts:
                    KartsView(track: track, period: $kartPeriod, isSelected: isSelected, trends: kartTrends, insights: kartInsights)
                        .id([kartTrends, kartInsights])
                }
            }
            .clubPickerInset(track: $track)
            .navigationTitle("Рейтинг")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Рейтинг", selection: $category) {
                            Text("Пилоты").tag(Category.pilots)
                            Text("Карты").tag(Category.karts)
                        }
                    } label: {
                        Label(category == .pilots ? String(localized: "Пилоты") : String(localized: "Карты"), systemImage: "chevron.up.chevron.down")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel(String(localized: "Вид рейтинга"))
                }
            }
        }
        .id(track)
        .id(api)
    }

    private var usesActivityBox: Bool { api == .activityBox }

    private enum Category: String {
        case pilots, karts
    }
}

private struct PrimoRecordsView: View {
    @Environment(PrimoSession.self) private var session
    @State private var showPublic = false
    let isSelected: Bool

    var body: some View {
        switch session.status {
        case .signedIn(let ranking) where !showPublic:
            PrimoBestTimesView(ranking: ranking, isSelected: isSelected, showPublic: $showPublic)
        case .checking:
            List { LoadingRows("Проверка сессии Primo…", .pilot, count: 8) }
        default:
            PrimoPublicRecordsView(isSelected: isSelected, showPublic: $showPublic)
        }
    }
}

private struct PrimoPublicRecordsView: View {
    @Environment(\.appServices) private var services
    @Environment(PrimoSession.self) private var session
    let isSelected: Bool
    @Binding var showPublic: Bool
    @Environment(TabSnapshots.self) private var snapshots
    @State private var results: PrimoPublicResults?
    @State private var search = ""
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = results?.records ?? []
        let rosters = query.isEmpty ? [] : (results?.recentRosters ?? []).filter { roster in
            roster.names.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        List {
            Section {
                switch session.status {
                case .signedIn:
                    Button("Лучшие круги") { showPublic = false }
                case .unavailable(let message):
                    LoadErrorView(message: message) { Task { await session.restore() } }
                default:
                    if session.didExpire {
                        Text("Сессия Primo истекла. Войдите снова.").foregroundStyle(.secondary)
                    }
                    PrimoSignInButton()
                }
            }
            if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else if results == nil {
                LoadingRows("Загрузка рекордов…", .pilot, count: 8)
            } else if groups.isEmpty && query.isEmpty {
                Text("Результатов за этот период пока нет").foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                let records = group.records.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                if !records.isEmpty {
                    Section {
                        DataSourceNotice(group.source)
                        if let subtitle = group.subtitle { Text(subtitle).foregroundStyle(.secondary) }
                        let scale = LapTimeScale.leaderboard(records, time: \.lapTime)
                        ForEach(records) { record in
                            LabeledContent {
                                Text(ArchiveTime.formatted(record.lapTime)).lapTint(record.lapTime, in: scale)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(verbatim: "\(record.rank).")
                                    PilotPlaceholder(name: record.name, size: 32)
                                    Text(verbatim: record.name)
                                }
                            }
                            .monospacedDigit()
                        }
                    } header: {
                        Text(group.title)
                    }
                }
            }
            if !rosters.isEmpty {
                Section("Совпадения в недавних заездах") {
                    DataSourceNotice(.kartCenterArchive)
                    ForEach(rosters) { roster in
                        RaceLink(item: .archived(roster.heat, on: .primo))
                    }
                }
            } else if results != nil && !query.isEmpty && !groups.contains(where: { group in
                group.records.contains { $0.name.localizedCaseInsensitiveContains(query) }
            }) {
                Text("Совпадений в рейтинге и недавних заездах нет").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $search, prompt: "Имя пилота")
        .refreshable { await load() }
        .refreshTab(id: isSelected ? retry : nil, every: 300) {
            if let cached = snapshots.primo.value(for: .primo) {
                results = cached
                error = nil
            } else {
                await load()
            }
        }
    }

    private func load() async {
        error = nil
        do {
            let loaded = try await services.primoResults()
            try Task.checkCancellation()
            results = loaded
            snapshots.primo.save(loaded, for: .primo)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct PrimoBestTimesView: View {
    let ranking: PrimoBestTimesClient.Ranking
    let isSelected: Bool
    @Binding var showPublic: Bool
    @State private var query: PrimoBestTimesClient.Selection
    @State private var search = ""

    init(ranking: PrimoBestTimesClient.Ranking, isSelected: Bool, showPublic: Binding<Bool>) {
        self.ranking = ranking
        self.isSelected = isSelected
        _showPublic = showPublic
        _query = State(initialValue: .init(ranking))
    }

    var body: some View {
        List {
            Section {
                picker("Конфигурация трассы", filter: ranking.track, selection: $query.track)
                picker("Категория карта", filter: ranking.kart, selection: $query.kart)
                picker("Пол и вес", filter: ranking.gender, selection: $query.gender)
                periodPicker
                Button("Открытый рейтинг Primo") { showPublic = true }
            }
            PrimoBestTimesResults(query: query, isSelected: isSelected)
                .id(query)
        }
        .searchable(text: $search, prompt: "Имя пилота")
        .onSubmit(of: .search) { query.search = search.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onChange(of: search) { _, value in
            if value.isEmpty { query.search = "" }
        }
    }

    @ViewBuilder
    private func picker(_ title: LocalizedStringKey, filter: PrimoBestTimesClient.Filter, selection: Binding<String>) -> some View {
        if filter.options.count > 1 {
            Picker(title, selection: selection) {
                ForEach(filter.options) { option in
                    Text(verbatim: option.label).tag(option.id)
                }
            }
        }
    }

    @ViewBuilder
    private var periodPicker: some View {
        let options = ranking.period.options
        if options.contains(where: { $0.group != nil }) {
            let groups = options.compactMap(\.group).reduce(into: [String]()) { names, name in
                if !names.contains(name) { names.append(name) }
            }
            Menu {
                ForEach(options.filter { $0.group == nil }) { option in
                    selectPeriod(option)
                }
                ForEach(groups, id: \.self) { group in
                    Menu(group) {
                        ForEach(options.filter { $0.group == group }) { option in
                            selectPeriod(option)
                        }
                    }
                }
            } label: {
                LabeledContent("Период", value: options.first { $0.id == query.period }?.label ?? "")
            }
        } else {
            picker("Период", filter: ranking.period, selection: $query.period)
        }
    }

    private func selectPeriod(_ option: PrimoBestTimesClient.Option) -> some View {
        Button {
            query.period = option.id
        } label: {
            if option.id == query.period {
                Label(option.label, systemImage: "checkmark")
            } else {
                Text(verbatim: option.label)
            }
        }
    }
}

private struct PrimoBestTimesResults: View {
    @Environment(PrimoSession.self) private var session
    let query: PrimoBestTimesClient.Selection
    let isSelected: Bool
    @State private var rows: [PrimoBestTimesClient.Page.Row] = []
    @State private var total: Int?
    @State private var nextStart: Int? = 1
    @State private var memberFound: Bool?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        Section {
            DataSourceNotice(.apexBestTimes)
            if let total {
                LabeledContent("Результаты", value: total.formatted())
            }
            if memberFound == false {
                Text("Пилот с таким ником не найден").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                if let memberID = row.linkedMemberID {
                    NavigationLink {
                        PrimoPublishedPilotView(memberID: memberID, name: row.name)
                    } label: {
                        rankingRow(row)
                    }
                } else {
                    rankingRow(row)
                }
            }
            if let error {
                LoadErrorView(message: error) { Task { await loadPage() } }
            } else if let nextStart {
                LoadingIndicator("Загрузка рекордов…")
                    .id(nextStart)
                    .task(id: isSelected) {
                        if isSelected { await loadPage() }
                    }
                if rows.isEmpty { LoadingRows("Загрузка рекордов…", .pilot, count: 6) }
            } else if rows.isEmpty {
                Text("Результатов за этот период пока нет").foregroundStyle(.secondary)
            }
        } header: {
            Text("Лучшие круги")
                .refreshTab(id: isSelected && query.search.isEmpty ? query : nil, every: 300) {
                    if total != nil { await loadPage(reload: true) }
                }
        }
    }

    private func rankingRow(_ row: PrimoBestTimesClient.Page.Row) -> some View {
        LabeledContent {
            Text(verbatim: row.time).monospacedDigit()
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: "\(row.rank).").monospacedDigit().foregroundStyle(.secondary)
                PrimoMemberPortrait(name: row.name, memberID: row.linkedMemberID, isSelected: isSelected)
                VStack(alignment: .leading) {
                    Text(verbatim: row.name)
                    if let kart = row.kart {
                        Text(verbatim: kart).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func loadPage(reload: Bool = false) async {
        guard !loading, let start = reload ? 1 : nextStart else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let page = try await session.page(selection: query, start: start)
            try Task.checkCancellation()
            if reload {
                if total == page.total, rows.prefix(page.rows.count).elementsEqual(page.rows) { return }
                rows.removeAll()
            }
            let loadedRanks = Set(rows.map(\.rank))
            rows.append(contentsOf: page.rows.filter { !loadedRanks.contains($0.rank) })
            total = page.total
            if let found = page.memberFound { memberFound = found }
            nextStart = page.nextStart.flatMap { $0 > start ? $0 : nil }
        } catch {
            if reload && total != nil { return }
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
