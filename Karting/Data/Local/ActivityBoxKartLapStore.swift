import KartingCore
import Foundation

actor ActivityBoxKartLapStore: ActivityBoxKartObservations {
    private struct ObservedHeat: Codable, Equatable {
        let key: ActivityBoxLiveKartSamples.HeatKey
        let firstObservedAt: Date
        let venueTrack: RaceTrack?
        var participantIDs: Set<Int>
        var bestByKart: [String: Int]

        var track: RaceTrack { venueTrack ?? .premium }
    }

    private let archiveURL: URL
    private var cachedHeats: [ObservedHeat]?
    private var needsSave = false

    init(archiveURL: URL = URL.applicationSupportDirectory.appending(path: "ActivityBoxKartLaps.json")) {
        self.archiveURL = archiveURL
    }

    func clearLocalData() throws {
        do { try FileManager.default.removeItem(at: archiveURL) } catch CocoaError.fileNoSuchFile { }
        cachedHeats = []
        needsSave = false
    }

    func record(_ sample: ActivityBoxLiveKartSamples, on track: RaceTrack, at observedAt: Date) {
        guard !Task.isCancelled else { return }
        let previous = heats()
        let cutoff = Self.cutoff(for: .fortnight, at: observedAt)
        var updated = previous.filter { $0.firstObservedAt >= cutoff }
        if let index = updated.lastIndex(where: { heat in
            heat.track == track && heat.key == sample.heat && !heat.participantIDs.isDisjoint(with: sample.participantIDs)
        }) {
            updated[index].participantIDs.formUnion(sample.participantIDs)
            updated[index].bestByKart.merge(sample.lapsByKart, uniquingKeysWith: min)
        } else {
            updated.append(ObservedHeat(key: sample.heat, firstObservedAt: observedAt, venueTrack: track,
                                        participantIDs: sample.participantIDs, bestByKart: sample.lapsByKart))
        }
        if updated != previous {
            cachedHeats = updated
            needsSave = true
        }
        if needsSave { persist(updated) }
    }

    func kartStatistics(for period: TimingPeriod, on track: RaceTrack) -> [ActivityBoxObservedKart] {
        kartStatistics(for: period, on: track, now: .now)
    }

    func kartStatistics(for period: TimingPeriod, on track: RaceTrack, now: Date) -> [ActivityBoxObservedKart] {
        let cutoff = Self.cutoff(for: period, at: now)
        let bestByHeat = heats().filter { $0.track == track && (cutoff...now).contains($0.firstObservedAt) }.map(\.bestByKart)
        return ActivityBoxObservedKart.statistics(bestByHeat)
    }

    private func heats() -> [ObservedHeat] {
        if let cachedHeats { return cachedHeats }
        let data = try? Data(contentsOf: archiveURL)
        let saved = data.flatMap { try? JSONDecoder().decode([ObservedHeat].self, from: $0) } ?? []
        cachedHeats = saved
        return saved
    }

    private func persist(_ heats: [ObservedHeat]) {
        do {
            try FileManager.default.createDirectory(at: archiveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(heats)
            try data.write(to: archiveURL, options: .atomic)
            needsSave = false
        } catch {
            // Keep the new laps in memory and retry when the next packet contains a lap.
        }
    }

    private static func cutoff(for period: TimingPeriod, at now: Date) -> Date {
        now.addingTimeInterval(-Double(period.days * 86_400))
    }
}
