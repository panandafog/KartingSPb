import KartingCore
import Foundation

actor ActivityBoxKartLapStore: ActivityBoxKartObservations {
    private struct ObservedHeat: Codable, Equatable {
        let key: ActivityBoxLiveKartSamples.HeatKey
        let firstObservedAt: Date
        let venueTrack: RaceTrack?
        let localHeatKey: String?
        var participantIDs: Set<Int>
        var bestByKart: [String: Int]

        var track: RaceTrack { venueTrack ?? .premium }
    }

    private var history: LiveHistoryFile<ObservedHeat>

    init(archiveURL: URL = URL.applicationSupportDirectory.appending(path: "ActivityBoxKartLaps.json")) {
        history = LiveHistoryFile(url: archiveURL, merge: Self.merge)
    }

    func clearLocalData() throws {
        try history.clear()
    }

    func record(_ sample: ActivityBoxLiveKartSamples, on track: RaceTrack, at observedAt: Date, localHeatKey: String? = nil) {
        guard !Task.isCancelled else { return }
        history.record(ObservedHeat(key: sample.heat, firstObservedAt: observedAt, venueTrack: track, localHeatKey: localHeatKey,
                                    participantIDs: sample.participantIDs, bestByKart: sample.lapsByKart))
    }

    private static func merge(_ heats: inout [ObservedHeat], _ next: ObservedHeat) -> Bool {
        let cutoff = Self.cutoff(for: .fortnight, at: next.firstObservedAt)
        let count = heats.count
        heats.removeAll { $0.firstObservedAt < cutoff }
        guard let index = heats.firstIndex(where: {
            $0.track == next.track && $0.key == next.key && $0.localHeatKey == next.localHeatKey &&
                !$0.participantIDs.isDisjoint(with: next.participantIDs)
        }) else {
            heats.insert(next, at: 0)
            return true
        }
        let previous = heats[index]
        heats[index].participantIDs.formUnion(next.participantIDs)
        heats[index].bestByKart.merge(next.bestByKart, uniquingKeysWith: min)
        return count != heats.count || previous != heats[index]
    }

    func kartStatistics(for period: TimingPeriod, on track: RaceTrack) -> [ActivityBoxObservedKart] {
        kartStatistics(for: period, on: track, now: .now)
    }

    func kartStatistics(for period: TimingPeriod, on track: RaceTrack, now: Date) -> [ActivityBoxObservedKart] {
        let cutoff = Self.cutoff(for: period, at: now)
        let bestByHeat = history.read().filter { $0.track == track && (cutoff...now).contains($0.firstObservedAt) }.map(\.bestByKart)
        return ActivityBoxObservedKart.statistics(bestByHeat)
    }

    private static func cutoff(for period: TimingPeriod, at now: Date) -> Date {
        now.addingTimeInterval(-Double(period.days * 86_400))
    }
}
