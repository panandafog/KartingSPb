import Foundation

struct LiveDriver: Identifiable, Hashable, Sendable {
    let id: String
    var position: Int?
    var name: String?
    var kart: String?
    var laps: Int?
    var lastLap: Int?
    var bestLap: Int?
    var leaderGap: LiveGap?
    var interval: LiveGap?
    var stint: LiveStint?
    var kartModel: String?
    var averageLap: Int?
    var previousLap: Int?
    var lapBeforePrevious: Int?
    var currentLapTime: Int?
    var sessionTime: Int?
    var pitCount: Int?
    var pitTime: Int?
    var lapStartedAt: Date?
    var activityBoxPersonID: String?
    // Unverified live field M. Never used for navigation or saved in observed races.
    var diagnosticWebMemberID: String?

    var estimatedLapDuration: TimeInterval? {
        let recent = [lastLap, previousLap, lapBeforePrevious].compactMap { $0 }.filter { $0 > 0 }
        let fallback = [averageLap, recent.first, bestLap].compactMap { $0 }.first { $0 > 0 }
        let typical = recent.count == 3 ? recent.sorted()[1] : fallback
        return typical.map { Double($0) / 1000 }
    }

    func profile(on track: RaceTrack) -> TimingProfileReference? {
        track == .drive ? nil : archiveReference(on: track)
    }

    fileprivate func archiveReference(on track: RaceTrack) -> TimingProfileReference? {
        guard track != .primo, let id = Int(id) else { return nil }
        return TimingProfileReference(track: track, kind: .driver, id: id)
    }

    func pilotDestination(
        on track: RaceTrack, origin: LiveTimingOrigin?, raceName: String = "", observedAt: Date? = nil, raceID: String? = nil
    ) -> LivePilotDestination? {
        switch origin {
        case .standard:
            return profile(on: track).map { .timingProfile(reference: $0, name: name) }
        case .activityBox:
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name != "-", name != "—" else { return nil }
            return .activityBoxPilot(ActivityBoxLivePilot(track: track, name: name, raceName: raceName, observedAt: observedAt,
                                                        driver: self, raceID: raceID))
        case nil:
            return nil
        }
    }
}

enum LivePilotDestination: Hashable, Sendable {
    case timingProfile(reference: TimingProfileReference, name: String?)
    case activityBoxPilot(ActivityBoxLivePilot)
}

struct ActivityBoxLivePilot: Hashable, Identifiable, Sendable {
    let track: RaceTrack
    let name: String
    let raceName: String
    let observedAt: Date?
    let driver: LiveDriver
    var raceID: String?

    var id: String { driver.id }
}

enum LiveGap: Hashable, Sendable {
    case milliseconds(Int)
    case laps(Int)
    case sectors(Int)

    var formatted: String {
        switch self {
        case .milliseconds(let value): "+\(liveLapTime(value))"
        case .laps(let value): String(localized: "+\(value) кр.")
        case .sectors(let value): String(localized: "+\(value) сект.")
        }
    }
}

struct LiveStint: Hashable, Sendable {
    var number: Int?
    var laps: Int?
    var averageLap: Int?
    var bestLap: Int?
}

struct LiveRace: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case waiting, snapshot, running, warmup, paused, stopped, finished
    }

    enum Progress: Equatable, Sendable {
        case elapsed(seconds: Int)
        case remainingTime(seconds: Int)
        case remainingLaps(Int, total: Int?)

        var formatted: String {
            switch self {
            case .elapsed(let seconds): String(localized: "Прошло \(clock(seconds))")
            case .remainingTime(let seconds): String(localized: "До финиша \(clock(seconds))")
            case .remainingLaps(let count, let total):
                if let total { String(localized: "Осталось кругов \(count) из \(total)") } else { String(localized: "Осталось кругов \(count)") }
            }
        }

        func clock(_ seconds: Int) -> String {
            let minutes = seconds / 60
            if minutes >= 60 { return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60) }
            return String(format: "%d:%02d", minutes, seconds % 60)
        }
    }

    enum Ranking: Equatable, Sendable {
        case position, bestLap

        var title: String { self == .position ? String(localized: "Зачёт по позиции") : String(localized: "Зачёт по лучшему кругу") }
    }

    struct TimingUpdate {
        let date: Date
        let label: String
    }

    var id: String?
    let name: String
    let drivers: [LiveDriver]
    var flag: Phase?
    var lastNewLap: Date?
    var progress: Progress?
    var progressObservedAt: Date?
    var startedAt: Date?
    var startReceivedAt: Date?
    private(set) var localStart: Date?

    // Some feeds send only a title, or a zero timestamp followed by the title.
    private var stableID: String? {
        guard let id, !id.isEmpty, id != "0", id != "0:" + name else { return nil }
        return id
    }

    var sessionKey: String {
        if let stableID { return stableID }
        let start = localStart ?? startedAt ?? startReceivedAt
        return "local:" + name + ":" + (start.map { String($0.timeIntervalSince1970) } ?? "unknown")
    }

    mutating func identifySession(after previous: LiveRace?, at received: Date) {
        guard stableID == nil else { return }
        localStart = startedAt ?? startReceivedAt ?? received
        guard let previous, previous.stableID == nil, previous.name == name else { return }
        if let start = startedAt, let old = previous.startedAt, start != old { return }
        let restarted = (previous.flag == .finished || previous.flag == .waiting)
            && flag != .finished && flag != .waiting
        let reset = (previous.drivers.compactMap(\.laps).max() ?? 0) >= 2
            && (drivers.compactMap(\.laps).max() ?? Int.max) <= 1
        if restarted || reset {
            localStart = received
        } else {
            localStart = previous.localStart ?? localStart
        }
    }

    var rankingSlot: Date?
    var lastPassingAt: Date?
    var yellowLapAt: Date?
    var lastSessionAt: Date?
    var ranking: Ranking?
    var configuration: String?
    var pitlaneKarts: [Int] = []

    var latestTiming: TimingUpdate? {
        if let lastPassingAt, lastSessionAt.map({ lastPassingAt >= $0 }) ?? true {
            return TimingUpdate(date: lastPassingAt, label: "Последняя отсечка")
        }
        if let lastSessionAt { return TimingUpdate(date: lastSessionAt, label: "Последняя запись сессии") }
        return lastNewLap.map { TimingUpdate(date: $0, label: "Круг получен") }
    }

    func phase(at now: Date) -> Phase {
        if let flag { return flag }
        if let age = latestTiming.map({ now.timeIntervalSince($0.date) }), (-5..<180).contains(age) { return .running }
        return drivers.isEmpty ? .waiting : .snapshot
    }

    func supportsLapProgress(at now: Date) -> Bool {
        let phase = phase(at: now)
        return phase == .running || (phase == .snapshot && latestTiming == nil && drivers.contains { $0.currentLapTime != nil })
    }

    func progress(at date: Date) -> Progress? {
        guard let progress, let progressObservedAt else { return progress }
        let offset = Int(max(0, date.timeIntervalSince(progressObservedAt)))
        return switch progress {
        case .elapsed(let seconds): .elapsed(seconds: seconds + offset)
        case .remainingTime(let seconds): .remainingTime(seconds: max(0, seconds - offset))
        case .remainingLaps: progress
        }
    }
}

enum LiveTimingEvent: Sendable {
    case connected(LiveTimingOrigin)
    case update(receivedAt: Date, race: LiveRace?)
    case diagnostic(String)
}

struct PrimoLiveDriverReference: Hashable, Sendable {
    let raceID: String
    let driverID: String

    init?(raceID: String?, driverID: String) {
        let digits = driverID.hasPrefix("r") ? String(driverID.dropFirst()) : driverID
        guard let raceID, digits.wholeMatch(of: /[0-9]{1,12}/) != nil else { return nil }
        self.raceID = raceID
        self.driverID = digits
    }
}

struct PrimoLiveDriverDetails: Sendable {
    struct PitStop: Identifiable, Sendable {
        let id: Int
        let lap: Int?
        let duration: Int
    }

    let laps: [LapResult]
    let pits: [PitStop]
    let memberID: String?
    let infoAvailable: Bool
}

protocol PrimoLiveDetailsSource: Sendable {
    func details(for reference: PrimoLiveDriverReference, lapLimit: Int) async throws -> PrimoLiveDriverDetails
}

enum LiveTimingOrigin: Sendable {
    case standard, activityBox
}

protocol LiveTimingSource: Sendable {
    func listen(
        to track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws
}

func liveLapTime(_ milliseconds: Int) -> String {
    let seconds = milliseconds / 1000
    let remainder = milliseconds % 1000
    if seconds < 60 { return String(format: "%d.%03d", seconds, remainder) }
    return String(format: "%d:%02d.%03d", seconds / 60, seconds % 60, remainder)
}

func liveTimestamp(_ milliseconds: Int?) -> Date? {
    guard let milliseconds, milliseconds > 0 else { return nil }
    return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
}

func sortLiveDrivers(_ drivers: [LiveDriver], mostLapsFirst: Bool = false) -> [LiveDriver] {
    drivers.sorted { first, second in
        let firstLaps = first.laps ?? 0
        let secondLaps = second.laps ?? 0
        if mostLapsFirst && firstLaps != secondLaps { return firstLaps > secondLaps }
        let firstPosition = first.position ?? Int.max
        let secondPosition = second.position ?? Int.max
        if firstPosition != secondPosition { return firstPosition < secondPosition }
        return first.id < second.id
    }
}

/// Correlate two independent feeds without treating either provider's row ID as the other's.
struct LiveBoardLinks {
    private struct Key: Hashable {
        let name: String
        let kart: String
        let lap: Int

        init?(_ row: LiveDriver) {
            guard let name = row.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !["", "-", "—", "без имени"].contains(name),
                  let kart = ActivityBoxKartRecord.kartNumber(row.kart), let lap = row.bestLap, lap > 0 else { return nil }
            self.name = name
            self.kart = kart
            self.lap = lap
        }
    }

    private struct Match {
        let key: Key
        let pilot: Pilot
    }

    private var raceID: String?
    private var matches: [String: Match] = [:]
    private(set) var heatID: String?
    var count: Int { matches.count }

    func pilot(for row: LiveDriver, in race: String?) -> Pilot? {
        guard raceID == race, let match = matches[row.id], let key = Key(row),
              match.key.name == key.name, match.key.kart == key.kart else { return nil }
        return match.pilot
    }

    mutating func update(primary: LiveRace, secondary: LiveRace, track: RaceTrack) {
        guard let race = primary.id, let heat = secondary.id, (Int(heat) ?? 0) > 0, track != .primo,
              !primary.drivers.isEmpty else { self = Self(); return }
        if raceID != race || heatID != heat { self = Self() }
        let board = Dictionary(grouping: secondary.drivers, by: Key.init)
        let roster = Dictionary(grouping: primary.drivers, by: Key.init)
        var verified: [String: Match] = [:]
        for row in primary.drivers {
            guard let key = Key(row), roster[key]?.count == 1, let candidates = board[key], candidates.count == 1,
                  let driver = candidates.first, let reference = driver.archiveReference(on: track) else { continue }
            verified[row.id] = Match(key: key, pilot: Pilot(reference: reference, name: driver.name))
        }
        // The archive can still show the preceding heat when the club starts a new one.
        if heatID == nil {
            let required = min(2, primary.drivers.count)
            guard Set(verified.values.map(\.pilot.reference)).count >= required,
                  Set(verified.values.map(\.key.kart)).count >= required,
                  primary.drivers.count > 1 || secondary.drivers.count == 1 else { return }
            raceID = race
            heatID = heat
        }
        // Keep a confirmed link while one feed is a lap ahead of the other.
        for row in primary.drivers where verified[row.id] == nil {
            guard let existing = matches[row.id], let key = Key(row), roster[key]?.count == 1, board[key] == nil,
                  pilot(for: row, in: race) != nil,
                  secondary.drivers.contains(where: {
                      $0.archiveReference(on: track) == existing.pilot.reference && Key($0)?.name == key.name && Key($0)?.kart == key.kart
                  }) else { continue }
            verified[row.id] = existing
        }
        matches = verified
        if matches.isEmpty { self = Self() }
    }
}
