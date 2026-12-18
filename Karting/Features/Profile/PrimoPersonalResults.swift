import Charts
import SwiftUI

struct PrimoPersonalResults: View {
    @Environment(PrimoSession.self) private var session
    @State private var profile: PrimoMemberProfile?
    @State private var card: PrimoMemberCard?
    @State private var portrait: UIImage?
    @State private var showingCard = false
    @State private var showingPortrait = false
    @State private var cardFailed = false
    @State private var failure: String?
    @State private var attempt = 0
    @State private var cardAttempt = 0
    let nickname: String?
    var linkedMemberID: String?

    private var name: String { profile?.nickname ?? nickname ?? String(localized: "Пилот") }
    private var portraitURL: URL? { card?.portrait ?? profile?.portrait }

    var body: some View {
        Section {
            DataSourceNotice(.apexMemberProfile)
            heading
            if linkedMemberID == nil {
                NavigationLink {
                    PrimoProgressView()
                } label: {
                    Label("Мой прогресс", systemImage: "chart.xyaxis.line")
                }
            }
            if let payload = card?.qrPayload {
                Button("Карта участника", systemImage: "qrcode") { showingCard = true }
                    .sheet(isPresented: $showingCard) {
                        PrimoMemberCardSheet(name: name, portrait: portrait, payload: payload)
                    }
            } else if cardFailed {
                Button("Повторить загрузку карты") { cardAttempt += 1 }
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
        .task(id: cardAttempt) {
            if linkedMemberID == nil { await loadCard() }
        }
        .task(id: portraitURL) { await loadPortrait() }
        if let profile {
            if profile.lastBestLap != nil || profile.lastRank != nil || !profile.lastLaps.isEmpty {
                Section("Последний заезд") {
                    value("Место", profile.lastRank)
                    value("Лучший круг", profile.lastBestLap.map(ArchiveTime.formatted))
                    if !profile.lastLaps.isEmpty {
                        LapPaceChart(laps: profile.lastLaps.map {
                            LapResult(id: $0.number, number: $0.number, time: $0.milliseconds)
                        })
                        .frame(height: 180)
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

    private var heading: some View {
        HStack(spacing: 12) {
            if let portrait {
                Button { showingPortrait = true } label: {
                    Image(uiImage: portrait).resizable().scaledToFill().frame(width: 56, height: 56).clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Фото профиля"))
                .sheet(isPresented: $showingPortrait) {
                    NavigationStack {
                        Image(uiImage: portrait)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel(name)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Закрыть") { showingPortrait = false }
                                }
                            }
                    }
                }
            } else {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
            }
            Text(verbatim: name).font(.headline)
        }
    }

    private func loadCard() async {
        cardFailed = false
        do {
            card = try await session.memberCard()
        } catch {
            if !Task.isCancelled { cardFailed = true }
        }
    }

    private func loadPortrait() async {
        if let url = portraitURL, let bytes = try? await session.portrait(at: url), !Task.isCancelled {
            portrait = UIImage(data: bytes)
        }
    }

    @ViewBuilder
    private func value(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value { LabeledContent(label, value: value) }
    }

    private func load() async {
        failure = nil
        do {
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
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PrimoMemberCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let portrait: UIImage?
    let payload: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let portrait {
                    Image(uiImage: portrait).resizable().scaledToFill().frame(width: 68, height: 68).clipShape(Circle())
                        .accessibilityHidden(true)
                }
                Text(verbatim: name).font(.title3.bold())
                if let image = KartingQRCode.image(for: payload) {
                    Image(image, scale: 1, label: Text("QR-код карты участника"))
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 250)
                }
            }
            .foregroundStyle(.black)
            .padding(28)
            .background(.white, in: RoundedRectangle(cornerRadius: 22))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                NavigationLink {
                    PrimoPersonalRaceLapsView(race: race)
                } label: {
                    Label("Круги и секторы", systemImage: "chart.xyaxis.line")
                }
            }
            Section("Участники") {
                if let standings {
                    if standings.isEmpty { Text("Результатов пока нет").foregroundStyle(.secondary) }
                    ForEach(standings.indices, id: \.self) { index in
                        let standing = standings[index]
                        if let memberID = standing.linkedMemberID, !standing.isMe {
                            NavigationLink {
                                PrimoPublishedPilotView(memberID: memberID, name: standing.name)
                            } label: {
                                standingRow(standing)
                            }
                        } else {
                            standingRow(standing)
                        }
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

private struct PrimoProgressView: View {
    @Environment(PrimoSession.self) private var session
    @State private var series: [PrimoProgressSeries]?
    @State private var selectedID = ""
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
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
                    progress(for: selected.points)
                } else {
                    Text("Нет данных о прогрессе").foregroundStyle(.secondary)
                }
            } else if let failure {
                LoadErrorView(message: failure) { attempt += 1 }
            } else {
                LoadingIndicator("Загрузка прогресса…")
            }
        }
        .navigationTitle("Мой прогресс")
        .task(id: attempt) {
            failure = nil
            do {
                let loaded = try await session.mobileProgress()
                try Task.checkCancellation()
                selectedID = loaded.first?.id ?? ""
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
        Section("Последние 30 заездов") {
            let recent = Array(points.suffix(30))
            let seconds = recent.map { Double($0.milliseconds) / 1000 }
            if let low = seconds.min(), let high = seconds.max() {
                Chart {
                    ForEach(recent.indices, id: \.self) { index in
                        LineMark(x: .value(String(localized: "Заезд"), index + 1), y: .value(String(localized: "Секунды"), seconds[index]))
                        PointMark(x: .value(String(localized: "Заезд"), index + 1), y: .value(String(localized: "Секунды"), seconds[index]))
                            .accessibilityLabel(recent[index].race ?? String(localized: "Заезд"))
                            .accessibilityValue(ArchiveTime.formatted(recent[index].milliseconds))
                    }
                }
                .chartYScale(domain: (low - 0.1)...(high + 0.1))
                .chartYAxisLabel(String(localized: "с"))
                .chartXAxisLabel(String(localized: "Заезд"))
                .foregroundStyle(Color.accentColor)
                .frame(height: 180)
            }
        }
        Section("Заезды") {
            ForEach(points.reversed()) { point in
                LabeledContent {
                    Text(ArchiveTime.formatted(point.milliseconds)).monospacedDigit()
                } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: point.race ?? String(localized: "Заезд"))
                        let place = point.rank.map { String(localized: "Место \($0)") }
                        let detail = [point.date, place].compactMap { $0 }.joined(separator: " · ")
                        if !detail.isEmpty {
                            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
