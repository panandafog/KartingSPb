import SwiftUI

struct PrimoPersonalResults: View {
    @Environment(PrimoSession.self) private var session
    @State private var profile: PrimoMemberProfile?
    @State private var failure: String?
    @State private var attempt = 0
    let nickname: String?

    var body: some View {
        Section {
            DataSourceNotice(.apexMemberProfile)
            if let name = profile?.nickname ?? nickname, !name.isEmpty {
                LabeledContent("Пилот", value: name)
            }
            if let profile {
                let level = [profile.skill, profile.skillPoints].compactMap { $0 }.joined(separator: " · ")
                value("Уровень пилота", level.isEmpty ? nil : level)
                value("Заезды", profile.sessions)
                value("Гонки", profile.races)
                value("Круги", profile.lapCount)
                value("Дистанция", profile.distance)
            } else if let failure {
                LoadErrorView(message: failure) { attempt += 1 }
            } else {
                LoadingIndicator("Загрузка профиля…")
            }
        }
        .task(id: attempt) { await load() }
        if let profile {
            if profile.lastBestLap != nil || profile.lastRank != nil || !profile.lastLaps.isEmpty {
                Section("Последний заезд") {
                    value("Место", profile.lastRank)
                    value("Лучший круг", profile.lastBestLap.map(ArchiveTime.formatted))
                    if !profile.lastLaps.isEmpty {
                        DisclosureGroup("Круги последнего заезда") {
                            ForEach(profile.lastLaps) { lap in
                                LabeledContent(lap.number.formatted(), value: ArchiveTime.formatted(lap.milliseconds))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
            if let pageSize = profile.historyPageSize {
                PrimoPersonalRaceHistory(pageSize: pageSize)
            }
        }
    }

    @ViewBuilder
    private func value(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value { LabeledContent(label, value: value) }
    }

    private func load() async {
        failure = nil
        do {
            let loaded = try await session.memberProfile()
            try Task.checkCancellation()
            profile = loaded
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct PrimoPersonalRaceHistory: View {
    @Environment(PrimoSession.self) private var session
    @State private var races: [PrimoPersonalRace] = []
    @State private var nextStart: Int? = 1
    @State private var loading = false
    @State private var failure: String?
    let pageSize: Int

    var body: some View {
        Section("Мои заезды") {
            ForEach(races) { race in
                NavigationLink {
                    PrimoPersonalRaceDetails(race: race)
                } label: {
                    LabeledContent {
                        if let bestLap = race.bestLap {
                            Text(verbatim: bestLap).monospacedDigit()
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: race.name)
                            let subtitle = [race.date, race.track, race.kart].compactMap { $0 }.joined(separator: " · ")
                            if !subtitle.isEmpty {
                                Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let failure {
                LoadErrorView(message: failure) { Task { await loadPage() } }
            } else if let nextStart {
                LoadingIndicator("Загрузка заездов…")
                    .id(nextStart)
                    .task { await loadPage() }
            } else if races.isEmpty {
                Text("Заездов пока нет").foregroundStyle(.secondary)
            }
        }
    }

    private func loadPage() async {
        guard let start = nextStart, !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await session.memberHistory(start: start, count: pageSize)
            var seen = Set(races.map(\.id))
            races.append(contentsOf: page.races.filter { seen.insert($0.id).inserted })
            nextStart = page.nextStart.flatMap { $0 > start ? $0 : nil }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct PrimoPersonalRaceDetails: View {
    @Environment(PrimoSession.self) private var session
    @State private var standings: [PrimoPersonalStanding]?
    @State private var failure: String?
    @State private var attempt = 0
    let race: PrimoPersonalRace

    var body: some View {
        List {
            Section {
                DataSourceNotice(.apexMemberProfile)
                if let date = race.date { LabeledContent("Дата", value: date) }
                if let track = race.track { LabeledContent("Трасса", value: track) }
                if let kart = race.kart { LabeledContent("Карт", value: kart) }
                if let rank = race.rank { LabeledContent("Место", value: rank) }
                if let bestLap = race.bestLap { LabeledContent("Лучший круг", value: bestLap) }
            }
            Section("Участники") {
                if let standings {
                    if standings.isEmpty { Text("Результатов пока нет").foregroundStyle(.secondary) }
                    ForEach(standings.indices, id: \.self) { index in
                        standingRow(standings[index])
                    }
                } else if let failure {
                    LoadErrorView(message: failure) { attempt += 1 }
                } else {
                    LoadingIndicator("Загрузка протокола…")
                }
            }
        }
        .navigationTitle(race.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            failure = nil
            do {
                standings = try await session.memberStandings(race: race)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func standingRow(_ standing: PrimoPersonalStanding) -> some View {
        LabeledContent {
            if let bestLap = standing.bestLap {
                Text(verbatim: bestLap).monospacedDigit()
            }
        } label: {
            VStack(alignment: .leading) {
                let name = standing.rank.map { "\($0). \(standing.name)" } ?? standing.name
                Text(verbatim: name)
                    .foregroundStyle(standing.isMe ? Color.accentColor : Color.primary)
                if let kart = standing.kart {
                    Text(verbatim: kart).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
