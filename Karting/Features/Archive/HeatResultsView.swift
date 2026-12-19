import SwiftUI

struct HeatResultsView: View {
    let destination: RaceDestination
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var api
    @Environment(PilotLibrary.self) private var library
    @State private var details: RaceResultPresentation?
    @State private var resultsRevision = 0
    @State private var loadedLookup: PortraitLookup?
    @State private var archiveKarts: [Int: String] = [:]
    @State private var racePortraits: ActivityBoxRacePortraits?
    @State private var archivePilots: [Int: Pilot] = [:]
    @State private var error: String?
    @State private var retry = 0

    private var activityBoxRace: ActivityBoxRaceSummary? {
        if case .activityBox(_, let race) = destination { return race }
        return nil
    }

    private struct PortraitLookup: Equatable, Sendable {
        let track: RaceTrack
        let start: Date
        let end: Date
        let raceID: String?
        let revision: Int
        let accountID: String?
        let finishes: [Int: PilotRaceMatch.Finish]
    }

    private struct PilotRow: Identifiable {
        let result: DriverResult
        let pilot: PilotPresentation
        var id: Int { result.id }
    }

    private var portraitLookup: PortraitLookup? {
        guard let details, let start = details.summary.startedAt, details.allowsPilotSearch || api == .activityBox,
              library.hasActivityBoxSession(on: details.summary.track), !details.drivers.isEmpty else {
            return nil
        }
        let limit = start.addingTimeInterval(30 * 60)
        let laps = details.drivers.flatMap(\.lapResults)
        let lastStamp = laps.compactMap(\.recordedAt).filter { $0 >= start && $0 <= limit }.max()
        let durations = details.drivers.map { driver in
            driver.lapResults.filter(\.countsForRace).compactMap(\.time).reduce(0.0) { $0 + Double($1) / 1000 }
        }
        let estimate = start.addingTimeInterval(max(60, durations.max() ?? 0))
        let end = min(limit, max(lastStamp ?? start, estimate))
        let finishes = details.drivers.compactMap { result in
            result.profile == nil ? PilotRaceMatch.Finish(result).map { (result.id, $0) } : nil
        }
        return PortraitLookup(track: details.summary.track, start: start, end: end, raceID: activityBoxRace?.id,
                              revision: resultsRevision, accountID: library.account(on: details.summary.track)?.id,
                              finishes: Dictionary(finishes, uniquingKeysWith: { first, _ in first }))
    }

    var body: some View {
        Group {
            if let details {
                if destination.allowsRefresh {
                    resultsList(details).refreshable { await loadResults() }
                } else {
                    resultsList(details)
                }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                LoadingIndicator("Загрузка результатов…")
            }
        }
        .navigationTitle(details?.summary.title ?? destination.summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let race = activityBoxRace {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ActivityBoxRaceCardsView(track: destination.summary.track, race: race)
                    } label: {
                        Label("Поделиться результатами", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: retry) {
            if details == nil { await loadResults() }
        }
        .task(id: portraitLookup) { [lookup = portraitLookup] in
            if let lookup, loadedLookup == lookup { return }
            loadedLookup = nil
            racePortraits = nil
            archiveKarts = [:]
            guard let lookup, let details else { return }
            archivePilots = [:]
            await loadRacePilots(lookup, race: details)
        }
        .task(id: kartChronoStart) { [start = kartChronoStart] in
            guard let start, let details else { return }
            let finishes = Dictionary(details.drivers.compactMap { result in
                PilotRaceMatch.Finish(result).map { (result.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            if let matches = try? await services.archive.pilots(on: details.summary.track, startedAt: start, matching: finishes),
               !Task.isCancelled {
                archivePilots.merge(matches) { known, _ in known }
            }
        }
    }

    private var kartChronoStart: Date? {
        guard let details, details.source == .kartChronoArchive else { return nil }
        return details.summary.startedAt
    }

    private func loadRacePilots(_ lookup: PortraitLookup, race: RaceResultPresentation, fromDriver: Bool = false) async {
        guard loadedLookup != lookup, !Task.isCancelled else { return }
        let windows = ActivityBoxRankingTime.raceWindows(start: lookup.start, end: lookup.end)
        let day = ArchiveTime.day(containing: lookup.start).map { [$0] } ?? []
        async let published = try? services.activityBoxAccounts.publishedPilotRecords(on: lookup.track, during: windows + day,
                                                                                      raceID: lookup.raceID)
        async let archived = try? services.archive.matchedDrivers(on: lookup.track, startedAt: lookup.start, matching: lookup.finishes)
        let matches = await archived
        guard !Task.isCancelled, lookup == portraitLookup else { return }
        for (id, driver) in matches ?? [:] {
            guard let reference = driver.profile else { continue }
            archivePilots[id] = Pilot(reference: reference, name: driver.name, nickname: driver.nickname)
            archiveKarts[id] = driver.kartForBestLap
        }
        let records = await published ?? []
        guard !Task.isCancelled, lookup == portraitLookup else { return }
        let finishes = race.drivers.compactMap { driver -> PilotRaceMatch.Finish? in
            guard var finish = PilotRaceMatch.Finish(driver) else { return nil }
            finish.kart = bestKart(driver)
            return finish
        }
        racePortraits = ActivityBoxRacePortraits(track: lookup.track, startedAt: lookup.start, records: records,
                                                 windows: windows, finishes: finishes)
        if !records.isEmpty { loadedLookup = lookup }
        await linkRacePilots(lookup, race: race, records: records, archiveChecks: fromDriver ? 0 : 4)
    }

    private func linkRacePilots(_ lookup: PortraitLookup, race: RaceResultPresentation, records: [ActivityBoxPilotRanking],
                                archiveChecks limit: Int) async {
        var archiveChecks = limit
        for result in race.drivers {
            guard !Task.isCancelled, library.hasActivityBoxSession(on: lookup.track) else { return }
            let identity = pilot(for: result, in: race).identity
            guard let archive = identity.archive, library.activityBoxPilot(for: archive.reference) == nil else { continue }
            if let known = identity.activityBox, library.allowsAutoLink(known) {
                library.link(archive, with: known)
                continue
            }
            guard archiveChecks > 0, let finish = PilotRaceMatch.Finish(result),
                  records.contains(where: { $0.pilotID != nil && $0.displayName.caseInsensitiveCompare(finish.name) == .orderedSame }) else {
                continue
            }
            archiveChecks -= 1
            let match = ArchiveRacePilotLookup(track: lookup.track, startedAt: lookup.start, finish: finish)
            await PilotPresentation.linkVerifiedArchiveProfile(archive, matchedBy: match, raceID: lookup.raceID,
                                                               services: services, library: library, published: records)
        }
    }

    private func resultsList(_ details: RaceResultPresentation) -> some View {
        let rows = details.drivers.map { PilotRow(result: $0, pilot: pilot(for: $0, in: details)) }
        let portrait: RacePortraitLookup = { id in
            guard let driver = details.drivers.first(where: { $0.id == id }) else { return nil }
            return pilot(for: driver, in: details).identity.activityBox
        }
        return List {
            raceHeader(details.summary)
            if let personal = details.personal { personalResult(personal) }
            if activityBoxRace != nil { RacePodium(portrait: portrait, drivers: details.drivers) }
            if let error {
                Section {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            } else if details.lapDataUnavailable {
                Section {
                    Text(details.source == .kartCenterArchive ? String(localized: "Покруговка этого заезда недоступна.") :
                         String(localized: "Activity Box не загрузил времена кругов. Потяните вниз, чтобы повторить."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if !details.highlights.isEmpty || details.fastestDriver != nil {
                Section("Итоги") {
                    ForEach(details.highlights) { ResultFactRow(fact: $0) }
                    if !details.highlights.contains(where: { $0.label == "Лучший круг" }),
                       let fastest = details.fastestDriver, let best = fastest.bestLap {
                        ResultFactRow(fact: ResultFact(label: "Лучший круг", value: fastest.name,
                                                      comparison: bestLapCaption(time: best, lap: fastest.bestLapNumber)))
                    }
                }
            }
            if activityBoxRace != nil { RacePaceComparison(details: details, portrait: portrait) }
            chartsLink(details, portrait: portrait)
            Section("Результаты") {
                if details.drivers.isEmpty {
                    Text("Нет результатов")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    let result = row.result
                    NavigationLink {
                        DriverResultsView(result: result, pits: details.pits.filter { $0.driverID == result.id },
                                          source: details.source, resolvePilot: { pilot(for: result, in: details) },
                                          completeLookup: {
                                              guard let lookup = portraitLookup else { return }
                                              await loadRacePilots(lookup, race: details, fromDriver: true)
                                          }, allowsSearch: details.allowsPilotSearch,
                                          raceStart: details.summary.startedAt, activityBoxRace: activityBoxRace,
                                          kartDestination: .forResult(result, race: details.summary, source: details.source),
                                          onArchiveMatch: { archivePilots[result.id] = $0 })
                    } label: {
                        DriverResultRow(result: result, pilot: row.pilot)
                    }
                }
            }
            kartChangesSection(details.kartChanges, source: details.source)
            if !details.pits.isEmpty {
                Section {
                    NavigationLink {
                        List {
                            DataSourceNotice(details.source)
                            ForEach(details.pits) { PitVisitRow(pit: $0) }
                        }
                        .navigationTitle("Остановки в боксах")
                    } label: {
                        LabeledContent("Остановки в боксах", value: String(details.pits.count))
                    }
                }
            }
            if let url = details.sourceURL {
                Section { Link(String(localized: "Открыть протокол на сайте"), destination: url) }
            }
        }
    }

    private func bestKart(_ result: DriverResult) -> String? {
        ActivityBoxKartRecord.kartNumber(result.kartForBestLap) ?? archiveKarts[result.id]
    }

    private func pilot(for result: DriverResult, in race: RaceResultPresentation) -> PilotPresentation {
        let archive = result.profile.map { Pilot(reference: $0, name: result.name, nickname: result.nickname) } ?? archivePilots[result.id]
        let portraits = racePortraits?.startedAt == race.summary.startedAt ? racePortraits : nil
        return .resolve(name: result.name, on: race.summary.track, library: library, archive: archive,
                        personID: result.activityBoxPersonID, matchingPersonalResult: result.id == race.personalDriverID,
                        racePortraits: portraits, kart: bestKart(result), bestLap: ArchiveTime.milliseconds(result.bestLap),
                        nickname: result.nickname)
    }

    @ViewBuilder
    private func kartChangesSection(_ changes: [KartChangeResult], source: DataSource) -> some View {
        if !changes.isEmpty {
            Section {
                NavigationLink {
                    List {
                        DataSourceNotice(source)
                        ForEach(changes) { change in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(change.driver ?? String(localized: "Без имени"))
                                Text("Карт №\(change.previousKart) → №\(change.nextKart)")
                                    .monospacedDigit()
                                let time = change.receivedAt.formatted(Date.FormatStyle.archiveClock)
                                Text(String(localized: "Круг \(change.lap) · пакет получен \(time) (МСК)"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .navigationTitle("Смены картов")
                } label: {
                    LabeledContent("Смены картов по табло", value: String(changes.count))
                }
            }
        }
    }

    private func raceHeader(_ race: RacePresentation) -> some View {
        Section("Заезд") {
            DataSourceNotice(sources: race.sources)
            LabeledContent("Трасса", value: race.track.name)
            LabeledContent("Дата", value: race.calendarDate ?? "—")
            RaceStartRows(race: race)
            if let count = race.participantCount {
                LabeledContent("Участники", value: String(count))
            }
            ForEach(race.facts) { ResultFactRow(fact: $0) }
        }
    }

    @ViewBuilder
    private func personalResult(_ result: RacePersonalResult) -> some View {
        Section("Мой результат") {
            DataSourceNotice(.activityBoxHistory)
            if let position = result.position { LabeledContent("Место", value: String(position)) }
            if let lap = result.bestLap { LabeledContent("Лучший круг", value: lap).monospacedDigit() }
            if let details, let id = details.personalDriverID,
               let driver = details.drivers.first(where: { $0.id == id }), let pace = RacePace(driver.lapResults) {
                DataSourceNotice(.activityBoxProtocol)
                LabeledContent("Медиана круга", value: ArchiveTime.formatted(pace.median))
                if let time = pace.bestThree {
                    LabeledContent("Среднее трёх лучших", value: ArchiveTime.formatted(time))
                }
                LabeledContent("В пределах 0,5 с от лучшего", value: "\(pace.nearBest) / \(pace.count)")
            }
        }
    }

    private func loadResults() async {
        error = nil
        do {
            let loaded = try await destination.results(using: services)
            try Task.checkCancellation()
            resultsRevision += 1
            details = loaded
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

}

private extension HeatResultsView {
    @ViewBuilder
    func chartsLink(_ details: RaceResultPresentation, portrait: @escaping RacePortraitLookup) -> some View {
        if details.drivers.contains(where: HeatChartData.canChart) ||
            (details.source == .kartCenterArchive && !HeatChartData.publishedSectorComparison(details.drivers).isEmpty) {
            Section {
                NavigationLink {
                    HeatChartsView(title: details.summary.title, drivers: details.drivers, source: details.source, portrait: portrait)
                        .task {
                            guard let lookup = portraitLookup else { return }
                            await loadRacePilots(lookup, race: details, fromDriver: true)
                        }
                } label: {
                    Label("Графики и сравнение", systemImage: "chart.xyaxis.line")
                }
            }
        }
    }
}

struct PitVisitRow: View {
    let pit: PitVisitResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(pit.driver ?? String(localized: "Круг \(pit.lap)"))
            let detail = [pit.driver == nil ? nil : String(localized: "Круг \(pit.lap)"), pit.time, pit.change].compactMap { $0 }
            Text(detail.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let queue = pit.pitlane {
                Text("Карты в боксах: \(queue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ResultFactRow: View {
    let fact: ResultFact

    var body: some View {
        LabeledContent(fact.localizedLabel) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(fact.localizedValue)
                if let comparison = fact.comparison {
                    Text(comparison)
                        .font(.caption)
                }
            }
            .multilineTextAlignment(.trailing)
        }
    }
}

func bestLapCaption(time: String, lap: Int?) -> String {
    lap.map { String(localized: "\(time) · круг \($0)") } ?? time
}

extension Date.FormatStyle {
    static var archiveClock: Self {
        Date.FormatStyle(date: .omitted, time: .standard, timeZone: ArchiveTime.moscow)
    }
}
