import KartingCore
import Foundation

actor ActivityBoxLiveArchiveStore: ActivityBoxObservedRaces {
    private struct ObservedHeat {
        let firstObservedAt: Date
        let startReceivedAt: Date?
        let startedAt: Date?
        var race: LiveRace
        var lapsByDriver: [String: [Int: ActivityBoxObservedRace.Lap]] = [:]
        var kartChanges: [KartChangeResult] = []

        func matches(_ next: LiveRace) -> Bool {
            guard let id = race.id, id == next.id else { return false }
            let ids = Set(race.drivers.compactMap { Self.participantID($0) })
            return next.drivers.contains { Self.participantID($0).map(ids.contains) == true }
        }

        mutating func recordLaps(in next: LiveRace, at now: Date) {
            let previous = Dictionary(race.drivers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for driver in next.drivers {
                guard let id = Self.participantID(driver), let before = previous[id],
                      let count = driver.laps, let previousCount = before.laps else { continue }
                let previousKart = ActivityBoxKartRecord.kartNumber(before.kart)
                let currentKart = ActivityBoxKartRecord.kartNumber(driver.kart)
                if previousCount > 0, count >= previousCount, let previousKart, let currentKart, previousKart != currentKart {
                    kartChanges.append(KartChangeResult(
                        id: kartChanges.count, driver: driver.name ?? before.name, previousKart: previousKart,
                        nextKart: currentKart, lap: count, receivedAt: now
                    ))
                }
                guard count > 0, previousCount == count - 1, let time = driver.lastLap, time > 0 else { continue }
                let lap = ActivityBoxObservedRace.Lap(
                    number: count, time: time, position: driver.position,
                    kart: currentKart == previousKart ? currentKart : nil, gap: driver.leaderGap?.formatted,
                    interval: driver.interval?.formatted, receivedAt: now
                )
                if lapsByDriver[id]?[count] == nil { lapsByDriver[id, default: [:]][count] = lap }
            }
            race = next
        }

        func finish(at now: Date, on track: RaceTrack) -> ActivityBoxObservedRace {
            let drivers = race.drivers.map { driver in
                let laps = lapsByDriver[driver.id]?.values.sorted { $0.number < $1.number } ?? []
                return ActivityBoxObservedRace.Driver(name: driver.name, position: driver.position,
                                                       kart: ActivityBoxKartRecord.kartNumber(driver.kart), lapCount: driver.laps,
                                                       bestLap: driver.bestLap, averageLap: driver.averageLap,
                                                       gap: driver.leaderGap?.formatted, interval: driver.interval?.formatted, laps: laps,
                                                       personID: driver.activityBoxPersonID)
            }
            return ActivityBoxObservedRace(id: UUID(), title: race.name.isEmpty ? "Заезд" : race.name, startedAt: startedAt,
                                           firstObservedAt: firstObservedAt, startReceivedAt: startReceivedAt,
                                           finishReceivedAt: now, drivers: drivers, kartChanges: kartChanges, venueTrack: track)
        }

        private static func participantID(_ driver: LiveDriver) -> String? {
            guard let id = Int(driver.id), id > 0 else { return nil }
            return driver.id
        }
    }

    private let archiveURL: URL
    private var cachedRaces: [ActivityBoxObservedRace]?
    private var activeHeats: [RaceTrack: ObservedHeat] = [:]
    private var previousPhases: [RaceTrack: LiveRace.Phase] = [:]
    private var needsSave = false

    init(archiveURL: URL = URL.applicationSupportDirectory.appending(path: "ActivityBoxObservedRaces.json")) {
        self.archiveURL = archiveURL
    }

    func clearLocalData() throws {
        do { try FileManager.default.removeItem(at: archiveURL) } catch CocoaError.fileNoSuchFile { }
        cachedRaces = []
        activeHeats.removeAll()
        previousPhases.removeAll()
        needsSave = false
    }

    func beginConnection(on track: RaceTrack) {
        previousPhases[track] = nil
    }

    @discardableResult
    func observe(_ race: LiveRace, on track: RaceTrack, at now: Date) -> Date? {
        guard !Task.isCancelled else { return nil }
        let phase = race.phase(at: now)
        var startReceivedAt: Date?
        var active = activeHeats[track]
        defer {
            activeHeats[track] = active
            previousPhases[track] = phase
        }
        switch phase {
        case .running, .paused:
            if active?.matches(race) == true {
                active?.recordLaps(in: race, at: now)
            } else if race.id != nil && !race.drivers.isEmpty {
                // A zero-lap running snapshot after waiting can mark receipt of the start signal.
                let sawStart = phase == .running && (previousPhases[track] == .waiting || previousPhases[track] == .finished)
                    && race.drivers.contains { $0.laps == 0 } && race.drivers.allSatisfy { ($0.laps ?? 0) == 0 }
                active = ObservedHeat(firstObservedAt: now, startReceivedAt: sawStart ? now : nil,
                                      startedAt: race.startedAt, race: race)
            }
            if active?.matches(race) == true { startReceivedAt = active?.startReceivedAt }
        case .finished:
            if active?.matches(race) == true, var completed = active {
                completed.recordLaps(in: race, at: now)
                startReceivedAt = completed.startReceivedAt
                save(completed.finish(at: now, on: track))
            }
            active = nil
        case .waiting:
            active = nil
        case .snapshot, .warmup, .stopped:
            break
        }
        if needsSave { persist() }
        return startReceivedAt
    }

    func recordedRaces(on track: RaceTrack) -> [ActivityBoxObservedRace] {
        allRaces().filter { $0.track == track }
    }

    func archivedKartStatistics(on track: RaceTrack) -> [ActivityBoxObservedKart] {
        ActivityBoxObservedKart.statistics(recordedRaces(on: track).map(\.bestLapByKart))
    }

    func kartHistory(for kart: String, on track: RaceTrack) -> [ActivityBoxKartRace] {
        recordedRaces(on: track).compactMap { race in
            race.bestLapByKart[kart].map { ActivityBoxKartRace(race: race, bestLap: $0) }
        }.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    private func allRaces() -> [ActivityBoxObservedRace] {
        if let cachedRaces { return cachedRaces }
        let data = try? Data(contentsOf: archiveURL)
        let saved = data.flatMap { try? JSONDecoder().decode([ActivityBoxObservedRace].self, from: $0) } ?? []
        cachedRaces = saved
        return saved
    }

    private func save(_ race: ActivityBoxObservedRace) {
        var races = allRaces()
        races.insert(race, at: 0)
        cachedRaces = races
        needsSave = true
    }

    private func persist() {
        guard let cachedRaces else { return }
        do {
            try FileManager.default.createDirectory(at: archiveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cachedRaces)
            try data.write(to: archiveURL, options: .atomic)
            needsSave = false
        } catch {
            // Keep the result visible and retry on the next live packet.
        }
    }
}
