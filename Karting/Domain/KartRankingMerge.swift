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
    var adjusted: KartPaceAdjustment.Score?

    var heatCount: Int? { heats.isEmpty || missingArchiveSample ? nil : heats.count }

    var averageLap: Int? {
        guard let heatCount else { return nil }
        let sum = heats.reduce(0.0) { $0 + Double($1.lapTime) }
        return Int(exactly: (sum / Double(heatCount)).rounded())
    }
}

enum KartRankingMerge {
    static func entries(
        archive: [KartRanking], finishes: [ActivityBoxObservedRace], observed: [ActivityBoxObservedKart],
        published: [ActivityBoxKartRecord], for scope: TimingRankingScope, now: Date = .now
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
        let adjusted = KartPaceAdjustment.scores(samples: karts.flatMap {
            $0.value.paceSamples(kart: $0.key, track: scope.track, dates: start...now)
        })
        return karts.compactMap { number, sample in
            guard let bestLap = sample.bestLap else { return nil }
            return CombinedKartRanking(id: number, archive: sample.archive, bestLap: bestLap,
                                       heats: sample.heats.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) },
                                       missingArchiveSample: sample.missingArchiveSample, sources: sample.sources, adjusted: adjusted[number])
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
            let archive = archiveDriverResults.compactMap { result -> KartPaceAdjustment.Sample? in
                guard let driver = result.counterpart, driver.track == track, let date = result.date, dates.contains(date) else { return nil }
                return .init(kart: kart, driver: .archive(driver), source: result.heat.source, date: date,
                             configuration: result.heat.configuration, heatID: String(result.heat.id), time: result.lapTime)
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

enum KartPaceAdjustment {
    enum Driver: Hashable {
        case archive(TimingProfileReference)
        case activityBox(String)
    }

    struct Sample {
        let kart: String
        let driver: Driver
        let source: DataSource
        let date: Date
        let configuration: String?
        let heatID: String
        let time: Int
    }

    struct Score: Sendable {
        let group: Int
        let percent: Double
        let comparisons: Int
        let sources: [DataSource]
    }

    private struct Context: Hashable {
        let driver: Driver
        let day: Date
        let source: DataSource
        let configuration: String?
    }

    private struct Comparison {
        let other: String
        let difference: Double
        let weight: Double
    }

    static func scores(samples: [Sample]) -> [String: Score] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ArchiveTime.moscow
        let matched = Dictionary(grouping: samples.filter { $0.time > 0 }) { sample in
            Context(driver: sample.driver, day: calendar.startOfDay(for: sample.date),
                    source: sample.source, configuration: sample.configuration?.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var graph: [String: [Comparison]] = [:]
        var support: [String: Set<Context>] = [:]
        for (context, samples) in matched {
            let byKart = Dictionary(grouping: samples, by: \.kart)
            guard byKart.count > 1 else { continue }
            let paces = byKart.map { kart, runs in
                let heats = Dictionary(runs.map { ($0.heatID, $0.time) }, uniquingKeysWith: min)
                return (kart, log(median(heats.values.map(Double.init))))
            }.sorted { $0.0 < $1.0 }
            let weight = 1 / Double(paces.count - 1)
            for (index, left) in paces.enumerated() {
                support[left.0, default: []].insert(context)
                for right in paces.dropFirst(index + 1) {
                    let difference = left.1 - right.1
                    graph[left.0, default: []].append(.init(other: right.0, difference: difference, weight: weight))
                    graph[right.0, default: []].append(.init(other: left.0, difference: -difference, weight: weight))
                }
            }
        }

        // Separate fleets with no shared comparisons have no common reference pace.
        var remaining = Set(graph.keys)
        var groups: [[String]] = []
        while let seed = remaining.min() {
            var group = [seed]
            remaining.remove(seed)
            var cursor = 0
            while cursor < group.count {
                for edge in graph[group[cursor], default: []] where remaining.remove(edge.other) != nil { group.append(edge.other) }
                cursor += 1
            }
            groups.append(group.sorted())
        }
        groups.sort { (-$0.count, $0.first ?? "") < (-$1.count, $1.first ?? "") }

        var scores: [String: Score] = [:]
        for (index, group) in groups.enumerated() {
            let paces = fit(group: group, graph: graph)
            let baseline = median(paces)
            let sources = Set(group.flatMap { support[$0, default: []].map(\.source) }).sorted { $0.title < $1.title }
            for (kart, pace) in zip(group, paces) {
                let percent = (expm1(pace - baseline) * 1000).rounded() / 10
                scores[kart] = Score(group: index + 1, percent: percent == 0 ? 0 : percent,
                                     comparisons: support[kart, default: []].count, sources: sources)
            }
        }
        return scores
    }

    // Minimize the weighted error between each observed pair and the fitted difference.
    // Pin the first kart to zero, then remove that arbitrary reference by centering the fit.
    private static func fit(group: [String], graph: [String: [Comparison]]) -> [Double] {
        let others = Array(group.dropFirst())
        let index = Dictionary(uniqueKeysWithValues: others.enumerated().map { ($0.element, $0.offset) })
        let size = others.count
        var rows = Array(repeating: Array(repeating: 0.0, count: size + 1), count: size)
        for (i, kart) in others.enumerated() {
            for edge in graph[kart, default: []] {
                rows[i][i] += edge.weight
                rows[i][size] += edge.weight * edge.difference
                if let j = index[edge.other] { rows[i][j] -= edge.weight }
            }
        }
        for i in 0..<size {
            let pivot = rows[i][i]
            for j in i...size { rows[i][j] /= pivot }
            for k in 0..<size where k != i {
                let factor = rows[k][i]
                for j in i...size { rows[k][j] -= factor * rows[i][j] }
            }
        }
        return [0] + rows.map { $0[size] }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
