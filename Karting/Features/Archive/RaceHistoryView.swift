import KartingCore
import SwiftUI

struct RaceHistoryView: View {
    @Environment(\.demo) private var demo
    @Binding var track: RaceTrack
    let isSelected: Bool
    @Environment(\.archiveAPI) private var api

    var body: some View {
        NavigationStack {
            ClubView(track: track, isSelected: isSelected)
                .clubPickerInset(track: $track)
                .navigationTitle(demo.clubName(for: track))
        }
        .id(track)
        .id(api)
    }
}

private struct ClubView: View {
    let track: RaceTrack
    let isSelected: Bool
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var api
    @Environment(PilotLibrary.self) private var library
    @Environment(\.demo) private var demo
    @Environment(TabSnapshots.self) private var snapshots
    @State private var hours: ClubDashboardItem.Schedule?
    @State private var failedHours = false
    @State private var recent: [HeatSummary]?
    @State private var failure: String?

    var body: some View {
        List {
            if demo.active {
                Section {
                    Label("Деморежим", systemImage: "play.circle.fill").font(.headline)
                    Text("Пилоты и результаты вымышлены. Табло работает в режиме повтора. При выходе изменения будут удалены.")
                        .foregroundStyle(.secondary)
                }
            } else {
                clubInformation
            }
            Section {
                NavigationLink {
                    MyRacesView(track: track)
                } label: {
                    Label("Мои заезды", systemImage: "person.crop.circle")
                }
                if api == .activityBox { ActivityBoxProtocolSearchLink(track: track) }
            }
            Section("Последние заезды") {
                ArchiveSourceNotice(track: track)
                if let failure {
                    LoadErrorView(message: failure) { Task { await reload() } }
                }
                if let recent {
                    if recent.isEmpty { Text("Заездов пока нет").foregroundStyle(.secondary) }
                    ForEach(recent) { heat in
                        RaceLink(item: .archived(heat, on: track, description: "\(ArchiveTime.displayDate(heat.date)) · \(heat.time)"))
                    }
                } else if failure == nil {
                    LoadingRows("Загрузка заездов…", .race, count: 5)
                }
                NavigationLink {
                    TrackArchiveView(track: track).navigationTitle("Архив трассы")
                } label: {
                    Label("Архив трассы", systemImage: "flag.checkered")
                }
            }
        }
        .refreshTab(id: isSelected ? track : nil, every: 60) {
            if recent == nil { recent = snapshots.races[track] }
            await reload()
        }
        .refreshTab(id: showsHours && isSelected ? track : nil, every: 1800) {
            if let cached = snapshots.hours.value(for: track) {
                hours = cached
                failedHours = false
            } else {
                await loadHours()
            }
        }
        .refreshable {
            async let history: Void = reload()
            if showsHours { await loadHours() }
            await history
        }
    }

    private var clubInformation: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(track.clubAddress).foregroundStyle(.secondary).textSelection(.enabled)
                DataSourceNotice(.onDevice)
            }
            .padding(.vertical, 4)
            HStack {
                Menu {
                    Link("Карты Apple", destination: track.directionsURL)
                    Link("Яндекс Карты", destination: track.yandexDirections)
                    Link("2ГИС", destination: track.twoGISDirections)
                    Link("Google Карты", destination: track.googleDirections)
                } label: {
                    Label("Маршрут", systemImage: "location.fill")
                }
                Spacer()
                Link(destination: track.clubWebsite) { Label("Сайт клуба", systemImage: "safari") }
            }
            .buttonStyle(.borderless)
            if showsHours {
                DisclosureGroup {
                    DataSourceNotice(.activityBoxClub)
                    if failedHours {
                        Text("Не удалось загрузить часы работы.")
                    } else if let hours {
                        if hours.days.isEmpty { Text("Нет расписания") }
                        ForEach(Array(hours.days.enumerated()), id: \.offset) { _, day in
                            LabeledContent(day.day, value: day.value ?? hours.closed ?? "—")
                                .fontWeight(day.isCurrent == true ? .bold : .regular)
                        }
                    } else {
                        LoadingIndicator("Загрузка…")
                    }
                } label: {
                    LabeledContent("Часы работы", value: todayHours)
                }
            }
        }
    }

    private var showsHours: Bool {
        !demo.active && api.effective(on: track) == .activityBox && library.hasActivityBoxSession(on: track)
    }

    private var todayHours: String {
        guard !failedHours, let hours, let today = hours.days.first(where: { $0.isCurrent == true }) else { return "" }
        return today.value ?? hours.closed ?? "—"
    }

    private func loadHours() async {
        do {
            let schedule = try await services.activityBoxAccounts.schedule(on: track)
            try Task.checkCancellation()
            hours = schedule ?? .init(closed: nil, days: [])
            if let hours { snapshots.hours.save(hours, for: track) }
            failedHours = false
        } catch {
            if !Task.isCancelled { failedHours = true }
        }
    }

    private func reload() async {
        failure = nil
        do {
            let page = try await services.archive.history(track: track, before: nil)
            try Task.checkCancellation()
            recent = Array(page.days.flatMap(\.heats).prefix(5))
            snapshots.races[track] = recent
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct MyRacesView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var api
    @Environment(\.openPersonalProfile) private var openProfile
    @Environment(PilotLibrary.self) private var library
    @Environment(PrimoSession.self) private var primo
    @Environment(TabSnapshots.self) private var snapshots
    @State private var filter = ProgressFilter()
    @State private var races: [ActivityBoxRaceSummary]?
    @State private var pageSize: Int?
    @State private var failure: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let failure {
                LoadErrorView(message: failure) { Task { await load() } }
            }
            if let races {
                let dates = races.compactMap(\.startedAt)
                let intervals = filter.period.intervals(for: dates)
                let interval = filter.interval(in: intervals)
                let selected = races.filter { filter.includes($0.startedAt, in: interval) }
                if !dates.isEmpty {
                    ProgressPeriodPicker(filter: $filter, intervals: intervals)
                }
                RaceWinnersSection(track: track, races: selected)
                Section {
                    DataSourceNotice(.activityBoxHistory)
                    if selected.isEmpty { Text("Заездов пока нет") }
                    let scale = LapTimeScale(selected.compactMap(\.personalBestLap))
                    ForEach(selected) { race in RaceLink(item: .personal(race, on: track), scale: scale) }
                }
            } else if let pageSize {
                PrimoPersonalRaceHistory(pageSize: pageSize)
            } else if failure == nil {
                if !loaded {
                    LoadingRows("Загрузка ваших заездов…", .race)
                } else if let pilot = library.myProfile(on: track) {
                    PilotArchiveHistorySection(pilot: pilot)
                } else {
                    Button("Открыть профиль") { openProfile?(track) }
                }
            }
        }
        .navigationTitle("Мои заезды")
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: coverageReport))
        #endif
        .task { await load() }
        .refreshable { await load() }
    }

    #if DEBUG
    private var coverageReport: (@MainActor () async throws -> String)? {
        guard let races, !races.isEmpty else { return nil }
        return { try await PilotCoverage.report(races, on: track, services: services, library: library) }
    }
    #endif

    private func load() async {
        failure = nil
        do {
            if api == .activityBox || library.myProfile(on: track) == nil && track.usesActivityBox && library.hasActivityBoxSession(on: track) {
                let owner = library.account(on: track)?.id
                races = snapshots.savedRaces(on: track, personID: owner)
                let fresh = try await services.activityBoxAccounts.recentRaces(on: track)
                try Task.checkCancellation()
                guard owner == library.account(on: track)?.id else { return }
                races = fresh
                if let owner, let fresh { snapshots.history[track] = (owner, fresh) }
            } else if track == .primo {
                await primo.restore()
                if case .signedIn = primo.status {
                    pageSize = primo.lastProfile?.historyPageSize
                    pageSize = try await primo.memberProfile().historyPageSize
                } else {
                    pageSize = nil
                }
            }
            loaded = !Task.isCancelled
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private extension RaceTrack {
    var clubAddress: String {
        switch self {
        case .drive: String(localized: "Санкт-Петербург, пр. Культуры, 1")
        case .narvskaya: String(localized: "Санкт-Петербург, Перекопская ул., 6")
        case .premium: String(localized: "Санкт-Петербург, Заневский пр., 65, корп. 1")
        case .pulkovo: String(localized: "Санкт-Петербург, Шереметьевская ул., 15")
        case .revo: String(localized: "Санкт-Петербург, Мебельная ул., 5")
        case .primo: String(localized: "Санкт-Петербург, Магнитогорская ул., 51М")
        }
    }

    var directionsURL: URL {
        URL(string: "https://maps.apple.com/")!.appending(queryItems: [URLQueryItem(name: "daddr", value: clubAddress)])
    }

    var googleDirections: URL {
        URL(string: "https://www.google.com/maps/dir/")!.appending(queryItems: [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "destination", value: clubAddress)
        ])
    }

    var yandexDirections: URL {
        URL(string: "https://yandex.ru/maps/")!.appending(queryItems: [
            URLQueryItem(name: "rtext", value: "~" + clubAddress)
        ])
    }

    var twoGISDirections: URL {
        // 2GIS expects longitude first. Pins from kartingpitstop.ru/about/contacts/ and kartings.ru/piter/.
        let point: String
        switch self {
        case .drive: point = "30.367657,60.033712"
        case .narvskaya: point = "30.268187,59.900399"
        case .premium: point = "30.4330871,59.9300690"
        case .pulkovo: point = "30.3202700,59.8059720"
        case .revo: point = "30.239793,59.991593"
        case .primo: point = "30.431146,59.937422"
        }
        return URL(string: "https://2gis.ru/routeSearch/to/\(point)")!
    }

    var clubWebsite: URL {
        let slug: String
        switch self {
        case .drive: slug = "drayv"
        case .narvskaya: slug = "narvskaya"
        case .premium: slug = "pitstop-premium"
        case .pulkovo: slug = "pitstop-pulkovo"
        case .revo: slug = "pitstoprevo"
        case .primo: return URL(string: "https://primokarting.ru/")!
        }
        return URL(string: "https://kartingpitstop.ru/trassy/\(slug)/")!
    }
}

struct ActivityBoxProtocolSearchLink: View {
    let track: RaceTrack
    var query = ""

    var body: some View {
        NavigationLink(String(localized: "Поиск по протоколам Activity Box")) {
            ActivityBoxProtocolSearchView(track: track, query: query)
        }
    }
}

private struct ActivityBoxProtocolSearchView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @State private var personal: [ActivityBoxProtocolEntry]?
    @State private var recorded: [ActivityBoxObservedRace] = []
    @State private var personalStatus: String?
    @State private var search: String
    @State private var loading = false

    init(track: RaceTrack, query: String) {
        self.track = track
        _search = State(initialValue: query)
    }

    var body: some View {
        List {
            Section("Сохранённые финиши с табло") {
                DataSourceNotice(.activityBoxSaved)
                let matches = recorded.filter { $0.matches(search) }
                if matches.isEmpty {
                    Text(recorded.isEmpty ? String(localized: "Записанных финишей пока нет.") : String(localized: "Совпадений нет."))
                        .foregroundStyle(.secondary)
                }
                ForEach(matches) { race in
                    RaceLink(item: .observed(race))
                }
            }
            Section("Мои протоколы") {
                if let personal {
                    let hasParticipants = personal.contains { $0.participants != nil }
                    DataSourceNotice(sources: hasParticipants ? [.activityBoxHistory, .activityBoxProtocol] : [.activityBoxHistory])
                    let matches = personal.filter { $0.matches(search) }
                    if matches.isEmpty {
                        Text(personal.isEmpty ? String(localized: "Личных заездов пока нет.") : String(localized: "Совпадений нет."))
                            .foregroundStyle(.secondary)
                    }
                    let scale = LapTimeScale(matches.compactMap(\.race.personalBestLap))
                    ForEach(matches) { entry in
                        RaceLink(item: .personal(entry.race, on: track, matching: entry.matchingParticipants(search)), scale: scale)
                    }
                    let failed = personal.count(where: { $0.participants == nil })
                    if failed > 0 {
                        Text("Протоколов без списка участников: \(failed)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let personalStatus { Text(personalStatus).foregroundStyle(.secondary) }
                } else if let personalStatus {
                    Text(personalStatus).foregroundStyle(.secondary)
                } else {
                    LoadingRows("Загрузка личных протоколов…", .race)
                }
            }
        }
        .navigationTitle("Протоколы Activity Box")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Заезд или пилот")
        .refreshable { await loadRaces() }
        .task { await loadRaces() }
    }

    private func loadRaces() async {
        guard !loading, !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        let saved = await services.activityBoxObservedRaces.recordedRaces(on: track)
        guard !Task.isCancelled else { return }
        recorded = saved
        do {
            let protocols = try await services.activityBoxAccounts.personalProtocols(on: track)
            try Task.checkCancellation()
            personal = protocols
            personalStatus = protocols == nil ? String(localized: "Войдите в Activity Box во вкладке «Профиль».") : nil
        } catch {
            if !Task.isCancelled { personalStatus = String(localized: "Не удалось загрузить личные протоколы.") }
        }
    }
}

private struct TrackArchiveView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @State private var days: [RaceDay]?
    @State private var nextCursor: Int?
    @State private var error: String?
    @State private var retry = 0
    @State private var loading = false
    @State private var requestedCursor: Int?

    var body: some View {
        archiveContent
        .task(id: retry) {
            if days?.isEmpty != false { await loadHistory() }
        }
        .task(id: requestedCursor) { [requestedCursor] in
            guard let requestedCursor else { return }
            await loadHistory(before: requestedCursor)
            if !Task.isCancelled { self.requestedCursor = nil }
        }
    }

    @ViewBuilder
    private var archiveContent: some View {
        Group {
            if let days, !days.isEmpty {
                List {
                    ArchiveSourceNotice(track: track)
                    if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(days) { day in
                        Section(ArchiveTime.displayDate(day.id)) {
                            ForEach(day.heats) { heat in
                                RaceLink(item: .archived(heat, on: track))
                                .accessibilityIdentifier("heat-\(heat.id)")
                            }
                        }
                    }
                    if let nextCursor {
                        Button {
                            requestedCursor = nextCursor
                        } label: {
                            if requestedCursor != nil {
                                LoadingIndicator("Загрузка заездов…")
                            } else {
                                Text("Загрузить ещё")
                            }
                        }
                        .disabled(loading || requestedCursor != nil)
                    }
                }
                .refreshable { await loadHistory() }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else if days != nil && !loading {
                ContentUnavailableView {
                    Label("Заездов пока нет", systemImage: "flag.checkered")
                } actions: {
                    Button("Обновить") { retry += 1 }
                }
            } else {
                LoadingRows("Загрузка заездов…", .race, count: 8)
            }
        }
    }

    private func loadHistory(before cursor: Int? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        error = nil
        do {
            let page = try await services.archive.history(track: track, before: cursor)
            try Task.checkCancellation()
            if cursor == nil {
                days = page.days
            } else {
                append(page.days)
            }
            nextCursor = page.nextCursor
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func append(_ olderDays: [RaceDay]) {
        var merged = days ?? []
        var seen = Set(merged.flatMap(\.heats).map(\.id))
        for day in olderDays {
            let heats = day.heats.filter { seen.insert($0.id).inserted }
            guard !heats.isEmpty else { continue }
            if let index = merged.indices.last, merged[index].id == day.id {
                merged[index].heats.append(contentsOf: heats)
            } else {
                merged.append(RaceDay(id: day.id, heats: heats))
            }
        }
        days = merged
    }
}
