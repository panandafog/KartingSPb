import Foundation

struct EngineerSettings: Codable, Equatable {
    static let key = "raceEngineer.v1"
    var enabled = false
    var headphonesOnly = true
    var trustedBluetoothID: String?
    var language = Bundle.main.preferredLocalizations.first == "ru" ? "ru" : "en"
    var voiceID = ""
    var rate = 0.50
    var frequency = 1
    var position = true
    var lapTime = true
    var delta = true
    var records = true
    var remaining = true
    var finish = true

    enum Call: String, Codable { case ahead, behind, positionChange, bestDelta, yellow }
    private var selectedCalls: Set<Call>?
    var calls: Set<Call> {
        get { selectedCalls ?? [.yellow] }
        set { selectedCalls = newValue }
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
}

struct RaceAnnouncements {
    private var previous: PersonalRace?
    private var interruptedAt: Date?
    private var lastPosition: Int?
    private var crossings = 0
    private var finished = false
    private var warnedLaps: Set<Int> = []

    mutating func next(_ entry: PersonalRace?, settings: EngineerSettings, now: Date = .now) -> String? {
        guard settings.enabled else {
            self = Self()
            return nil
        }
        guard let entry else {
            if interruptedAt == nil { interruptedAt = now }
            return nil
        }
        let timedOut = interruptedAt.map { now.timeIntervalSince($0) >= 20 } ?? false
        interruptedAt = nil
        let prior = previous
        previous = entry
        let phase = entry.race.phase(at: entry.received)
        guard let prior, entry.sameEntry(as: prior),
              !timedOut, (0..<90).contains(entry.received.timeIntervalSince(prior.received)) else {
            crossings = 0
            lastPosition = entry.driver.position
            finished = phase == .finished
            warnedLaps = []
            return nil
        }
        let row = entry.driver
        let speech = EngineerPhrases(settings: settings)
        if finished { return nil }
        if phase == .finished {
            finished = true
            return settings.finish ? speech.finish(row) : nil
        }
        guard entry.canFinishLap else { return nil }
        let caution = settings.calls.contains(.yellow) && entry.race.yellowLapAt.map {
            prior.race.yellowLapAt == nil && $0 > (prior.race.lastPassingAt ?? .distantPast)
                && (-3...15).contains(now.timeIntervalSince($0))
        } == true ? speech.yellow : nil
        let consecutive: Bool
        if let old = prior.driver.laps, let new = row.laps {
            guard new > old else { return caution }
            consecutive = new - old == 1
        } else {
            guard let old = prior.driver.lapStartedAt, let new = row.lapStartedAt, new > old else { return caution }
            consecutive = false
        }
        crossings += 1
        let regular = crossings >= max(1, settings.frequency)
        if regular { crossings = 0 }
        let record = settings.records && row.lastLap.map { lap in
            lap > 0 && prior.driver.bestLap.map { lap < $0 } == true && (row.bestLap ?? lap) >= lap
        } == true
        var left: Int?
        if settings.remaining, case .remainingLaps(let count, _) = entry.race.progress,
           (1...2).contains(count), warnedLaps.insert(count).inserted {
            left = count
        }
        guard regular || record || left != nil else { return caution }
        let gaps = entry.race.intervals(for: row)
        let lap = speech.lap(row, previous: row.previousLap ?? (consecutive ? prior.driver.lastLap : nil),
                             record: record, remaining: left, oldPosition: lastPosition, ahead: gaps.ahead, behind: gaps.behind)
        lastPosition = row.position
        guard let caution else { return lap }
        return lap.map { caution + " " + $0 } ?? caution
    }
}

struct EngineerPhrases {
    let settings: EngineerSettings

    private func phrase(_ key: String) -> String {
        if settings.language == "ru" { return key }
        let bundle = Bundle.main.path(forResource: settings.language, ofType: "lproj").flatMap(Bundle.init(path:))
        return (bundle ?? .main).localizedString(forKey: key, value: nil, table: nil)
    }

    // Speak hundredths as separate digits so a leading zero is never lost.
    private func time(_ milliseconds: Int) -> String {
        let hundredths = Int((Double(milliseconds) / 10).rounded())
        return "\(hundredths / 100) \(phrase("точка")) \(hundredths / 10 % 10) \(hundredths % 10)"
    }

    private func position(_ row: LiveDriver) -> String? {
        guard settings.position, let place = row.position, place > 0 else { return nil }
        return phrase("Позиция") + " \(place)"
    }

    var yellow: String { phrase("На круге был жёлтый флаг.") }

    func lap(_ row: LiveDriver, previous: Int?, record: Bool, remaining: Int?,
             oldPosition: Int? = nil, ahead: Int? = nil, behind: Int? = nil) -> String? {
        var parts = [position(row)].compactMap { $0 }
        if settings.calls.contains(.positionChange), let oldPosition, oldPosition > 0,
           let place = row.position, place > 0, oldPosition != place {
            parts.append((place < oldPosition ? phrase("Плюс") : phrase("Минус")) + " " + String(abs(place - oldPosition)))
        }
        if record { parts.append(phrase("Личный рекорд заезда")) }
        if let last = row.lastLap, last > 0 {
            if settings.lapTime { parts.append(time(last)) }
            if settings.delta, let previous, previous > 0, abs(last - previous) >= 5 {
                let change = last < previous ? phrase("Быстрее на") : phrase("Медленнее на")
                parts.append(change + " " + time(abs(last - previous)))
            }
            if settings.calls.contains(.bestDelta), let best = row.bestLap, best > 0, last - best >= 5 {
                parts.append(phrase("От лучшего") + " " + time(last - best))
            }
        }
        if settings.calls.contains(.ahead), let ahead { parts.append(phrase("До пилота впереди") + " " + time(ahead)) }
        if settings.calls.contains(.behind), let behind { parts.append(phrase("Отрыв от следующего") + " " + time(behind)) }
        if let remaining {
            parts.append(remaining == 1 ? phrase("Последний круг") : phrase("Осталось два круга"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }

    func finish(_ row: LiveDriver) -> String {
        var parts = [phrase("Финиш")]
        if let position = position(row) { parts.append(position) }
        if settings.lapTime, let best = row.bestLap, best > 0 {
            parts.append(phrase("Лучший круг") + " " + time(best))
        }
        return parts.joined(separator: ". ") + "."
    }
}

extension LiveRace {
    func intervals(for row: LiveDriver) -> (ahead: Int?, behind: Int?) {
        guard ranking != .bestLap, let position = row.position, position > 0, position <= drivers.count else { return (nil, nil) }
        let positions = Dictionary(grouping: drivers, by: \.position)
        guard positions[position]?.count == 1, positions[position]?.first?.id == row.id else { return (nil, nil) }
        func interval(to place: Int) -> Int? {
            guard place > 1, let back = positions[place], back.count == 1, let front = positions[place - 1], front.count == 1 else {
                return nil
            }
            if let gap = back[0].interval {
                guard case .milliseconds(let ms) = gap, ms > 0 else { return nil }
                return ms
            }
            guard let laps = back[0].laps, laps == front[0].laps, laps > 0,
                  case .milliseconds(let behind) = back[0].leaderGap, behind > 0 else { return nil }
            if place == 2 { return behind }
            guard case .milliseconds(let ahead) = front[0].leaderGap, ahead >= 0, behind > ahead else { return nil }
            return behind - ahead
        }
        return (interval(to: position), interval(to: position + 1))
    }
}
