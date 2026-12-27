import KartingCore
import Charts
import SwiftUI

struct PrimoPersonalResults: View {
    @Environment(PrimoSession.self) private var session
    @State private var profile: PrimoMemberProfile?
    @State private var card = PrimoCardState()
    @State private var portrait: UIImage?
    @State private var failure: String?
    @State private var attempt = 0
    let nickname: String?
    var linkedMemberID: String?

    private var name: String { profile?.nickname ?? nickname ?? String(localized: "Пилот") }
    private var portraitURL: URL? { card.portrait ?? profile?.portrait }

    var body: some View {
        Section {
            ProfileHeader(name: name, payload: card.payload,
                          waitingForCode: linkedMemberID == nil && card.loading,
                          label: "Карта участника", expanded: $card.expanded) { size in
                avatar(size: size)
            }
            .sheet(isPresented: $card.expanded) {
                PrimoMemberCardSheet(name: name, portrait: portrait, card: card)
            }
            .refreshTab(id: attempt, every: 120) { await load() }
            .task(id: card.request) {
                if linkedMemberID == nil { await card.load { try await session.memberCard() } }
            }
            .task(id: portraitURL) { await loadPortrait() }
        }
        DataSourceNotice(sources: card.payload == nil ? [.apexMemberProfile] : [.apexMemberProfile, .apexMemberCard])
        if card.failed {
            Button("Повторить загрузку карты", action: card.refresh)
        }
        if linkedMemberID == nil { PrimoProgressView() }
        Section("Статистика") {
            DataSourceNotice(.apexMemberProfile)
            if let profile {
                let level = [profile.skill, profile.skillPoints].compactMap { $0 }.joined(separator: " · ")
                value("Уровень пилота", level.isEmpty ? nil : level)
                value("Заезды", profile.sessions)
                value("Гонки", profile.races)
                value("Круги", profile.lapCount)
                value("Дистанция", profile.distance)
                if let failure {
                    HStack {
                        Text(failure).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Повторить") { attempt += 1 }
                    }
                }
            } else if let failure {
                LoadErrorView(message: failure) { attempt += 1 }
            } else {
                LoadingRows("Загрузка профиля…", .fact)
            }
        }
        if let profile {
            if linkedMemberID == nil, let pageSize = profile.historyPageSize {
                PrimoPersonalRaceHistory(pageSize: pageSize, latestProfile: profile)
            } else {
                PrimoLatestRace(profile: profile)
            }
        }
    }

    private func avatar(size: CGFloat) -> some View {
        Group {
            if let portrait {
                PreviewablePortrait(image: portrait, size: size)
            } else {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: size * 0.92))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            }
        }
    }

    private func loadPortrait() async {
        guard let url = portraitURL else { portrait = nil; return }
        let thumbnails = session.thumbnails
        let image = await thumbnails.original(session: session, url: url)
        guard !Task.isCancelled, session.thumbnails === thumbnails else { return }
        portrait = image
    }

    @ViewBuilder
    private func value(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value { LabeledContent(label, value: value) }
    }

    private func load() async {
        failure = nil
        do {
            if profile == nil { profile = session.profilePreview(linkedMemberID: linkedMemberID) }
            let loaded = try await session.memberProfile(linkedMemberID: linkedMemberID)
            try Task.checkCancellation()
            profile = loaded
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

struct PrimoPublishedPilotView: View {
    let memberID: String
    let name: String

    var body: some View {
        List {
            PrimoPersonalResults(nickname: name, linkedMemberID: memberID)
                .id(memberID)
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PrimoMemberCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let portrait: UIImage?
    let card: PrimoCardState

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let portrait {
                    Image(uiImage: portrait).resizable().scaledToFill().frame(width: 68, height: 68).clipShape(Circle())
                        .accessibilityHidden(true)
                }
                Text(verbatim: name).font(.title3.bold())
                ZStack {
                    if card.loading {
                        ProgressView().tint(.black)
                    } else if let payload = card.payload, let image = KartingQRCode.image(for: payload) {
                        Image(image, scale: 1, label: Text("QR-код карты участника"))
                            .interpolation(.none).resizable().scaledToFit()
                    } else {
                        VStack(spacing: 12) {
                            Text("Не удалось показать QR-код.")
                            Button("Повторить загрузку карты", action: card.refresh).buttonStyle(.bordered)
                        }.multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 250)
            }
            .foregroundStyle(.black)
            .padding(28)
            .background(.white, in: RoundedRectangle(cornerRadius: 22))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { DataSourceNotice(.apexMemberCard) }
            .privacySensitive()
            .navigationTitle("Карта участника")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }
}

private struct PrimoRaceLink: View {
    let race: PrimoPersonalRace
    var scale: LapTimeScale?

    var body: some View {
        NavigationLink {
            PrimoPersonalRaceDetails(race: race)
        } label: {
            LabeledContent {
                if let scale, let bestLap = race.bestLap {
                    Text(verbatim: bestLap).monospacedDigit()
                        .lapTint(ArchiveTime.milliseconds(bestLap), in: scale)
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
}

private struct PrimoLatestRace: View {
    let profile: PrimoMemberProfile
    var race: PrimoPersonalRace?

    var body: some View {
        if profile.lastBestLap != nil || profile.lastRank != nil || !profile.lastLaps.isEmpty {
            Section {
                DataSourceNotice(sources: race == nil ? [.apexMemberProfile] : [.apexMemberProfile, .apexMemberHistory])
                if let race { PrimoRaceLink(race: race) }
                if let rank = profile.lastRank { LabeledContent("Место", value: rank) }
                if let best = profile.lastBestLap { LabeledContent("Лучший круг", value: ArchiveTime.formatted(best)) }
                if !profile.lastLaps.isEmpty {
                    LapPaceChart(laps: profile.lastLaps.map {
                        LapResult(id: $0.number, number: $0.number, time: $0.milliseconds)
                    })
                    .frame(height: 180)
                    DisclosureGroup("Круги последнего заезда") {
                        let scale = LapTimeScale(profile.lastLaps.map(\.milliseconds))
                        ForEach(profile.lastLaps) { lap in
                            LabeledContent(lap.number.formatted()) {
                                Text(ArchiveTime.formatted(lap.milliseconds)).monospacedDigit()
                                    .lapTint(lap.milliseconds, in: scale)
                            }
                        }
                    }
                }
            } header: {
                Text("Последний заезд")
            }
        }
    }
}

struct PrimoPersonalRaceHistory: View {
    @Environment(PrimoSession.self) private var session
    @State private var races: [PrimoPersonalRace] = []
    @State private var nextStart: Int? = 1
    @State private var refreshingFirstPage = false
    @State private var loading = false
    @State private var failure: String?
    let pageSize: Int
    var latestProfile: PrimoMemberProfile?

    var body: some View {
        content.refreshTab(id: pageSize, every: 120) {
            if nextStart == 1, let saved = session.lastHistory(count: pageSize) {
                races = saved.races
                nextStart = saved.nextStart
            }
            await loadPage(reload: true)
        }
    }

    @ViewBuilder private var content: some View {
        if let latestProfile {
            PrimoLatestRace(profile: latestProfile, race: latestProfile.latestRace(in: races))
        }
        Section("Мои заезды") {
            DataSourceNotice(.apexMemberHistory)
            let scale = LapTimeScale(races.compactMap { ArchiveTime.milliseconds($0.bestLap) })
            ForEach(races) { race in
                PrimoRaceLink(race: race, scale: scale)
            }
            if let failure {
                LoadErrorView(message: failure) { Task { await loadPage() } }
            } else if let nextStart {
                LoadingIndicator("Загрузка заездов…")
                    .id(nextStart)
                    .task(id: refreshingFirstPage) {
                        if nextStart > 1 && !refreshingFirstPage { await loadPage() }
                    }
                if races.isEmpty { LoadingRows("Загрузка заездов…", .race, count: 4) }
            } else if races.isEmpty {
                Text("Заездов пока нет").foregroundStyle(.secondary)
            }
        }
    }

    private func loadPage(reload: Bool = false) async {
        guard let start = reload ? 1 : nextStart, !loading else { return }
        loading = true
        refreshingFirstPage = reload
        failure = nil
        defer {
            loading = false
            refreshingFirstPage = false
        }
        do {
            let page = try await session.memberHistory(start: start, count: pageSize)
            try Task.checkCancellation()
            if reload {
                if !races.isEmpty, races.prefix(page.races.count).elementsEqual(page.races), !page.races.isEmpty { return }
                races.removeAll()
            }
            var seen = Set(races.map(\.id))
            races.append(contentsOf: page.races.filter { seen.insert($0.id).inserted })
            nextStart = page.nextStart.flatMap { $0 > start ? $0 : nil }
        } catch {
            if reload && !races.isEmpty { return }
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
                DataSourceNotice(.apexMemberHistory)
                if let date = race.date { LabeledContent("Дата", value: date) }
                if let track = race.track { LabeledContent("Трасса", value: track) }
                if let kart = race.kart { LabeledContent("Карт", value: kart) }
                if let rank = race.rank { LabeledContent("Место", value: rank) }
                if let bestLap = race.bestLap { LabeledContent("Лучший круг", value: bestLap) }
                NavigationLink {
                    PrimoPersonalRaceLapsView(race: race, standings: standings ?? [])
                } label: {
                    Label("Круги и секторы", systemImage: "chart.xyaxis.line")
                }
            }
            Section("Участники") {
                DataSourceNotice(.apexMemberStandings)
                if let standings {
                    if standings.isEmpty { Text("Результатов пока нет").foregroundStyle(.secondary) }
                    let scale = LapTimeScale(standings.compactMap { ArchiveTime.milliseconds($0.bestLap) })
                    ForEach(standings.indices, id: \.self) { index in
                        let standing = standings[index]
                        if let memberID = standing.linkedMemberID, !standing.isMe {
                            NavigationLink {
                                PrimoPublishedPilotView(memberID: memberID, name: standing.name)
                            } label: {
                                standingRow(standing, scale: scale)
                            }
                        } else {
                            standingRow(standing, scale: scale)
                        }
                    }
                } else if let failure {
                    LoadErrorView(message: failure) { attempt += 1 }
                } else {
                    LoadingRows("Загрузка протокола…", .pilot)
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

    private func standingRow(_ standing: PrimoPersonalStanding, scale: LapTimeScale) -> some View {
        LabeledContent {
            if let bestLap = standing.bestLap {
                Text(verbatim: bestLap).monospacedDigit()
                    .lapTint(ArchiveTime.milliseconds(bestLap), in: scale)
            }
        } label: {
            HStack(spacing: 10) {
                PrimoMemberPortrait(name: standing.name, memberID: standing.linkedMemberID, isMe: standing.isMe)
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
}

private struct PrimoProgressView: View {
    @Environment(PrimoSession.self) private var session
    @State private var series: [PrimoProgressSeries]?
    @State private var selectedID = ""
    @State private var filter = ProgressFilter()
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Section("Мой прогресс") {
            DataSourceNotice(.primoMobile)
            if let series {
                if series.count > 1 {
                    Picker("Категория картов", selection: $selectedID) {
                        ForEach(series) { item in
                            Text(verbatim: seriesTitle(item)).tag(item.id)
                        }
                    }
                }
                if let selected = series.first(where: { $0.id == selectedID }) {
                    let dates = selected.points.compactMap(\.startedAt)
                    let intervals = filter.period.intervals(for: dates)
                    let interval = filter.interval(in: intervals)
                    if !dates.isEmpty {
                        ProgressPeriodPicker(filter: $filter, intervals: intervals)
                    }
                    progress(for: selected.points.filter { dates.isEmpty || filter.includes($0.startedAt, in: interval) })
                } else {
                    Text("Нет данных о прогрессе").foregroundStyle(.secondary)
                }
            } else if let failure {
                LoadErrorView(message: failure) { attempt += 1 }
            } else {
                LoadingChart("Загрузка прогресса…")
            }
        }
        .refreshTab(id: attempt, every: 120) {
            failure = nil
            do {
                if series == nil, let saved = session.lastProgress {
                    selectedID = saved.first?.id ?? ""
                    series = saved
                }
                let loaded = try await session.mobileProgress()
                try Task.checkCancellation()
                if !loaded.contains(where: { $0.id == selectedID }) { selectedID = loaded.first?.id ?? "" }
                series = loaded
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func seriesTitle(_ item: PrimoProgressSeries) -> String {
        let kart = item.kartName ?? String(localized: "Категория \(item.kartID)")
        let track = item.trackName ?? String(localized: "Трасса \(item.trackID)")
        return [track, kart].joined(separator: " · ")
    }

    @ViewBuilder
    private func progress(for points: [PrimoProgressSeries.Point]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressSummary(times: points.map(\.milliseconds))
            let seconds = points.map { Double($0.milliseconds) / 1000 }
            if let low = seconds.min(), let high = seconds.max() {
                Chart {
                    ForEach(points.indices, id: \.self) { index in
                        AreaMark(x: .value(String(localized: "Заезд"), index + 1),
                                 yStart: .value(String(localized: "Секунды"), low - 0.1),
                                 yEnd: .value(String(localized: "Секунды"), seconds[index]))
                            .foregroundStyle(lapTrendFill)
                        LineMark(x: .value(String(localized: "Заезд"), index + 1), y: .value(String(localized: "Секунды"), seconds[index]))
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                        PointMark(x: .value(String(localized: "Заезд"), index + 1), y: .value(String(localized: "Секунды"), seconds[index]))
                            .symbolSize(seconds[index] == low ? 72 : 20)
                            .accessibilityLabel(points[index].race ?? String(localized: "Заезд"))
                            .accessibilityValue(ArchiveTime.formatted(points[index].milliseconds))
                    }
                }
                .chartYScale(domain: (low - 0.1)...(high + 0.1))
                .chartYAxisLabel(String(localized: "с"))
                .chartXAxisLabel(String(localized: "Заезд"))
                .foregroundStyle(Color.accentColor)
                .frame(height: 180)
            }
        }
    }
}
