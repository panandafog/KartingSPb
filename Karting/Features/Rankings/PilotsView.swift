import KartingCore
import SwiftUI

struct PilotsView: View {
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    let track: RaceTrack
    @Environment(TabSnapshots.self) private var snapshots
    @State private var rankings: [TimingRankingScope: [PilotRanking]] = [:]
    let isSelected: Bool
    let usesActivityBox: Bool
    @AppStorage("pilotRankingPeriod") private var period = TimingPeriod.fortnight
    @State private var searchText = ""
    @State private var errors: [TimingRankingScope: String] = [:]
    @State private var recentPilots: [Pilot]?
    @State private var recentError = false
    @State private var searchRetry = 0
    @State private var activityBoxRankings: [TimingRankingScope: [ActivityBoxPilotRanking]] = [:]
    @State private var activityBoxIssues: [TimingRankingScope: String] = [:]
    @State private var activityBoxSearchState: ActivityBoxDirectoryState = .loading
    @State private var activityBoxSearchRetry = 0

    private var scope: TimingRankingScope { TimingRankingScope(track: track, period: period) }
    private var searchingByName: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var searchingActivityBox: Bool { usesActivityBox && searchingByName }
    private var searchingArchive: Bool { searchingByName && !usesActivityBox }

    var body: some View {
        let matchedFavorites = library.unifiedFavorites(on: track).filter { $0.matches(searchText) }
        let favoriteIDs = Set(matchedFavorites.compactMap { $0.archive?.reference })
        let showStandard = !usesActivityBox || activityBoxIssues[scope] != nil
        let ranked = showStandard
            ? rankings[scope]?.filter { matches($0.pilot) && (!searchingByName || !favoriteIDs.contains($0.id)) } ?? []
            : []
        let activityBoxMatches = activityBoxSearchState.directory?.matching(searchText) ?? []
        let unidentifiedMatches = activityBoxSearchState.directory?.unidentifiedMatching(searchText) ?? []
        let listed = favoriteIDs.union(ranked.map(\.id))
        let extra = recentPilots?.filter { matches($0) && !listed.contains($0.id) } ?? []
        return List {
            if usesActivityBox && !searchingByName {
                Section {
                    NavigationLink(String(localized: "Каталог пилотов Activity Box")) {
                        ActivityBoxPilotDirectoryView(track: track)
                    }
                }
            } else if track == .drive {
                Section {
                    NavigationLink(String(localized: "Поиск по архиву заездов")) {
                        ArchivedPilotSearchView(track: track, initialSearch: searchText)
                            .navigationTitle("Поиск пилотов")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
            PilotFavoritesSection(track: track, search: searchText)

            if searchingActivityBox {
                activityBoxSearch(activityBoxMatches, unidentified: unidentifiedMatches)
                ActivityBoxPilotSearchSupplement(track: track, query: searchText, listedIDs: Set(activityBoxMatches.map(\.id)))
            }
            if !searchingActivityBox || showStandard {
                rankingSection(standardEntries: ranked, showStandard: showStandard)
            }
            if searchingArchive {
                Section("Участники недавних заездов") {
                    if recentPilots != nil { DataSourceNotice(.publicArchive) }
                    if recentError {
                        Button("Повторить поиск в архиве") { searchRetry += 1 }
                    } else if recentPilots == nil {
                        LoadingIndicator("Поиск в архиве…")
                    } else if extra.isEmpty && ranked.isEmpty && activityBoxMatches.isEmpty
                                && unidentifiedMatches.isEmpty && matchedFavorites.isEmpty {
                        Text("Совпадений в рейтинге и недавних заездах нет")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(extra) { pilot in
                        pilotRow(pilot)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Имя пилота")
        .refreshable { await load(scope) }
        .refreshTab(id: isSelected ? scope : nil, every: 300) { [scope] in
            await load(scope, refresh: false)
        }
        .task(id: searchingArchive ? searchRetry : nil) {
            if searchingArchive, recentPilots == nil { await loadRecentPilots() }
        }
        .task(id: isSelected && searchingActivityBox ? activityBoxSearchRetry : nil) {
            if isSelected && searchingActivityBox { await loadActivityBoxSearch() }
        }
    }

    private func rankingSection(standardEntries: [PilotRanking], showStandard: Bool) -> some View {
        Section("Лучшие круги") {
            TimingPeriodPicker(period: $period)
            if let message = activityBoxIssues[scope] {
                Text(message).foregroundStyle(.secondary)
                Button("Обновить Activity Box") { Task { await load(scope) } }
            }
            if showStandard {
                if rankings[scope] != nil { DataSourceNotice(.publicArchive) }
                standardRankingRows(standardEntries)
            } else if let entries = activityBoxRankings[scope] {
                DataSourceNotice(.activityBoxRanking)
                if entries.isEmpty {
                    Text("Результатов пока нет").foregroundStyle(.secondary)
                }
                activityBoxRows(entries, range: period.title)
            } else if activityBoxIssues[scope] == nil {
                LoadingRows("Загрузка рейтинга Activity Box…", .pilot, count: 6)
            }
        }
    }

}

private extension PilotsView {
    func activityBoxSearch(_ matches: [ActivityBoxDirectoryPilot], unidentified: [ActivityBoxPilotRanking]) -> some View {
        Section("Пилоты Activity Box") {
            switch activityBoxSearchState {
            case .loading:
                LoadingRows("Загрузка каталога…", .pilot, count: 6)
            case .results(let directory):
                DataSourceNotice(sources: directory.dataSources)
                if matches.isEmpty && unidentified.isEmpty {
                    Text("Совпадений в рейтингах и среди победителей нет").foregroundStyle(.secondary)
                }
                let scale = LapTimeScale(matches.compactMap(\.bestLap))
                ForEach(matches) { pilot in
                    ActivityBoxDirectoryPilotLink(track: track, pilot: pilot, scale: scale)
                }
                if !unidentified.isEmpty {
                    Text("Записи без ID пилота").font(.subheadline).foregroundStyle(.secondary)
                    let unknownScale = LapTimeScale(unidentified.compactMap(\.lapTime))
                    ForEach(unidentified, id: \.self) { ActivityBoxUnidentifiedRecordRow(record: $0, scale: unknownScale) }
                }
                if directory.hasMissingSources {
                    Button("Обновить каталог") { activityBoxSearchRetry += 1 }
                }
            case .signInRequired:
                Text("Войдите в Activity Box во вкладке «Профиль».").foregroundStyle(.secondary)
            case .failed:
                Button("Повторить поиск в Activity Box") { activityBoxSearchRetry += 1 }
            }
        }
    }

    func activityBoxRows(_ entries: [ActivityBoxPilotRanking], range: String) -> some View {
        let scale = LapTimeScale.leaderboard(entries, time: \.lapTime)
        return ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            if let personID = entry.pilotID {
                NavigationLink {
                    let pilot = ActivityBoxFavoritePilot(track: track, id: personID, name: entry.displayName)
                    let identity = PilotIdentity(archive: nil, activityBox: pilot)
                    let details = PilotCardDetails(pilot: pilot, ranking: entry, range: range, times: recordTimes(for: personID))
                    AnyView(PilotCardView(identity: identity, details: details))
                } label: {
                    activityBoxRow(entry, scale: scale)
                }
            } else {
                activityBoxRow(entry, scale: scale)
            }
        }
    }

    func recordTimes(for personID: String) -> [ResultFact] {
        let historical = activityBoxSearchState.directory?.pilots.first { $0.id == personID }?.lapTimes ?? []
        let current = TimingPeriod.allCases.compactMap { period -> ResultFact? in
            if period == .fortnight && historical.contains(where: { $0.label == ActivityBoxRankingWindow.fortnight.title }) { return nil }
            let scope = TimingRankingScope(track: track, period: period)
            guard let record = activityBoxRankings[scope]?.first(where: { $0.pilotID == personID }), let time = record.lapTime else {
                return nil
            }
            return ResultFact(label: period.title, value: ArchiveTime.formatted(time))
        }
        return current + historical
    }

    @ViewBuilder
    private func standardRankingRows(_ ranked: [PilotRanking]) -> some View {
        if let error = errors[scope] {
            LoadErrorView(message: error) { Task { await load(scope) } }
        } else if rankings[scope] != nil {
            if ranked.isEmpty && !searchingByName {
                Text("Результатов пока нет").foregroundStyle(.secondary)
            }
            let scale = LapTimeScale.leaderboard(ranked, time: \.bestLap)
            ForEach(ranked) { entry in
                pilotRow(entry.pilot, bestLap: entry.bestLap, scale: scale)
            }
        } else {
            LoadingRows("Загрузка пилотов…", .pilot, count: 6)
        }
    }

    private func matches(_ pilot: Pilot) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return matches(pilot.displayName) ||
            pilot.nickname?.localizedStandardContains(query) == true || String(pilot.reference.id) == query
    }

    private func matches(_ name: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedStandardContains(query)
    }

    private func activityBoxRow(_ entry: ActivityBoxPilotRanking, scale: LapTimeScale) -> some View {
        let pilot = entry.pilotID.map { ActivityBoxFavoritePilot(track: track, id: $0, name: entry.displayName) }
        return HStack(spacing: 10) {
            Text("\(entry.position).").monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 26, alignment: .trailing)
            ActivityBoxPortrait(pilot: pilot, size: 32, fallbackName: entry.displayName)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayName)
                let info = [
                    entry.kart.flatMap { $0.isEmpty ? nil : String(localized: "Карт №\($0)") },
                    entry.recordedAt?.formatted(ArchiveTime.displayDate)
                ].compactMap { $0 }
                if !info.isEmpty {
                    Text(info.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let time = entry.lapTime {
                Text(ArchiveTime.formatted(time)).monospacedDigit().lapTint(time, in: scale)
            }
        }
    }

    private func pilotRow(_ pilot: Pilot, bestLap: Int? = nil, scale: LapTimeScale = .empty) -> some View {
        let favorite = library.isFavorite(pilot.reference)
        let me = library.isMe(pilot.reference)
        return NavigationLink {
            AnyView(PilotCardView(archive: pilot))
        } label: {
            HStack(spacing: 12) {
                ActivityBoxPortrait(pilot: library.activityBoxPilot(for: pilot.reference), size: 32, fallbackName: pilot.displayName)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(pilot.displayName)
                        if me { Text("Вы").font(.caption).foregroundStyle(.tint) }
                    }
                    if let nickname = pilot.nickname {
                        Text(nickname).font(.caption).foregroundStyle(.secondary)
                    }
                    if searchingByName {
                        Text("ID \(pilot.reference.id)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if favorite {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "В избранном"))
                }
                if let bestLap {
                    Text(ArchiveTime.formatted(bestLap)).monospacedDigit()
                        .lapTint(bestLap, in: scale)
                }
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button {
                library.toggleFavorite(pilot)
            } label: {
                Label(favorite ? String(localized: "Убрать") : String(localized: "В избранное"), systemImage: favorite ? "star.slash" : "star")
            }
            .tint(Color.accentColor)
        }
    }

    private func load(_ scope: TimingRankingScope, refresh: Bool = true) async {
        guard !Task.isCancelled else { return }
        if usesActivityBox {
            if !refresh, let cached = snapshots.boxPilots.value(for: scope) {
                activityBoxRankings[scope] = cached
                activityBoxIssues[scope] = nil
                return
            }
            do {
                if let entries = try await services.activityBoxAccounts.pilotRankings(on: scope.track, period: scope.period) {
                    try Task.checkCancellation()
                    snapshots.boxPilots.save(entries, for: scope)
                    library.indexResults(on: scope.track, rankings: entries)
                    activityBoxRankings[scope] = entries
                    activityBoxIssues[scope] = nil
                    return
                }
                try Task.checkCancellation()
                activityBoxIssues[scope] = String(localized: "Войдите в Activity Box во вкладке «Профиль».")
            } catch {
                guard !Task.isCancelled else { return }
                activityBoxIssues[scope] = String(localized: "Не удалось загрузить рейтинг Activity Box.")
            }
            activityBoxRankings[scope] = nil
        }
        errors[scope] = nil
        if !refresh, let cached = snapshots.pilots.value(for: scope) {
            rankings[scope] = cached
            return
        }
        do {
            let entries = try await services.pilots.pilotRankings(for: scope)
            try Task.checkCancellation()
            rankings[scope] = entries
            snapshots.pilots.save(entries, for: scope)
            for entry in entries {
                if let name = entry.pilot.name { library.updateName(name, for: entry.id, onlyIfMissing: true) }
            }
        } catch {
            if !Task.isCancelled { errors[scope] = error.localizedDescription }
        }
    }

    private func loadActivityBoxSearch() async {
        activityBoxSearchState = .loading
        do {
            let directory = try await services.activityBoxAccounts.pilotDirectory(on: track)
            try Task.checkCancellation()
            if let directory { library.indexResults(on: track, rankings: directory.rankingRecords) }
            activityBoxSearchState = directory.map(ActivityBoxDirectoryState.results) ?? .signInRequired
        } catch {
            if !Task.isCancelled { activityBoxSearchState = .failed }
        }
    }

    private func loadRecentPilots() async {
        recentError = false
        do {
            let entries = try await services.pilots.recentPilots(for: track)
            try Task.checkCancellation()
            recentPilots = entries
        } catch {
            if !Task.isCancelled { recentError = true }
        }
    }

}
