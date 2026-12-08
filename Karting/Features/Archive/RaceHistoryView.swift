import SwiftUI

struct RaceHistoryView: View {
    @Binding var track: RaceTrack
    let isSelected: Bool
    @Environment(\.archiveAPI) private var api

    var body: some View {
        NavigationStack {
            Group {
                if api == .activityBox {
                    ActivityBoxArchiveView(track: track, isSelected: isSelected)
                } else {
                    TrackArchiveView(track: track)
                }
            }
            .clubPickerInset(track: $track)
            .navigationTitle("Заезды")
        }
        .id(track)
        .id(api)
    }
}

private struct ActivityBoxArchiveView: View {
    let track: RaceTrack
    let isSelected: Bool
    @Environment(\.appServices) private var services
    @State private var state: ArchiveState = .loading
    @State private var retry = 0

    var body: some View {
        Group {
            switch state {
            case .loading:
                List {
                    fullArchiveLink
                    LoadingIndicator("Загрузка ваших заездов…")
                }
            case .recent(let races):
                recent(races)
            case .unavailable(let message):
                List {
                    fullArchiveLink
                    Section("Мои заезды Activity Box") {
                        Text(message).foregroundStyle(.secondary)
                        Button("Обновить Activity Box") { retry += 1 }
                    }
                }
            }
        }
        .task(id: isSelected ? retry : nil) {
            if isSelected { await loadRecentRaces() }
        }
    }

    private func recent(_ races: [ActivityBoxRaceSummary]) -> some View {
        List {
            fullArchiveLink
            Section("Мои заезды Activity Box") {
                DataSourceNotice(.activityBoxHistory)
                if races.isEmpty {
                    Text("В вашей истории Activity Box пока нет заездов.").foregroundStyle(.secondary)
                }
                ForEach(races) { race in
                    RaceLink(item: .personal(race, on: track))
                }
            }
        }
        .refreshable { await loadRecentRaces() }
    }

    private var fullArchiveLink: some View {
        Section {
            ActivityBoxProtocolSearchLink(track: track)
            NavigationLink {
                TrackArchiveView(track: track)
                    .navigationTitle("Архив трассы")
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Архив трассы")
                    DataSourceNotice(track.archiveDataSource)
                }
            }
        }
    }

    private func loadRecentRaces() async {
        do {
            let races = try await services.activityBoxAccounts.recentRaces(on: track)
            try Task.checkCancellation()
            if let races {
                state = .recent(races)
            } else {
                state = .unavailable(String(localized: "Войдите в Activity Box во вкладке «Профиль», чтобы увидеть свои заезды."))
            }
        } catch {
            if !Task.isCancelled {
                state = .unavailable(String(localized: "Не удалось загрузить заезды Activity Box."))
            }
        }
    }

    private enum ArchiveState {
        case loading
        case recent([ActivityBoxRaceSummary])
        case unavailable(String)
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
                    ForEach(matches) { entry in
                        RaceLink(item: .personal(entry.race, on: track, matching: entry.matchingParticipants(search)))
                    }
                    let failed = personal.count(where: { $0.participants == nil })
                    if failed > 0 {
                        Text("Протоколов без списка участников: \(failed)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let personalStatus { Text(personalStatus).foregroundStyle(.secondary) }
                } else if let personalStatus {
                    Text(personalStatus).foregroundStyle(.secondary)
                } else {
                    LoadingIndicator("Загрузка личных протоколов…")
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
                LoadingIndicator("Загрузка заездов…")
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
