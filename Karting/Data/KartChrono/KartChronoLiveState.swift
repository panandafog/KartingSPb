import Foundation

struct KartChronoLiveState {
    private var heatID: String?
    private var name = ""
    private var flag: LiveRace.Phase?
    private var drivers: [String: LiveDriver] = [:]
    private var lastNewLap: Date?
    private var lastPassingAt: Date?
    private var yellowLapAt: Date?
    private var lastSessionAt: Date?
    private var startsByDriver: [String: Date] = [:]
    private var ranking: LiveRace.Ranking?
    private var configuration: String?
    private var finishType: String?
    private var totalLaps: Int?
    private var lapsToGo: Int?
    private var secondsToGo: Int?
    private var elapsedSeconds: Int?

    mutating func apply(_ text: String, now: Date) -> LiveRace? {
        guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            return nil
        }
        // Field numbers are those used by Kart Chrono's public scoreboard.
        let incomingID = frame["111"] as? String
        if frame["command"] as? String == "clear" || (incomingID != nil && incomingID != heatID) {
            self = Self()
        }
        if let incomingID { heatID = incomingID }
        updateRaceFields(frame)
        if let changes = frame["changes"] as? [String: [String: [String: Any]]] {
            updateSessions(changes)
        }

        var removedIDs = frame["removeCompetitors"] as? [Int] ?? []
        if let replacements = frame["replaceCompetitors"] as? [[String: Any]] {
            removedIDs.append(contentsOf: replacements.compactMap { $0["oldCompetitorId"] as? Int })
        }
        for id in removedIDs { drivers.removeValue(forKey: String(id)) }
        for (id, fields) in frame["results"] as? [String: [String: Any]] ?? [:] {
            updateResult(for: id, fields: fields, now: now)
        }
        for (id, fields) in frame["sessions"] as? [String: [String: Any]] ?? [:] {
            guard var row = drivers[id] else { continue }
            if let time = fields["29"] as? Int { row.sessionTime = time >= 0 ? time : nil }
            if let time = fields["44"] as? Int {
                let lapTime = time >= 0 ? time : nil
                if lapTime != row.currentLapTime || row.lapStartedAt == nil {
                    row.lapStartedAt = lapTime.map { now.addingTimeInterval(-Double($0) / 1000) }
                }
                row.currentLapTime = lapTime
            }
            drivers[id] = row
        }
        return snapshot
    }

    private mutating func updateRaceFields(_ frame: [String: Any]) {
        if let title = frame["104"] as? String { name = unbrandedRaceText(ArchiveHTML.plainText(title)) ?? "" }
        if let value = frame["100"] as? Int { elapsedSeconds = value >= 0 ? value : nil }
        if let value = frame["101"] as? Int { secondsToGo = value >= 0 ? value : nil }
        if let value = frame["102"] as? Int { totalLaps = value > 0 ? value : nil }
        if let value = frame["103"] as? Int { lapsToGo = value >= 0 ? value : nil }
        if let value = frame["108"] as? String { finishType = value }
        if let value = frame["107"] as? Int { ranking = value == 0 ? .bestLap : .position }
        if let value = frame["501"] as? String { configuration = unbrandedRaceText(ArchiveHTML.plainText(value)) }
        if let code = frame["106"] as? Int {
            flag = switch code {
            case 2: .stopped
            case 3: .finished
            case 4: .warmup
            default: nil
            }
        }
    }

    private mutating func updateResult(for id: String, fields: [String: Any], now: Date) {
        var row = drivers[id] ?? LiveDriver(id: id)
        if let position = fields["1"] as? Int { row.position = position > 0 ? position : nil }
        if let kart = fields["3"] { row.kart = Self.kartNumber(kart) }
        if let name = fields["4"] as? String { row.name = ArchiveHTML.plainText(name) }
        if let model = fields["21"] as? String {
            let name = ArchiveHTML.plainText(model)
            row.kartModel = name.isEmpty ? nil : name
        }
        if let count = fields["13"] as? Int {
            if let previous = row.laps, count > previous {
                lastNewLap = now
                row.lapStartedAt = now
            }
            row.laps = count >= 0 ? count : nil
        }
        if let diff = fields["14"] as? Int { row.leaderGap = Self.gap(diff) }
        if let gap = fields["15"] as? Int { row.interval = Self.gap(gap) }
        if row.position == 1 {
            row.leaderGap = nil
            row.interval = nil
        }
        Self.updateTimes(&row, fields: fields)
        drivers[id] = row
    }

    private static func updateTimes(_ row: inout LiveDriver, fields: [String: Any]) {
        if let time = fields["6"] as? Int { row.bestLap = time > 0 ? time : nil }
        if let time = fields["10"] as? Int { row.lastLap = time > 0 ? time : nil }
        if let time = fields["11"] as? Int { row.previousLap = time > 0 ? time : nil }
        if let time = fields["12"] as? Int { row.lapBeforePrevious = time > 0 ? time : nil }
        if let time = fields["32"] as? Int { row.averageLap = time > 0 ? time : nil }
        if let count = fields["27"] as? Int { row.pitCount = count > 0 ? count : nil }
        if let time = fields["28"] as? Int { row.pitTime = time > 0 ? time : nil }
    }

    mutating func applyLaps(_ data: Data) -> LiveRace? {
        let header = Data("BINLAPS:".utf8)
        guard heatID != nil || !drivers.isEmpty, data.starts(with: header) else { return nil }
        let laps = KartChronoArchive.decodeLaps(data.dropFirst(header.count))
        if let latest = laps.filter({ $0.countsForRace && $0.number != nil && $0.time != nil }).compactMap(\.recordedAt).max() {
            // Kart Chrono publishes yellow on completed laps, not as an active track flag.
            if latest > (lastPassingAt ?? .distantPast) {
                lastPassingAt = latest
                yellowLapAt = laps.contains { $0.recordedAt == latest && $0.countsForRace && $0.labels.contains("Жёлтый флаг") }
                    ? latest : nil
            }
        }
        return snapshot
    }

    private var snapshot: LiveRace {
        let starts = Set(startsByDriver.values)
        let start = starts.count == 1 && startsByDriver.count > 1 ? starts.first : nil
        return LiveRace(id: heatID, name: name, drivers: sortLiveDrivers(Array(drivers.values)),
                        flag: flag, lastNewLap: lastNewLap, progress: progress, startedAt: start,
                        lastPassingAt: lastPassingAt, yellowLapAt: yellowLapAt, lastSessionAt: lastSessionAt, ranking: ranking,
                        configuration: configuration)
    }

    private mutating func updateSessions(_ changes: [String: [String: [String: Any]]]) {
        for (driver, sessions) in changes {
            // The first session can carry the common start, and updates carry the last timed lap.
            if let first = sessions["0"], first["411"] as? Int == 0, first["403"] as? Int == -1,
               let start = liveTimestamp(first["405"] as? Int) {
                startsByDriver[driver] = start
            }
            for session in sessions.values where (session["412"] as? Int ?? 0) > 0 {
                if let end = liveTimestamp(session["413"] as? Int) { lastSessionAt = max(lastSessionAt ?? end, end) }
            }
        }
    }

    private var progress: LiveRace.Progress? {
        switch finishType {
        case "finishByLaps":
            if let totalLaps, let lapsToGo, lapsToGo <= totalLaps {
                return .remainingLaps(lapsToGo, total: totalLaps)
            }
        case "finishByTime":
            if let secondsToGo { return .remainingTime(seconds: secondsToGo) }
        default:
            break
        }
        return elapsedSeconds.map { .elapsed(seconds: $0) }
    }

    private static func gap(_ value: Int) -> LiveGap? {
        switch value {
        case 1...: .milliseconds(value)
        case -9999 ... -1: .laps(-value)
        case ...(-100_000): .sectors(-(value / 100_000))
        default: nil
        }
    }

    private static func kartNumber(_ value: Any) -> String? {
        if let number = value as? Int, number > 0 { return String(number) }
        if let number = value as? String, !number.isEmpty { return number }
        return nil
    }
}
