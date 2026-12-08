import Foundation

struct TimingLiveState {
    let track: RaceTrack
    private var heatID: Int?
    private var name = ""
    private var mode: Int?
    private var drivers: [String: LiveDriver] = [:]
    private var recentLapTimes: [String: [Int: Int]] = [:]
    private var lastNewLap: Date?
    private var lastPassingAt: Date?
    private var elapsedMilliseconds: Int?
    private var pitlaneKarts: [Int] = []

    init(track: RaceTrack) {
        self.track = track
    }

    mutating func apply(_ text: String, now: Date) -> LiveRace? {
        guard let frame = try? JSONDecoder().decode(Frame.self, from: Data(text.utf8)),
              frame.track == nil || frame.track == track.rawValue else { return nil }
        let isSnapshot = heatID != frame.id
        if isSnapshot {
            self = Self(track: track)
            heatID = frame.id
        }
        if let title = frame.name { name = unbrandedRaceText(title) ?? "" }
        if let mode = frame.mode { self.mode = mode }
        if let elapsed = frame.elapsed, elapsed >= 0 {
            elapsedMilliseconds = max(elapsed, elapsedMilliseconds ?? 0)
        }
        if let karts = frame.pitlaneKarts { pitlaneKarts = karts.filter { $0 > 0 } }

        for update in frame.drivers ?? [] {
            updateDriver(update, isSnapshot: isSnapshot, now: now)
        }
        let progress = elapsedMilliseconds.flatMap { value -> LiveRace.Progress? in
            guard value > 0 || mode == 0 else { return nil }
            return .elapsed(seconds: value / 1000)
        }
        return LiveRace(id: heatID.map(String.init), name: name,
                        drivers: sortLiveDrivers(Array(drivers.values), mostLapsFirst: mode == 0),
                        lastNewLap: lastNewLap, progress: progress, lastPassingAt: lastPassingAt,
                        ranking: mode.map { $0 == 0 ? .position : .bestLap }, pitlaneKarts: pitlaneKarts)
    }

    private mutating func updateDriver(_ update: Update, isSnapshot: Bool, now: Date) {
        let id = String(update.driver.id)
        var row = drivers[id] ?? LiveDriver(id: id)
        if let value = update.driver.name, !value.isEmpty { row.name = value }
        if let value = update.position, value > 0 { row.position = value }
        if let kart = update.stint?.kart ?? update.number, kart > 0 { row.kart = String(kart) }
        if let stint = update.stint { row.stint = Self.mergeStint(stint, previous: row.stint) }

        let laps = (update.laps ?? []).compactMap { $0 }.filter { $0.number > 0 && ($0.time ?? 0) > 0 }
        updateLaps(laps, for: &row, newLapDate: isSnapshot ? nil : now)
        if row.position == 1 || mode != 0 { row.leaderGap = nil }
        if let best = update.bestTime, best > 0 {
            row.bestLap = best
        } else if let best = laps.compactMap(\.time).min() {
            row.bestLap = min(row.bestLap ?? best, best)
        }
        drivers[id] = row
    }

    private static func mergeStint(_ stint: Stint, previous: LiveStint?) -> LiveStint {
        var result = previous ?? LiveStint()
        if let number = stint.number, number != result.number { result = LiveStint(number: number) }
        if let laps = stint.length { result.laps = laps > 0 ? laps : nil }
        if let average = stint.avgTime { result.averageLap = average > 0 ? average : nil }
        if let best = stint.bestTime { result.bestLap = best > 0 ? best : nil }
        return result
    }

    private mutating func updateLaps(_ laps: [Lap], for row: inout LiveDriver, newLapDate: Date?) {
        guard let latest = laps.max(by: { $0.number < $1.number }) else { return }
        var times = recentLapTimes[row.id] ?? [:]
        for lap in laps { times[lap.number] = lap.time }
        let recent = times.sorted { $0.key > $1.key }.prefix(3)
        recentLapTimes[row.id] = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
        let previous = recent.dropFirst().map { $0.value }
        row.previousLap = previous.first
        row.lapBeforePrevious = previous.count == 2 ? previous[1] : nil

        if let date = laps.compactMap({ liveTimestamp($0.receivedAt) }).max() {
            lastPassingAt = max(lastPassingAt ?? date, date)
        }
        guard latest.number >= (row.laps ?? 0) else { return }
        if latest.number > (row.laps ?? 0) {
            if let newLapDate { lastNewLap = newLapDate }
            row.lapStartedAt = liveTimestamp(latest.receivedAt) ?? newLapDate
        } else if let date = liveTimestamp(latest.receivedAt) {
            row.lapStartedAt = date
        }
        row.laps = latest.number
        row.lastLap = latest.time
        if mode == 0, let gap = latest.gapTime, gap > 0 {
            row.leaderGap = .milliseconds(gap)
        } else {
            row.leaderGap = nil
        }
    }

    private struct Frame: Decodable {
        let id: Int
        let track: String?
        let name: String?
        let mode: Int?
        let elapsed: Int?
        let pitlaneKarts: [Int]?
        let drivers: [Update]?
    }

    private struct Update: Decodable {
        let driver: Driver
        let number: Int?
        let position: Int?
        let bestTime: Int?
        let laps: [Lap?]?
        let stint: Stint?
    }

    private struct Driver: Decodable {
        let id: Int
        let name: String?
    }

    private struct Lap: Decodable {
        let number: Int
        let time: Int?
        let gapTime: Int?
        let receivedAt: Int?
    }

    private struct Stint: Decodable {
        let kart: Int?
        let number: Int?
        let length: Int?
        let avgTime: Int?
        let bestTime: Int?
    }
}
