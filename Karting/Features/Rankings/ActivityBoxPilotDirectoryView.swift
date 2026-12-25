import KartingCore
import SwiftUI

enum ActivityBoxDirectoryState {
    case loading
    case results(ActivityBoxPilotDirectory)
    case signInRequired
    case failed

    var directory: ActivityBoxPilotDirectory? {
        if case .results(let directory) = self { return directory }
        return nil
    }
}

struct ActivityBoxPilotDirectoryView: View {
    let track: RaceTrack
    private let opensFromTiming: Bool
    private let raceStart: Date?
    private let selectionTitle: String
    private let onSelectPilot: ((ActivityBoxFavoritePilot) -> Void)?
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var state: ActivityBoxDirectoryState = .loading
    @State private var search: String
    @State private var loading = false

    init(track: RaceTrack, initialSearch: String = "", raceStart: Date? = nil, selectionTitle: String = String(localized: "Связать этот профиль"),
         onSelectPilot: ((ActivityBoxFavoritePilot) -> Void)? = nil) {
        self.track = track
        opensFromTiming = !initialSearch.isEmpty && onSelectPilot == nil
        self.raceStart = raceStart
        self.selectionTitle = selectionTitle
        self.onSelectPilot = onSelectPilot
        _search = State(initialValue: initialSearch)
    }

    var body: some View {
        List {
            switch state {
            case .loading:
                LoadingRows("Загрузка пилотов Activity Box…", .pilot, count: 6)
            case .results(let directory):
                let unidentified = directory.unidentifiedMatching(search)
                let matches = directory.matching(search, includesID: !opensFromTiming)
                Section {
                    DataSourceNotice(sources: directory.dataSources)
                    if matches.isEmpty && unidentified.isEmpty {
                        Text("Совпадений в рейтингах и среди победителей нет").foregroundStyle(.secondary)
                    }
                    let scale = LapTimeScale(matches.compactMap(\.bestLap))
                    ForEach(matches) { pilot in
                        ActivityBoxDirectoryPilotLink(track: track, pilot: pilot, scale: scale,
                                                      showsID: (opensFromTiming || onSelectPilot != nil) && matches.count > 1,
                                                      selectionTitle: selectionTitle,
                                                      onSelectPilot: onSelectPilot)
                    }
                } header: {
                    if opensFromTiming && !search.isEmpty {
                        Text("Найдено профилей: \(matches.count)")
                    } else {
                        Text("Пилотов в каталоге: \(directory.pilots.count)")
                    }
                } footer: {
                    Text("По опубликованным рейтингам и победителям из ваших протоколов Activity Box.")
                }
                if !unidentified.isEmpty {
                    Section("Записи без ID пилота") {
                        DataSourceNotice(.activityBoxRanking)
                        let unknownScale = LapTimeScale(unidentified.compactMap(\.lapTime))
                        ForEach(unidentified, id: \.self) { ActivityBoxUnidentifiedRecordRow(record: $0, scale: unknownScale) }
                    }
                }
                if directory.hasMissingSources {
                    Button("Обновить данные") { Task { await loadDirectory() } }.disabled(loading)
                }
            case .signInRequired:
                Text("Войдите в Activity Box во вкладке «Профиль».").foregroundStyle(.secondary)
            case .failed:
                Button("Повторить загрузку") { Task { await loadDirectory() } }.disabled(loading)
            }
            if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let listed = state.directory?.matching(search, includesID: !opensFromTiming) ?? []
                ActivityBoxPilotSearchSupplement(track: track, query: search, raceStart: raceStart,
                                                 listedIDs: Set(listed.map(\.id)), selectionTitle: selectionTitle, onSelect: onSelectPilot)
            }
        }
        .navigationTitle(opensFromTiming ? String(localized: "Поиск пилота") : String(localized: "Каталог пилотов"))
        .searchable(text: $search,
                    placement: opensFromTiming || onSelectPilot != nil ? .navigationBarDrawer(displayMode: .always) : .automatic,
                    prompt: opensFromTiming ? String(localized: "Имя или никнейм") : String(localized: "Имя, никнейм или ID"))
        .refreshable { await loadDirectory() }
        .task {
            if state.directory == nil { await loadDirectory() }
        }
    }

    private func loadDirectory() async {
        guard !loading, !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        do {
            let directory = try await services.activityBoxAccounts.pilotDirectory(on: track)
            try Task.checkCancellation()
            if let directory { library.indexResults(on: track, rankings: directory.rankingRecords) }
            state = directory.map(ActivityBoxDirectoryState.results) ?? .signInRequired
        } catch {
            if !Task.isCancelled, state.directory == nil { state = .failed }
        }
    }
}

struct ActivityBoxPilotSearchSupplement: View {
    let track: RaceTrack
    let query: String
    let raceStart: Date?
    let listedIDs: Set<String>
    let selectionTitle: String
    let onSelect: ((ActivityBoxFavoritePilot) -> Void)?
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @AppStorage private var archiveCache: Data
    @State private var protocols: [ActivityBoxProtocolEntry]?
    @State private var checkedProtocols: Set<String> = []
    @State private var protocolTrack: RaceTrack?
    @State private var index: ArchivePilotIndex?
    @State private var archiveProtocolPilots: [ArchiveRacePilotLookup: Pilot] = [:]
    @State private var loadingArchive = true
    @State private var loadingProtocols = true

    init(track: RaceTrack, query: String, raceStart: Date? = nil, listedIDs: Set<String> = [],
         selectionTitle: String = String(localized: "Связать этот профиль"), onSelect: ((ActivityBoxFavoritePilot) -> Void)? = nil) {
        self.track = track
        self.query = query
        self.raceStart = raceStart
        self.listedIDs = listedIDs
        self.selectionTitle = selectionTitle
        self.onSelect = onSelect
        _archiveCache = AppStorage(wrappedValue: Data(), "archivePilotIndex.\(track.rawValue)")
    }

    var body: some View {
        let candidates = enrichmentCandidates
        let archiveLookups = focusedArchiveLookups
        Group {
            protocolMatches
                .task(id: track) { await loadProtocols() }
                .task(id: candidates.map(\.id)) { await checkCandidates(candidates) }
            if onSelect == nil {
                archiveMatches
                    .task(id: track) { await loadArchive() }
                    .task(id: archiveLookups) { await loadMatchingArchivePilots(archiveLookups) }
            }
        }
    }

    private var enrichmentCandidates: [ActivityBoxProtocolEntry] {
        guard protocolTrack == track, let protocols, query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else { return [] }
        let unknown = ActivityBoxProtocolPilotMatch.unidentified(query, in: protocols)
        return Array(unknown.prefix(3)).filter { !checkedProtocols.contains($0.id) }
    }

    private var focusedArchiveLookups: [ArchiveRacePilotLookup] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard onSelect == nil, protocolTrack == track, let protocols, name.count >= 2 else { return [] }
        let unknown = ActivityBoxProtocolPilotMatch.unidentified(name, in: protocols)
        var seen: Set<ArchiveRacePilotLookup> = []
        let lookups = unknown.flatMap { entry -> [ArchiveRacePilotLookup] in
            guard let start = entry.race.startedAt, let roster = entry.roster else { return [] }
            return roster.compactMap { pilot in
                guard pilot.personID == nil, pilot.name.localizedStandardContains(name), let finish = pilot.finish else { return nil }
                return ArchiveRacePilotLookup(track: track, startedAt: start, finish: finish)
            }
        }
        return Array(lookups.filter { seen.insert($0).inserted }.prefix(3))
    }

    private var protocolMatches: some View {
        let matches = ActivityBoxProtocolPilotMatch.find(query, in: protocols ?? []).filter { !listedIDs.contains($0.id) }
        let unknown = ActivityBoxProtocolPilotMatch.unidentified(query, in: protocols ?? [])
        return Section("Участники ваших протоколов") {
            if loadingProtocols { LoadingIndicator("Проверка недавних заездов…") }
            if !matches.isEmpty || !unknown.isEmpty { DataSourceNotice(.activityBoxProtocol) }
            ForEach(matches) { match in
                let details = PilotCardDetails(protocols: match, on: track)
                NavigationLink {
                    if let onSelect {
                        AnyView(PilotDetailsView(box: details.pilot, initialDetails: details,
                                                           selectionTitle: selectionTitle, onSelect: { onSelect(details.pilot) }))
                    } else {
                        AnyView(PilotCardView(identity: PilotIdentity(archive: nil, activityBox: details.pilot), details: details))
                    }
                } label: {
                    HStack(spacing: 12) {
                        ActivityBoxPortrait(pilot: details.pilot, size: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.name)
                            Text("ID \(match.id)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !unknown.isEmpty {
                Text("Совпадения в протоколах без ID профиля").font(.caption).foregroundStyle(.secondary)
                ForEach(unknown.prefix(8)) { entry in
                    let names = entry.matchingParticipants(query)
                    RaceLink(item: .personal(entry.race, on: track, showsPersonalResult: false, matching: names))
                }
            }
            if onSelect == nil { ActivityBoxProtocolSearchLink(track: track, query: query) }
        }
    }

    private var archiveMatches: some View {
        let fromProtocols = focusedArchiveLookups.compactMap { archiveProtocolPilots[$0] }
        let indexed = index?.matches(query).map(\.pilot) ?? []
        let linked = library.linkedArchivePilots(on: track, matching: query)
        let inProtocols = ActivityBoxProtocolPilotMatch.find(query, in: protocols ?? []).map(\.id)
        let shownIDs = listedIDs.union(inProtocols)
        var seen: Set<TimingProfileReference> = []
        let matches = (linked + fromProtocols + indexed).filter { pilot in
            let alreadyShown = library.activityBoxPilot(for: pilot.reference).map { shownIDs.contains($0.id) } == true
            return !alreadyShown && seen.insert(pilot.reference).inserted
        }
        return Section("Публичный архив трассы") {
            if loadingArchive { LoadingIndicator("Поиск в публичных протоколах…") }
            if !matches.isEmpty { DataSourceNotice(.publicArchive) }
            ForEach(matches) { pilot in
                let activityBox = library.activityBoxPilot(for: pilot.reference)
                NavigationLink {
                    AnyView(PilotCardView(archive: pilot))
                } label: {
                    HStack(spacing: 12) {
                        ActivityBoxPortrait(pilot: activityBox, size: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pilot.displayName)
                            if let nickname = pilot.nickname { Text(nickname).font(.subheadline) }
                            if let activityBox {
                                Text("ID Activity Box \(activityBox.id)").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("ID \(pilot.reference.id)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            NavigationLink(String(localized: "Искать в старых заездах")) {
                AnyView(ArchivedPilotSearchView(track: track, initialSearch: query).navigationTitle("Публичный архив трассы"))
            }
        }
    }

    private func loadProtocols() async {
        loadingProtocols = true
        protocolTrack = nil
        checkedProtocols = []
        defer { loadingProtocols = false }
        let loaded = try? await services.activityBoxAccounts.personalProtocols(on: track, limit: ActivityBoxProtocolPilotMatch.recentProtocolLimit)
        guard !Task.isCancelled else { return }
        protocols = loaded
        protocolTrack = track
    }

    private func checkCandidates(_ candidates: [ActivityBoxProtocolEntry]) async {
        guard !candidates.isEmpty, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        var updates: [String: ActivityBoxProtocolEntry] = [:]
        for entry in candidates {
            let enriched = try? await services.activityBoxAccounts.enrichedProtocol(entry, on: track)
            guard !Task.isCancelled else { return }
            updates[entry.id] = enriched
        }
        guard protocolTrack == track else { return }
        checkedProtocols.formUnion(candidates.map(\.id))
        if !updates.isEmpty { protocols = protocols?.map { updates[$0.id] ?? $0 } }
    }

    private func loadMatchingArchivePilots(_ lookups: [ArchiveRacePilotLookup]) async {
        archiveProtocolPilots = archiveProtocolPilots.filter { lookups.contains($0.key) }
        guard !lookups.isEmpty, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        for lookup in lookups {
            guard !Task.isCancelled else { return }
            if archiveProtocolPilots[lookup] != nil { continue }
            let pilot = try? await lookup.pilot(in: services.archive)
            guard !Task.isCancelled else { return }
            archiveProtocolPilots[lookup] = pilot
            if let pilot {
                let entries = protocols?.filter { $0.race.startedAt == lookup.startedAt } ?? []
                let raceID = entries.count == 1 ? entries.first?.id : nil
                await PilotPresentation.linkVerifiedArchiveProfile(pilot, matchedBy: lookup, raceID: raceID, services: services, library: library)
            }
        }
    }

    private func loadArchive() async {
        loadingArchive = true
        defer { loadingArchive = false }
        var current = (try? JSONDecoder().decode(ArchivePilotIndex.self, from: archiveCache)) ?? ArchivePilotIndex()
        index = current
        if raceStart == nil, let recent = try? await services.pilots.recentPilots(for: track), !Task.isCancelled {
            current.seed(recent)
            index = current
        }
        var cursor = raceStart.map { Int($0.timeIntervalSince1970) + 3600 }
        for pageIndex in 0..<3 {
            guard !Task.isCancelled, let (page, pilots) = try? await services.archive.pilotSearchPage(track: track, before: cursor),
                  !Task.isCancelled else { return }
            current.seed(pilots)
            if pageIndex == 0, let raceStart {
                let nearby = page.days.flatMap(\.heats).filter { heat in
                    guard let time = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm") else { return false }
                    return abs(raceStart.timeIntervalSince(time)) < 60
                }
                if nearby.count == 1, let heat = nearby.first,
                   let roster = try? await services.archive.protocolPilots(track: track, heatID: heat.id), !Task.isCancelled {
                    current.record(roster, in: heat)
                }
            }
            if Task.isCancelled { return }
            index = current
            guard let next = page.nextCursor, next != cursor else { return }
            cursor = next
        }
    }
}

struct ActivityBoxUnidentifiedRecordRow: View {
    let record: ActivityBoxPilotRanking
    let scale: LapTimeScale

    var body: some View {
        LabeledContent {
            if let time = record.lapTime { Text(ArchiveTime.formatted(time)).monospacedDigit().lapTint(time, in: scale) }
        } label: {
            HStack(spacing: 12) {
                PilotPlaceholder(name: record.displayName, size: 32)
                VStack(alignment: .leading) {
                    Text(record.displayName)
                    if let date = record.recordedAt { Text(date.formatted(ArchiveTime.displayDate)).font(.caption) }
                }
            }
        }
    }
}

struct ActivityBoxDirectoryPilotLink: View {
    let track: RaceTrack
    let pilot: ActivityBoxDirectoryPilot
    var scale = LapTimeScale.empty
    var showsID = false
    var selectionTitle = String(localized: "Связать этот профиль")
    var onSelectPilot: ((ActivityBoxFavoritePilot) -> Void)?
    @Environment(PilotLibrary.self) private var library

    var body: some View {
        let reference = ActivityBoxFavoritePilot(track: track, id: pilot.id, name: pilot.name)
        let details = PilotCardDetails(directory: pilot, on: track)
        NavigationLink {
            if let onSelectPilot {
                AnyView(PilotDetailsView(box: reference, initialDetails: details,
                                                    selectionTitle: selectionTitle, onSelect: { onSelectPilot(reference) }))
            } else {
                AnyView(PilotCardView(identity: PilotIdentity(archive: nil, activityBox: reference), details: details))
            }
        } label: {
            HStack(spacing: 12) {
                ActivityBoxPortrait(pilot: reference, size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(pilot.name)
                        if library.isMe(reference) { Text("Вы").font(.caption).foregroundStyle(.tint) }
                    }
                    if showsID {
                        Text("ID \(pilot.id)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let date = pilot.lastSeen {
                        Text("В результатах \(date.formatted(ArchiveTime.displayDate))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let time = pilot.bestLap {
                    Text(ArchiveTime.formatted(time)).monospacedDigit().lapTint(time, in: scale)
                }
            }
        }
    }
}

struct PilotFavoritesSection: View {
    let track: RaceTrack
    let search: String
    @Environment(PilotLibrary.self) private var library
    @Environment(\.archiveAPI) private var api
    @Environment(\.appServices) private var services

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let favorites = library.unifiedFavorites(on: track).filter { $0.matches(query) }
        if query.isEmpty || !favorites.isEmpty {
            Section("Избранное") {
                if !favorites.isEmpty { DataSourceNotice(.onDevice) }
                if favorites.isEmpty { Text("Избранных пилотов пока нет").foregroundStyle(.secondary) }
                ForEach(favorites) { favorite in
                    let name = api == .standard ? favorite.archive?.displayName ?? favorite.name : favorite.name
                    NavigationLink {
                        AnyView(PilotCardView(identity: favorite))
                    } label: {
                        HStack(spacing: 12) {
                            ActivityBoxPortrait(pilot: favorite.activityBox, size: 32, fallbackName: name)
                            Text(verbatim: name)
                        }
                    }
                    .task(id: favorite.id) {
                        guard api == .standard, let archive = favorite.archive, archive.name == nil,
                              let profile = try? await services.pilots.profile(archive.reference, period: .day),
                              !Task.isCancelled else { return }
                        library.updateName(profile.name, for: archive.reference, onlyIfMissing: true)
                    }
                }
            }
        }
    }
}
