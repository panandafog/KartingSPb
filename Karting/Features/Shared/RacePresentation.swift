import KartingCore
import SwiftUI

struct RacePresentation {
    let title: String
    let track: RaceTrack
    var startedAt: Date?
    var startReceivedAt: Date?
    var date: String?
    var time: String?
    var participantCount: Int?
    var facts: [ResultFact] = []
    var sources: [DataSource] = []

    static func live(_ race: LiveRace, on track: RaceTrack, start: Date?) -> Self {
        var facts = race.configuration.map { [ResultFact(label: String(localized: "Конфигурация"), value: $0)] } ?? []
        if !race.pitlaneKarts.isEmpty {
            facts.append(ResultFact(label: String(localized: "Карты в боксах"), value: race.pitlaneKarts.map(String.init).joined(separator: ", ")))
        }
        return Self(title: race.name, track: track, startedAt: start, startReceivedAt: race.startReceivedAt, facts: facts)
    }

    var startClock: String? { startedAt?.formatted(ArchiveTime.displayClock) ?? time }
    var calendarDate: String? { startedAt?.formatted(ArchiveTime.displayDate) ?? date.map(ArchiveTime.displayDate) }
    var dateAndTime: String? {
        let fields = [calendarDate, startedAt?.formatted(ArchiveTime.displayClock) ?? time].compactMap { $0 }
        return fields.isEmpty ? nil : fields.joined(separator: " · ")
    }
}

struct RaceStartRows: View {
    let race: RacePresentation

    var body: some View {
        if let time = race.startClock {
            LabeledContent("Старт (МСК)", value: time).monospacedDigit()
        } else if let received = race.startReceivedAt {
            LabeledContent("Старт получен (МСК)", value: received.formatted(ArchiveTime.displayClock)).monospacedDigit()
            DataSourceNotice(.onDevice)
        }
    }
}

enum RaceDestination: Identifiable {
    case archive(RaceTrack, HeatSummary)
    case activityBox(RaceTrack, ActivityBoxRaceSummary)
    case observed(ActivityBoxObservedRace)

    enum Key: Hashable {
        case archive(RaceTrack, DataSource, Int)
        case activityBox(RaceTrack, String)
        case observed(UUID)
    }

    var id: Key {
        switch self {
        case .archive(let track, let heat): .archive(track, heat.source, heat.id)
        case .activityBox(let track, let race): .activityBox(track, race.id)
        case .observed(let race): .observed(race.id)
        }
    }

    var summary: RacePresentation {
        switch self {
        case .archive(let track, let heat):
            RacePresentation(title: heat.name, track: track, date: heat.date, time: heat.time, participantCount: heat.driverCount,
                             sources: [heat.source])
        case .activityBox(let track, let race):
            RacePresentation(title: race.displayName, track: track, startedAt: race.startedAt,
                             sources: [.activityBoxHistory, .activityBoxProtocol])
        case .observed(let race):
            RacePresentation(title: race.title, track: race.track, startedAt: race.startedAt,
                             date: race.firstObservedAt.formatted(ArchiveTime.archiveDate),
                             participantCount: race.drivers.count, sources: [.activityBoxSaved])
        }
    }

    var allowsRefresh: Bool {
        if case .activityBox = self { return true }
        return false
    }

    var resultSource: DataSource {
        switch self {
        case .archive(_, let heat): heat.source
        case .activityBox: .activityBoxProtocol
        case .observed: .activityBoxSaved
        }
    }

    var personalResult: RacePersonalResult? {
        guard case .activityBox(_, let race) = self else { return nil }
        let position = race.finishPosition.flatMap { $0 > 0 ? $0 : nil }
        let bestLap = race.personalBestTime
        guard position != nil || bestLap != nil else { return nil }
        return RacePersonalResult(position: position, bestLap: bestLap)
    }

    @MainActor
    func results(using services: AppServices) async throws -> RaceResultPresentation {
        let details: HeatDetails
        let personalDriver: Int?
        switch self {
        case .archive(let track, let heat):
            details = try await services.archive.results(track: track, heat: heat)
            personalDriver = nil
        case .activityBox(let track, let race):
            details = try await services.activityBoxAccounts.race(race, on: track)
            personalDriver = race.personalDriver(in: details)
        case .observed(let race):
            details = race.details
            personalDriver = nil
        }

        let preview = summary
        let header = RacePresentation(title: details.title ?? preview.title, track: preview.track, startedAt: details.startedAt ?? preview.startedAt,
                                      date: preview.date, time: preview.time, participantCount: details.drivers.count, facts: details.metadata,
                                      sources: preview.sources)
        return RaceResultPresentation(summary: header, source: resultSource, personal: personalResult, personalDriverID: personalDriver,
                                      drivers: details.drivers, highlights: details.highlights, fastestDriver: details.fastestDriver,
                                      pits: details.pits, kartChanges: details.kartChanges, sourceURL: details.sourceURL,
                                      lapDataUnavailable: details.lapDataUnavailable)
    }
}

struct RacePersonalResult {
    let position: Int?
    let bestLap: String?
}

struct RaceResultPresentation {
    let summary: RacePresentation
    let source: DataSource
    let personal: RacePersonalResult?
    let personalDriverID: Int?
    let drivers: [DriverResult]
    let highlights: [ResultFact]
    let fastestDriver: DriverResult?
    let pits: [PitVisitResult]
    let kartChanges: [KartChangeResult]
    let sourceURL: URL?
    let lapDataUnavailable: Bool

    var allowsPilotSearch: Bool { source == .activityBoxProtocol || source == .activityBoxSaved }
}

struct RaceListItem: Identifiable {
    let destination: RaceDestination
    let details: [String]
    let bestLap: String?
    var bestLapLabel = String(localized: "Лучший круг")
    var id: RaceDestination.Key { destination.id }

    static func personal(_ race: ActivityBoxRaceSummary, on track: RaceTrack, showsPersonalResult: Bool = true,
                         matching names: [String] = []) -> Self {
        let destination = RaceDestination.activityBox(track, race)
        let personal = showsPersonalResult ? destination.personalResult : nil
        let position = personal?.position.map { String(localized: "Место \($0)") }
        let winner = showsPersonalResult ? race.winnerName.map { String(localized: "Победитель: \($0)") } : nil
        let matchingPilots = names.isEmpty ? nil : names.joined(separator: ", ")
        return Self(destination: destination, details: [destination.summary.dateAndTime, position, winner, matchingPilots].compactMap { $0 },
                    bestLap: personal?.bestLap, bestLapLabel: String(localized: "Ваш лучший круг"))
    }

    static func archived(_ heat: HeatSummary, on track: RaceTrack, description: String? = nil, bestLap: Int? = nil) -> Self {
        let preview = description ?? [heat.time, heat.driverCount.map { String(localized: "\($0) уч.") }].compactMap { $0 }.joined(separator: " · ")
        return Self(destination: .archive(track, heat), details: [preview], bestLap: bestLap.map(ArchiveTime.formatted))
    }

    static func observed(_ race: ActivityBoxObservedRace, bestLap: Int? = nil) -> Self {
        let date = bestLap == nil ? race.firstObservedAt : race.startedAt ?? race.firstObservedAt
        let time = "\(date.formatted(ArchiveTime.displayDate)) · \(date.formatted(ArchiveTime.displayClock))"
        return Self(destination: .observed(race), details: [bestLap == nil ? String(localized: "Наблюдение с \(time)") : time],
                    bestLap: bestLap.map(ArchiveTime.formatted))
    }
}

struct RaceLink: View {
    let item: RaceListItem
    var scale = LapTimeScale.empty

    var body: some View {
        NavigationLink {
            AnyView(HeatResultsView(destination: item.destination))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.destination.summary.title)
                    ForEach(Array(item.details.enumerated()), id: \.offset) { _, detail in
                        Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let time = item.bestLap {
                    Text(time).monospacedDigit().lapTint(ArchiveTime.milliseconds(time), in: scale)
                        .accessibilityLabel("\(item.bestLapLabel) \(time)")
                }
            }
        }
    }
}
