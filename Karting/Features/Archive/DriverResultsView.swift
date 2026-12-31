import KartingCore
import SwiftUI

struct DriverResultsView: View {
    let result: DriverResult
    let pits: [PitVisitResult]
    let source: DataSource
    let resolvePilot: @MainActor () -> PilotPresentation
    let completeLookup: @MainActor () async -> Void
    private var pilot: PilotPresentation { resolvePilot() }
    let allowsSearch: Bool
    let raceStart: Date?
    let activityBoxRace: ActivityBoxRaceSummary?
    let kartDestination: KartDestination?
    let onArchiveMatch: (Pilot) -> Void
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var api
    @Environment(PilotLibrary.self) private var library
    @State private var archiveMatch: (lookup: ArchiveRacePilotLookup, pilot: Pilot)?

    private var raceLookup: ArchiveRacePilotLookup? {
        guard allowsSearch || api == .activityBox || source == .kartChronoArchive, let raceStart,
              let finish = PilotRaceMatch.Finish(result) else { return nil }
        return ArchiveRacePilotLookup(track: pilot.track, startedAt: raceStart, finish: finish)
    }

    private var archiveLookup: ArchiveRacePilotLookup? {
        guard let raceLookup else { return nil }
        if let archive = pilot.identity.archive {
            guard library.hasActivityBoxSession(on: pilot.track), library.activityBoxPilot(for: archive.reference) == nil else { return nil }
        } else if let activityBox = pilot.identity.activityBox, library.archivePilot(for: activityBox) != nil {
            return nil
        }
        return raceLookup
    }

    private var matchedArchivePilot: Pilot? {
        guard let archiveMatch, archiveMatch.lookup == raceLookup else { return nil }
        return archiveMatch.pilot
    }

    #if DEBUG
    private var debugReport: (@MainActor () async throws -> String)? {
        guard let race = activityBoxRace else { return nil }
        return { [services, result, track = pilot.track] in
            let observedRaces = await services.activityBoxObservedRaces.recordedRaces(on: track)
            return try await services.activityBoxAccounts.probePilotProfile(in: race, on: track, result: result,
                                                                            observedRaces: observedRaces, archive: services.archive)
        }
    }
    #endif

    var body: some View {
        List {
            if result.publishedName != nil {
                pilotSection
            }
            Section("Итоги") {
                DataSourceNotice(source)
                if let position = result.position { LabeledContent("Место", value: position) }
                if let crew = result.crew { LabeledContent("Команда", value: crew) }
                if let nickname = result.nickname { LabeledContent("Никнейм", value: nickname) }
                if let kart = result.kart {
                    let label = result.stints.count > 1 ? String(localized: "Стартовый карт") : String(localized: "Карт")
                    if let kartDestination {
                        NavigationLink {
                            kartDestination.screen
                        } label: {
                            LabeledContent(label, value: kart)
                        }
                    } else {
                        LabeledContent(label, value: kart)
                    }
                }
                if let laps = result.laps { LabeledContent("Кругов", value: String(laps)) }
                if let best = result.bestLap {
                    let delta = result.facts.first { $0.label == "Лучший круг" }?.comparison
                    ResultFactRow(fact: ResultFact(label: "Лучший круг", value: bestLapCaption(time: best, lap: result.bestLapNumber),
                                                  comparison: delta))
                }
                ForEach(result.facts.filter { $0.label != "Лучший круг" }) { ResultFactRow(fact: $0) }
            }

            let pace = result.lapResults.filter { $0.isPaceLap && $0.number != nil && $0.time != nil }
            if HeatChartData.canChart(result) {
                Section("Темп по кругам") {
                    if pace.count > 1 {
                        LapPaceChart(laps: pace)
                            .frame(height: 160)
                            .padding(.vertical, 8)
                    }
                    NavigationLink {
                        HeatChartsView(title: result.resultLabel, drivers: [result], source: source,
                                       initialMetric: .lapTime, portrait: { _ in pilot.identity.activityBox })
                    } label: {
                        Label(result.publishedName == nil ? String(localized: "Графики заезда") : String(localized: "Графики пилота"),
                              systemImage: "chart.xyaxis.line")
                    }
                }
            }
            if !result.lapResults.isEmpty {
                Section("Покруговка") {
                    let table = LapTimeTable(result.lapResults)
                    ForEach(result.lapResults) { lap in
                        LapResultRow(lap: lap, table: table)
                    }
                }
            }
            ForEach(result.stints) { stint in
                Section("Стинт \(stint.number)") {
                    ForEach(stint.facts) { ResultFactRow(fact: $0) }
                }
            }
            if !pits.isEmpty {
                Section("Остановки в боксах") {
                    ForEach(pits) { PitVisitRow(pit: $0) }
                }
            }
        }
        .navigationTitle(result.publishedName == nil ? result.resultLabel : String(localized: "Результат заезда"))
        .navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: debugReport))
        #endif
        .task(id: archiveLookup) { [lookup = archiveLookup] in
            guard let lookup else { return }
            if pilot.identity.activityBox == nil {
                await completeLookup()
                guard !Task.isCancelled, archiveLookup == lookup else { return }
            }
            let archived = if let known = pilot.identity.archive { known } else { try? await lookup.pilot(in: services.archive) }
            guard let match = archived, !Task.isCancelled else { return }
            archiveMatch = (lookup, match)
            onArchiveMatch(match)
            if let activityBox = pilot.identity.activityBox, library.allowsAutoLink(activityBox) {
                library.rememberConfirmed([PilotLink(archive: match, activityBox: activityBox)], on: activityBox.track)
            } else {
                await PilotPresentation.linkVerifiedArchiveProfile(match, matchedBy: lookup, raceID: activityBoxRace?.id,
                                                                   services: services, library: library)
            }
        }
    }

    private var pilotSection: some View {
        Section {
            if !pilot.isMe, let archive = matchedArchivePilot ?? pilot.identity.archive {
                let resolved = PilotPresentation.resolve(name: pilot.name, on: pilot.track, library: library, archive: archive,
                                                         confirmed: pilot.identity.activityBox)
                PilotResultHeader(pilot: resolved, allowsSearch: allowsSearch, raceStart: raceStart)
                DataSourceNotice(.publicArchive)
            } else {
                PilotResultHeader(pilot: pilot, allowsSearch: allowsSearch, raceStart: raceStart)
            }
        }
    }
}

struct LapResultRow: View {
    let lap: LapResult
    let table: LapTimeTable
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(lap.number.map { String(localized: "Круг \($0)") } ?? lap.localizedLabels.first ?? String(localized: "Отсечка"))
                Spacer()
                if let time = lap.time {
                    Text(ArchiveTime.formatted(time))
                        .lapTint(lap.isPaceLap ? time : nil, in: table.laps)
                        .monospacedDigit()
                }
            }
            let timing = [
                lap.position.map { String(localized: "Место \($0)") },
                lap.gap.map { String(localized: "\($0) до лидера") },
                lap.interval.map { String(localized: "\($0) до предыдущего") }
            ].compactMap { $0 }
            Group {
                if !timing.isEmpty { Text(timing.joined(separator: " · ")) }
                if !lap.sectors.isEmpty { Text(sectorTimes) }
                if !markers.isEmpty { Text(markers.joined(separator: " · ")) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var sectorTimes: AttributedString {
        var line = AttributedString()
        for (index, time) in lap.sectors.enumerated() {
            guard let time else { continue }
            if !line.characters.isEmpty { line += AttributedString(" · ") }
            line += AttributedString("S\(index + 1) ")
            var value = AttributedString(ArchiveTime.formatted(time))
            if lap.isPaceLap, table.sectors.indices.contains(index), let pace = table.sectors[index].fraction(time) {
                value.foregroundColor = LapTimeScale.color(at: pace, scheme: scheme)
                if pace == 0 { value.font = .caption.bold() }
            }
            line += value
        }
        return line
    }

    private var markers: [String] {
        let labels = lap.localizedLabels
        var result = lap.number == nil ? Array(labels.dropFirst()) : labels
        if let stint = lap.stint { result.append(String(localized: "Стинт \(stint)")) }
        if let raceLap = lap.raceLap, raceLap != lap.number { result.append(String(localized: "Круг гонки \(raceLap)")) }
        if let time = lap.recordedAt { result.append(time.formatted(Date.FormatStyle.archiveClock)) }
        return result
    }
}
