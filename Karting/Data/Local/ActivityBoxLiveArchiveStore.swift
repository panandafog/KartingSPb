import KartingCore
import Foundation

actor ActivityBoxLiveArchiveStore: ActivityBoxObservedRaces {
    // A numeric row can be reassigned, including after several packets without it.
    private struct Slot {
        var personID: String?
        var name: String?
        var count: Int?
        var conflicted = false

        mutating func observe(_ driver: LiveDriver) {
            if let person = ActivityBoxPilotIdentity.id(driver.activityBoxPersonID) {
                if let personID, personID != person { conflicted = true }
                personID = person
            }
            if let next = driver.name, !next.isEmpty {
                if let name, name != next { conflicted = true }
                name = next
            }
            if let laps = driver.laps {
                if let count, count > laps { conflicted = true }
                count = laps
            }
        }
    }

    private struct ObservedHeat {
        let firstObservedAt: Date
        let startReceivedAt: Date?
        let startedAt: Date?
        var race: LiveRace
        var lapsByDriver: [String: [Int: ActivityBoxObservedRace.Lap]] = [:]
        var kartChanges: [(driver: String, change: KartChangeResult)] = []
        var slots: [String: Slot] = [:]

        init(race: LiveRace, observedAt: Date, sawStart: Bool) {
            self.race = race
            firstObservedAt = observedAt
            startReceivedAt = sawStart ? observedAt : nil
            startedAt = race.startedAt
            for row in race.drivers where Self.participantID(row) != nil {
                slots[row.id, default: Slot()].observe(row)
            }
        }

        func matches(_ next: LiveRace) -> Bool {
            guard LiveHeat(race) == LiveHeat(next) else { return false }
            return next.drivers.contains { slots[$0.id] != nil }
        }

        mutating func recordLaps(in next: LiveRace, at now: Date) {
            let previous = Dictionary(race.drivers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for driver in next.drivers {
                guard let id = Self.participantID(driver) else { continue }
                slots[id, default: Slot()].observe(driver)
                guard slots[id]?.conflicted == false, let before = previous[id],
                      let count = driver.laps, let previousCount = before.laps else { continue }
                let previousKart = ActivityBoxKartRecord.kartNumber(before.kart)
                let currentKart = ActivityBoxKartRecord.kartNumber(driver.kart)
                if previousCount > 0, count >= previousCount, let previousKart, let currentKart, previousKart != currentKart {
                    kartChanges.append((id, KartChangeResult(
                        id: kartChanges.count, driver: driver.name ?? before.name, previousKart: previousKart,
                        nextKart: currentKart, lap: count, receivedAt: now
                    )))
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
                let slot = slots[driver.id]
                let conflicted = slot?.conflicted == true
                let laps = conflicted ? [] : lapsByDriver[driver.id]?.values.sorted { $0.number < $1.number } ?? []
                return ActivityBoxObservedRace.Driver(name: driver.name, position: driver.position,
                                                       kart: ActivityBoxKartRecord.kartNumber(driver.kart), lapCount: driver.laps,
                                                       bestLap: driver.bestLap, averageLap: driver.averageLap,
                                                       gap: driver.leaderGap?.formatted, interval: driver.interval?.formatted, laps: laps,
                                                       personID: conflicted ? nil : slot?.personID ?? driver.activityBoxPersonID)
            }
            let changes = kartChanges.filter { slots[$0.driver]?.conflicted == false }.map(\.change)
            return ActivityBoxObservedRace(id: UUID(), title: race.name.isEmpty ? "Заезд" : race.name, startedAt: startedAt,
                                           firstObservedAt: firstObservedAt, startReceivedAt: startReceivedAt,
                                           finishReceivedAt: now, drivers: drivers, kartChanges: changes, venueTrack: track)
        }

        private static func participantID(_ driver: LiveDriver) -> String? {
            guard let id = Int(driver.id), id > 0 else { return nil }
            return driver.id
        }
    }

    private var history: LiveHistoryFile<ActivityBoxObservedRace>
    private var activeHeats: [RaceTrack: ObservedHeat] = [:]
    private var previousPhases: [RaceTrack: LiveRace.Phase] = [:]
    private var lastReceived: [RaceTrack: Date] = [:]

    init(archiveURL: URL = URL.applicationSupportDirectory.appending(path: "ActivityBoxObservedRaces.json")) {
        history = LiveHistoryFile(url: archiveURL) { races, race in
            races.insert(race, at: 0)
            return true
        }
    }

    func clearLocalData() throws {
        try history.clear()
        activeHeats.removeAll()
        previousPhases.removeAll()
        lastReceived.removeAll()
    }

    func beginConnection(on track: RaceTrack) {
        guard !Task.isCancelled else { return }
        previousPhases[track] = nil
    }

    @discardableResult
    func observe(_ race: LiveRace, on track: RaceTrack, at now: Date) -> Date? {
        guard !Task.isCancelled else { return nil }
        if let last = lastReceived[track] {
            if previousPhases[track] == nil {
                // Only a short reconnect can bridge two observations of the same heat.
                if !(0...90).contains(now.timeIntervalSince(last)) { activeHeats[track] = nil }
            } else if now < last {
                return nil
            }
        }
        lastReceived[track] = now
        history.retry()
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
                startReceivedAt = active?.startReceivedAt
            } else if race.id != nil && !race.drivers.isEmpty {
                // A zero-lap running snapshot after waiting can mark receipt of the start signal.
                let sawStart = phase == .running && (previousPhases[track] == .waiting || previousPhases[track] == .finished)
                    && race.drivers.contains { $0.laps == 0 } && race.drivers.allSatisfy { ($0.laps ?? 0) == 0 }
                active = ObservedHeat(race: race, observedAt: now, sawStart: sawStart)
                startReceivedAt = active?.startReceivedAt
            }
        case .finished:
            // Some feeds send the flag before they publish the final roster.
            if race.drivers.isEmpty, let current = active, LiveHeat(current.race) == LiveHeat(race) {
                return current.startReceivedAt
            }
            if active?.matches(race) == true, var completed = active {
                completed.recordLaps(in: race, at: now)
                startReceivedAt = completed.startReceivedAt
                history.record(completed.finish(at: now, on: track))
            }
            active = nil
        case .waiting:
            active = nil
        case .snapshot, .warmup, .stopped:
            break
        }
        return startReceivedAt
    }

    func recordedRaces(on track: RaceTrack) -> [ActivityBoxObservedRace] {
        history.read().filter { $0.track == track }
    }

    func archivedKartStatistics(on track: RaceTrack) -> [ActivityBoxObservedKart] {
        ActivityBoxObservedKart.statistics(recordedRaces(on: track).map(\.bestLapByKart))
    }

    func kartHistory(for kart: String, on track: RaceTrack) -> [ActivityBoxKartRace] {
        recordedRaces(on: track).compactMap { race in
            race.bestLapByKart[kart].map { ActivityBoxKartRace(race: race, bestLap: $0) }
        }.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }
}
