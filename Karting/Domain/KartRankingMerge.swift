import KartingCore
import Foundation

struct KartRankingHeat: Identifiable, Sendable {
    enum Key: Hashable {
        case archive(Int)
        case activityBox(UUID)
    }

    enum Origin: Sendable {
        case archive(HeatSummary, startedAt: Date?)
        case activityBox(ActivityBoxObservedRace)
    }

    let origin: Origin
    var lapTime: Int

    var id: Key {
        switch origin {
        case .archive(let heat, _): .archive(heat.id)
        case .activityBox(let race): .activityBox(race.id)
        }
    }

    var date: Date? {
        switch origin {
        case .archive(_, let startedAt): startedAt
        case .activityBox(let race): race.startedAt ?? race.startReceivedAt ?? race.firstObservedAt
        }
    }
}

struct CombinedKartRanking: Identifiable, Sendable {
    let id: String
    let archive: TimingProfileReference?
    let bestLap: Int
    let heats: [KartRankingHeat]
    let missingArchiveSample: Bool
    let sources: [DataSource]
    let trend: KartPaceAdjustment.Trend?
    let insights: [KartPaceAdjustment.Insight]
    let matches: [KartPaceAdjustment.HeadToHead]
    let adjustments: [KartPaceAdjustment.Method: KartPaceAdjustment.Score]

    var heatCount: Int? { heats.isEmpty || missingArchiveSample ? nil : heats.count }

    var averageLap: Int? {
        guard let heatCount else { return nil }
        let sum = heats.reduce(0.0) { $0 + Double($1.lapTime) }
        return Int(exactly: (sum / Double(heatCount)).rounded())
    }
}

enum KartRankingMerge {
    /// When the period changes in an archive profile, the fleet comparison belongs to
    /// the previous period. Use only results from the newly loaded kart profile.
    static func profileInsights(_ profile: TimingProfile, for kart: TimingProfileReference, period: TimingPeriod,
                                now: Date = .now) -> [KartPaceAdjustment.Insight] {
        guard kart.kind == .kart else { return [] }
        let number = String(kart.id)
        let start = now.addingTimeInterval(-Double(period.days * 86_400))
        let sample = KartSample(archiveDriverResults: profile.results)
        let evidence = sample.paceSamples(kart: number, track: kart.track, dates: start...now)
        return KartPaceAdjustment.insights(samples: evidence)[number] ?? []
    }

    static func entries(
        archive: [KartRanking], finishes: [ActivityBoxObservedRace], observed: [ActivityBoxObservedKart],
        published: [ActivityBoxKartRecord], for scope: TimingRankingScope, now: Date = .now,
        includeTrends: Bool = false, includeInsights: Bool = false
    ) -> [CombinedKartRanking] {
        var karts: [String: KartSample] = [:]
        for kart in archive where kart.id.track == scope.track {
            let number = String(kart.id.id)
            karts[number, default: KartSample()].archive = kart.id
            karts[number, default: KartSample()].archiveDriverResults = kart.sample?.driverResults ?? []
            karts[number, default: KartSample()].missingArchiveSample = kart.sample == nil
            karts[number, default: KartSample()].record(lap: kart.bestLap, source: scope.track.publicCatalogSource)
            for result in kart.sample?.results ?? [] {
                let heat = KartRankingHeat(origin: .archive(result.heat, startedAt: result.date), lapTime: result.lapTime)
                karts[number, default: KartSample()].heats.append(heat)
                karts[number, default: KartSample()].record(lap: result.lapTime, source: result.heat.source)
            }
        }
        let start = now.addingTimeInterval(-Double(scope.period.days * 86_400))
        for race in finishes where race.track == scope.track {
            let date = race.startedAt ?? race.startReceivedAt ?? race.firstObservedAt
            guard (start...now).contains(date), race.finishReceivedAt <= now else { continue }
            for (kart, time) in race.bestLapByKart {
                karts[normalized(kart), default: KartSample()].record(race: race, lap: time)
            }
        }
        for result in observed { karts[normalized(result.id), default: KartSample()].record(lap: result.bestLap, source: .activityBoxSaved) }
        for result in published { karts[normalized(result.id), default: KartSample()].record(lap: result.bestLap, source: .activityBoxRanking) }
        let evidence = karts.flatMap {
            $0.value.paceSamples(kart: $0.key, track: scope.track, dates: start...now)
        }
        let trends = includeTrends ? KartPaceAdjustment.trends(samples: evidence, period: scope.period, now: now) : [:]
        let insights = includeInsights ? KartPaceAdjustment.insights(samples: evidence) : [:]
        let matches = KartPaceAdjustment.headToHead(samples: evidence)
        let adjustments = Dictionary(uniqueKeysWithValues: KartPaceAdjustment.Method.allCases.map { method in
            (method, KartPaceAdjustment.scores(samples: evidence, method: method))
        })
        return karts.compactMap { number, sample in
            guard let bestLap = sample.bestLap else { return nil }
            return CombinedKartRanking(id: number, archive: sample.archive, bestLap: bestLap,
                                       heats: sample.heats.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) },
                                       missingArchiveSample: sample.missingArchiveSample, sources: sample.sources,
                                       trend: trends[number], insights: insights[number] ?? [], matches: matches[number] ?? [],
                                       adjustments: adjustments.compactMapValues { $0[number] })
        }
    }

    private static func normalized(_ kart: String) -> String { Int(kart).map(String.init) ?? kart }

    private struct KartSample {
        var archive: TimingProfileReference?
        var bestLap: Int?
        var heats: [KartRankingHeat] = []
        var missingArchiveSample = false
        var sources: [DataSource] = []
        var archiveDriverResults: [TimingProfileResult] = []

        func paceSamples(kart: String, track: RaceTrack, dates: ClosedRange<Date>) -> [KartPaceAdjustment.Sample] {
            let archive = archiveDriverResults.compactMap { result in
                KartPaceAdjustment.ArchiveRun(result)?.sample(kart: kart, track: track, dates: dates, source: result.heat.source)
            }
            let saved = heats.flatMap { observation -> [KartPaceAdjustment.Sample] in
                guard case .activityBox(let race) = observation.origin, let date = observation.date else { return [] }
                return race.drivers.compactMap { driver in
                    guard let id = driver.personID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.allSatisfy({ $0 == "0" }),
                          let best = driver.laps.filter({ lap in
                              ActivityBoxKartRecord.kartNumber(lap.kart).map(KartRankingMerge.normalized) == kart && lap.time > 0
                          }).map(\.time).min() else { return nil }
                    return .init(kart: kart, driver: .activityBox(id), source: .activityBoxSaved, date: date,
                                 configuration: nil, heatID: race.id.uuidString, time: best)
                }
            }
            return archive + saved
        }

        mutating func record(lap: Int, source: DataSource) {
            guard lap > 0 else { return }
            bestLap = min(bestLap ?? lap, lap)
            if !sources.contains(source) { sources.append(source) }
        }

        mutating func record(race: ActivityBoxObservedRace, lap: Int) {
            guard lap > 0 else { return }
            record(lap: lap, source: .activityBoxSaved)
            let candidates = heats.indices.filter { index in
                guard case .archive(_, let start) = heats[index].origin else { return false }
                return start.map { possibleArchiveStart($0, for: race) } ?? true
            }
            if !candidates.isEmpty {
                let exact = candidates.filter { heats[$0].date != nil && heats[$0].lapTime == lap }
                if exact.count == 1, let index = exact.first {
                    heats[index].lapTime = min(heats[index].lapTime, lap)
                } else if candidates.count == 1, let index = candidates.first, heats[index].date != nil, race.startedAt != nil {
                    heats[index].lapTime = min(heats[index].lapTime, lap)
                }
                // A plausible overlap is counted once even when the sources cannot be matched uniquely.
                return
            }
            if let index = heats.firstIndex(where: { entry in
                guard case .activityBox(let saved) = entry.origin else { return false }
                return sameObservation(saved, race, equalLap: entry.lapTime == lap)
            }) {
                heats[index].lapTime = min(heats[index].lapTime, lap)
            } else {
                heats.append(KartRankingHeat(origin: .activityBox(race), lapTime: lap))
            }
        }

        private func possibleArchiveStart(_ start: Date, for race: ActivityBoxObservedRace) -> Bool {
            if let known = race.startedAt {
                return abs(start.timeIntervalSince(known)) < 60
            }
            if let received = race.startReceivedAt {
                return (-90...60).contains(start.timeIntervalSince(received))
            }
            let earliest = race.firstObservedAt.addingTimeInterval(-30 * 60)
            return earliest <= start && start <= race.finishReceivedAt
        }

        private func sameObservation(_ left: ActivityBoxObservedRace, _ right: ActivityBoxObservedRace, equalLap: Bool) -> Bool {
            if left.id == right.id { return true }
            if let start = left.startedAt, let other = right.startedAt { return start == other }
            return equalLap && left.title == right.title && abs(left.finishReceivedAt.timeIntervalSince(right.finishReceivedAt)) < 60
        }
    }
}
