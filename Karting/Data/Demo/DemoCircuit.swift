import KartingCore
import Foundation

/// A single offline fixture supplies the archive, personal results, leaderboards and timing replay.
struct DemoCircuit: RaceArchive, PilotCatalog, LiveTimingSource {
    static let track = RaceTrack.premium
    static let names = ["Nova", "Comet", "Sparrow", "Orion", "Luna", "Blaze", "Vector", "Echo"]
    static let license = "KARTING SPB DEMO - NOT A VALID LICENSE"
    static let lapCount = 12

    struct Race: Sendable {
        let start: Date
        let heat: HeatSummary
        let details: HeatDetails
    }

    let now: Date
    let races: [Race]
    let pilots: [Pilot]

    init(now: Date = .now) {
        self.now = now
        let roster = Self.names.enumerated().map { index, name in
            Pilot(reference: Self.reference(.driver, index + 1), name: name)
        }
        pilots = roster
        let offsets = [0, 0, 1, 2, 4, 6, 8, 10, 12, 16, 20, 25, 30, 45, 70, 95, 140, 180, 230, 290]
        races = offsets.enumerated().map { index, days in
            let minutes = days * 1440 + (index == 1 ? 55 : 25)
            let start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 - Double(minutes * 60))
            return Self.makeRace(start: start, sequence: offsets.count - index, drivers: roster)
        }
    }

    private static func reference(_ kind: TimingProfileReference.Kind, _ id: Int) -> TimingProfileReference {
        guard let reference = TimingProfileReference(track: track, kind: kind, id: id) else {
            preconditionFailure("Demo IDs start at one")
        }
        return reference
    }

    private static func makeRace(start: Date, sequence: Int, drivers: [Pilot]) -> Race {
        let title = String(localized: "Демо · Заезд №\(sequence)")
        let heat = HeatSummary(id: sequence, name: title, date: start.formatted(ArchiveTime.archiveDate),
                               time: start.formatted(ArchiveTime.archiveClock), driverCount: drivers.count, source: .onDevice)
        var elapsed = Array(repeating: 0, count: drivers.count)
        var laps = Array(repeating: [LapResult](), count: drivers.count)
        var order = Array(drivers.indices)
        for lap in 1...lapCount {
            for index in drivers.indices {
                let variation = (lap * 331 + index * 257 + sequence * 89 + lap * index * 47) % 970
                let form = (index * 5 + sequence * 3) % 8 * 83
                let time = 34700 - sequence * 74 + form + variation + (lap == 1 ? 1900 : 0)
                elapsed[index] += time
                let first = time / 3 + variation / 4
                let second = time / 3 - 350
                laps[index].append(LapResult(id: lap, number: lap, time: time, raceLap: lap,
                                             sectors: [first, second, time - first - second],
                                             recordedAt: start.addingTimeInterval(Double(elapsed[index]) / 1000)))
            }
            order.sort { elapsed[$0] < elapsed[$1] }
            for (place, index) in order.enumerated() {
                laps[index][lap - 1].position = String(place + 1)
            }
        }
        let rows = order.enumerated().map { place, index in
            let kart = (index + sequence) % drivers.count + 1
            let best = laps[index].min { ($0.time ?? 0) < ($1.time ?? 0) }
            return DriverResult(id: index + 1, position: String(place + 1), name: drivers[index].displayName,
                                kart: String(kart), laps: lapCount, bestLap: best?.time.map(ArchiveTime.formatted),
                                bestLapNumber: best?.number, profile: drivers[index].reference,
                                activityBoxPersonID: String(index + 1), kartProfile: reference(.kart, kart), lapResults: laps[index])
        }
        return Race(start: start, heat: heat, details: HeatDetails(title: title, startedAt: start, drivers: rows))
    }

    func history(track: RaceTrack, before cursor: Int?) -> ArchivePage {
        let available = races.filter { race in cursor.map { Int(race.start.timeIntervalSince1970) < $0 } ?? true }
        let days = Dictionary(grouping: available, by: { $0.heat.date }).values.sorted { $0[0].start > $1[0].start }
        return ArchivePage(days: days.map { RaceDay(id: $0[0].heat.date, heats: $0.map(\.heat)) })
    }

    func publicHistory(track: RaceTrack, before cursor: Int?) -> ArchivePage { history(track: track, before: cursor) }

    func results(track: RaceTrack, heat: HeatSummary) throws -> HeatDetails {
        guard let race = races.first(where: { $0.heat.id == heat.id }) else { throw ArchiveError.format }
        return race.details
    }

    func startTime(track: RaceTrack, heatID: Int) -> Date? { races.first { $0.heat.id == heatID }?.start }
    func pilotSearchPage(track: RaceTrack, before cursor: Int?) -> (ArchivePage, [Pilot]) {
        (history(track: track, before: cursor), pilots)
    }
    func protocolPilots(track: RaceTrack, heatID: Int) -> [Pilot] { pilots }
    func recentPilots(for track: RaceTrack) -> [Pilot] { pilots }

    func pilotRankings(for scope: TimingRankingScope) -> [PilotRanking] {
        pilots.compactMap { pilot in
            profile(pilot.reference, period: scope.period).bestLap.map { PilotRanking(pilot: pilot, bestLap: $0) }
        }.sorted { $0.bestLap < $1.bestLap }
    }

    func kartRankings(for scope: TimingRankingScope) -> [KartRanking] {
        pilots.compactMap { pilot in
            let kart = Self.reference(.kart, pilot.reference.id)
            let stats = profile(kart, period: scope.period)
            guard let best = stats.bestLap else { return nil }
            return KartRanking(id: kart, bestLap: best, sample: KartLapSample(results: stats.results))
        }.sorted { $0.bestLap < $1.bestLap }
    }

    func profile(_ reference: TimingProfileReference, period: TimingPeriod) -> TimingProfile {
        let driver = reference.kind == .driver
        let results = races.compactMap { race -> TimingProfileResult? in
            guard now.timeIntervalSince(race.start) <= Double(period.days * 86400),
                  let row = race.details.drivers.first(where: { (driver ? $0.profile : $0.kartProfile) == reference }),
                  let time = ArchiveTime.milliseconds(row.bestLap) else { return nil }
            return TimingProfileResult(id: race.heat.id, heat: race.heat, lapTime: time, date: race.start, when: race.heat.time,
                                       counterpart: driver ? row.kartProfile : row.profile, counterpartName: driver ? row.kart : row.name)
        }
        let name = pilots.first { $0.reference == reference }?.displayName ?? "#\(reference.id)"
        return TimingProfile(name: name, lapCount: results.count * Self.lapCount, heatCount: results.count,
                             results: results, activityDays: results.compactMap(\.date))
    }

    func listedHeats(for drivers: Set<TimingProfileReference>, on day: Date) -> [TimingProfileReference: [HeatSummary]] {
        let matches = races.filter { ArchiveTime.day(containing: day)?.contains($0.start) == true }
        return Dictionary(uniqueKeysWithValues: drivers.map { ($0, matches.map(\.heat)) })
    }

    func profileURL(_ reference: TimingProfileReference, period: TimingPeriod) -> URL? { nil }
}

extension DemoCircuit {
    // Replay the actual crossings from one generated race. Start mid-race so the first frame already has lap times.
    func snapshot(at date: Date) -> LiveRace {
        let race = races[0]
        let elapsed = (max(0, date.timeIntervalSince(now)) + 148).truncatingRemainder(dividingBy: 400)
        let start = date.addingTimeInterval(-elapsed)
        let cutoff = race.start.addingTimeInterval(elapsed)
        var drivers = race.details.drivers.map { row in
            let completed = row.lapResults.prefix { ($0.recordedAt ?? .distantFuture) <= cutoff }
            let times = completed.compactMap(\.time)
            let duration = times.reduce(0, +)
            let crossing = start.addingTimeInterval(Double(duration) / 1000)
            return LiveDriver(id: String(row.id), name: row.name, kart: row.kart, laps: times.count, lastLap: times.last,
                              bestLap: times.min(), averageLap: times.isEmpty ? nil : duration / times.count,
                              previousLap: times.dropLast().last, lapBeforePrevious: times.dropLast(2).last,
                              sessionTime: duration, lapStartedAt: crossing, activityBoxPersonID: String(row.id))
        }
        drivers.sort { left, right in
            if left.laps != right.laps { return (left.laps ?? 0) > (right.laps ?? 0) }
            return (left.sessionTime ?? 0) < (right.sessionTime ?? 0)
        }
        for index in drivers.indices { drivers[index].position = index + 1 }
        return LiveRace(id: "demo-\(Int(start.timeIntervalSince1970.rounded()))", name: String(localized: "Демо · Спринт"),
                        drivers: drivers, flag: .running, lastNewLap: drivers.compactMap(\.lapStartedAt).max(),
                        progress: .remainingTime(seconds: 400 - Int(elapsed)), progressObservedAt: date,
                        startedAt: start, ranking: .position)
    }

    func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
        try await onEvent(.connected(.standard))
        #if DEBUG && targetEnvironment(simulator)
        if StoreScene.selected == .live {
            let time = StoreScene.replayTime
            try await onEvent(.update(receivedAt: time, race: snapshot(at: time)))
            try await Task.sleep(for: .seconds(3600))
            return
        }
        #endif
        while !Task.isCancelled {
            let time = Date.now
            try await onEvent(.update(receivedAt: time, race: snapshot(at: time)))
            try await Task.sleep(for: .seconds(1))
        }
    }
}
