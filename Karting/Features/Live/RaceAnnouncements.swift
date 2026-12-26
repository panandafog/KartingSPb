import KartingCore
import Foundation

struct EngineerSettings: Codable, Equatable {
    static let key = "raceEngineer.v1"
    // A missing preference keeps announcements available for existing installations.
    private var enabledPreference: Bool?
    var enabled: Bool {
        get { enabledPreference ?? true }
        set { enabledPreference = newValue }
    }
    private var automaticStartPreference: Bool?
    var automaticStart: Bool {
        get { automaticStartPreference ?? true }
        set { automaticStartPreference = newValue }
    }
    var headphonesOnly = true
    var requiresHeadphones: Bool { automaticStart && headphonesOnly }
    var language = Bundle.main.preferredLocalizations.first == "ru" ? "ru" : "en"
    var voiceID = ""
    var rate = 0.50
    var frequency = 1
    var position = true
    var lapTime = true
    var delta = false
    var records = false
    var remaining = true
    var finish = true

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
}

// A partial frame can omit these fields. Keep confirmed values for the same run.
private struct EngineerContinuity {
    let person: String?
    let start: Date?
    let laps: Int?

    init(_ sample: PersonalRace, previous: Self? = nil) {
        person = sample.driver.activityBoxPersonID ?? previous?.person
        start = sample.race.startedAt ?? previous?.start
        laps = sample.driver.laps ?? previous?.laps
    }

    func accepts(_ sample: PersonalRace) -> Bool {
        if let person, let id = sample.driver.activityBoxPersonID, person != id { return false }
        if let start, let date = sample.race.startedAt, start != date { return false }
        if let laps, let count = sample.driver.laps, count < laps { return false }
        return true
    }
}

struct RaceAnnouncements {
    static let reconnectGrace: TimeInterval = 120
    private(set) var entry: PersonalRace?
    private var radio = RaceRadio()
    private var continuity: EngineerContinuity?

    mutating func start(_ race: PersonalRace, settings: EngineerSettings) {
        self = Self()
        guard race.canStartEngineer else { return }
        entry = race
        // Establish a baseline without announcing a lap completed before activation.
        _ = next(race, settings: settings)
    }

    mutating func next(_ sample: PersonalRace?, settings: EngineerSettings, now: Date = .now) -> String? {
        guard let previous = entry else { return nil }
        guard let sample else {
            if now.timeIntervalSince(previous.received) >= Self.reconnectGrace { self = Self() }
            return nil
        }
        let age = sample.received.timeIntervalSince(previous.received)
        guard age >= 0 else { return nil }
        let phase = sample.race.phase(at: sample.received)
        guard age < Self.reconnectGrace, phase != .waiting, phase != .stopped,
              sample.continuesEngineer(for: previous, continuity: continuity) else {
            self = Self()
            return nil
        }
        continuity = EngineerContinuity(sample, previous: continuity)
        entry = phase == .finished ? nil : sample
        let speech = EngineerPhrases(settings: settings)
        // Lap comparisons expire before the reconnect grace period does.
        if phase == .finished { return settings.finish ? speech.finish(sample.driver) : nil }
        var remaining: Int?
        if case .remainingLaps(let count, _) = sample.race.progress { remaining = count }
        guard let cue = radio.next(driver: sample.driver, phase: phase,
                                   remaining: remaining, at: sample.received, frequency: settings.frequency,
                                   records: settings.records, warnings: settings.remaining) else { return nil }
        return speech.lap(sample.driver, previous: cue.previous, record: cue.record, remaining: cue.remaining)
    }
}

extension PersonalRace {
    func selectedUpdate(scope: LiveTimingModel.Scope, race: LiveRace, origin: LiveTimingOrigin, received: Date) -> Self? {
        guard scope == self.scope, let row = target.resolve(race, origin: origin),
              row.id == driver.id, row.kart == driver.kart else { return nil }
        let next = Self(scope: scope, driver: row, race: race, origin: origin, received: received)
        guard next.continuesEngineer(for: self), self.race.flag != .finished || race.flag == .finished else { return nil }
        return next
    }

    var canStartEngineer: Bool {
        switch race.phase(at: received) {
        case .running, .warmup, .snapshot: true
        case .waiting, .stopped, .finished, .paused: false
        }
    }

    func continuesEngineer(for previous: Self) -> Bool {
        continuesEngineer(for: previous, continuity: nil)
    }

    fileprivate func continuesEngineer(for previous: Self, continuity: EngineerContinuity?) -> Bool {
        sameEntry(as: previous) && LiveHeat(race) == LiveHeat(previous.race)
            && (continuity ?? EngineerContinuity(previous)).accepts(self)
    }
}

struct EngineerPhrases {
    let settings: EngineerSettings

    var waiting: String { phrase("Жду ваш заезд") }
    var listening: String { phrase("Жду появления на табло") }
    var disconnected: String { phrase("Нет связи с табло") }
    var introduction: String { phrase("Гоночный инженер на связи") }

    // Keep multi-word cues together. Whole seconds beyond the cache can be read digit by digit.
    var essentialVocabulary: [String] {
        [introduction] + ["Позиция", "точка"].map(phrase) + (0...9).map(String.init)
            + ["Финиш", "Лучший круг", "Личный рекорд заезда", "Быстрее на", "Медленнее на",
               "Последний круг", "Осталось два круга"].map(phrase)
    }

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

    func lap(_ row: LiveDriver, previous: Int?, record: Bool, remaining: Int?) -> String? {
        var parts = [position(row)].compactMap { $0 }
        if record { parts.append(phrase("Личный рекорд заезда")) }
        if let last = row.lastLap, last > 0 {
            if settings.lapTime { parts.append(time(last)) }
            if settings.delta, let previous, previous > 0, abs(last - previous) >= 5 {
                let change = last < previous ? phrase("Быстрее на") : phrase("Медленнее на")
                parts.append(change + " " + time(abs(last - previous)))
            }
        }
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
