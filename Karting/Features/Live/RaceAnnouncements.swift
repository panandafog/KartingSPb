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
    // Older saved settings predate configurable time announcements.
    private var timeFormatPreference: EngineerTimeFormat?
    var timeFormat: EngineerTimeFormat {
        get { timeFormatPreference ?? .init() }
        set { timeFormatPreference = newValue }
    }
    var position = true
    var lapTime = true
    var delta = false
    var records = false
    var remaining = true
    var finish = true
    // Missing in preferences saved by earlier releases. Keep the existing announcement mix.
    enum Call: String, Codable { case ahead, behind, positionChange, bestDelta, yellow }
    private var selectedCalls: Set<Call>?
    var calls: Set<Call> {
        get { selectedCalls ?? [] }
        set { selectedCalls = newValue }
    }
    var trustedBluetoothID: String?

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }
}

struct EngineerTimeFormat: Codable, Equatable {
    // Raw values are milliseconds per spoken unit.
    enum Precision: Int, Codable, CaseIterable {
        case seconds = 1_000, tenths = 100, hundredths = 10, thousandths = 1
    }
    enum Rounding: String, Codable, CaseIterable { case nearest, down, up }

    var precision: Precision = .hundredths
    var rounding: Rounding = .nearest

    // Round the positive duration once. A gap that becomes zero should not
    // produce an announcement such as "faster by zero".
    func text(_ milliseconds: Int, point: String = ".", digitSeparator: String = "") -> String? {
        guard milliseconds > 0 else { return nil }
        let step = precision.rawValue
        let (whole, remainder) = milliseconds.quotientAndRemainder(dividingBy: step)
        let increment: Bool = switch rounding {
        case .nearest: remainder * 2 >= step
        case .down: false
        case .up: remainder > 0
        }
        let units = whole + (increment ? 1 : 0)
        guard units > 0 else { return nil }
        if precision == .seconds { return String(units) }

        let scale = 1_000 / step
        let (seconds, fraction) = units.quotientAndRemainder(dividingBy: scale)
        // Prefixing with the scale preserves all leading zeroes, e.g. 104 → 04.
        let digits = String(scale + fraction).dropFirst().map(String.init)
        return String(seconds) + point + digits.joined(separator: digitSeparator)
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
    private var lastPosition: Int?
    private var lastPassing: Date?

    mutating func start(_ race: PersonalRace, settings: EngineerSettings) {
        self = Self()
        guard race.canStartEngineer else { return }
        entry = race
        lastPosition = race.driver.position
        lastPassing = race.race.lastPassingAt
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
        let reset = age >= 90 || !sample.canStartEngineer || !previous.canStartEngineer
        if reset { lastPosition = sample.driver.position }
        var caution: String?
        if let passing = sample.race.lastPassingAt, passing > (lastPassing ?? .distantPast) {
            lastPassing = passing
            if !reset, settings.calls.contains(.yellow), sample.race.yellowLapAt == passing,
               previous.race.yellowLapAt == nil, (-3...15).contains(now.timeIntervalSince(passing)) {
                caution = speech.yellow + "."
            }
        }
        var remaining: Int?
        if case .remainingLaps(let count, _) = sample.race.progress { remaining = count }
        guard let cue = radio.next(driver: sample.driver, phase: phase,
                                   remaining: remaining, at: sample.received, frequency: settings.frequency,
                                   records: settings.records, warnings: settings.remaining) else { return caution }
        let gaps = sample.race.intervals(for: sample.driver)
        let lap = speech.lap(sample.driver, previous: cue.previous, record: cue.record, remaining: cue.remaining,
                             oldPosition: lastPosition, ahead: gaps.ahead, behind: gaps.behind)
        lastPosition = sample.driver.position
        if let caution, let lap { return caution + " " + lap }
        return caution ?? lap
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
    var yellow: String { phrase("На круге был жёлтый флаг") }

    // Keep multi-word cues together. Whole seconds beyond the cache can be read digit by digit.
    var essentialVocabulary: [String] {
        var words = [introduction] + ["Позиция", "точка"].map(phrase) + (0...9).map(String.init)
            + ["Финиш", "Лучший круг", "Личный рекорд заезда", "Быстрее на", "Медленнее на",
               "Последний круг", "Осталось два круга"].map(phrase)
        if settings.calls.contains(.positionChange) { words += ["Плюс", "Минус"].map(phrase) }
        if settings.calls.contains(.ahead) { words.append(phrase("До пилота впереди")) }
        if settings.calls.contains(.behind) { words.append(phrase("Отрыв от следующего")) }
        if settings.calls.contains(.bestDelta) { words.append(phrase("От лучшего")) }
        if settings.calls.contains(.yellow) { words.append(yellow) }
        return words
    }

    private func phrase(_ key: String) -> String {
        if settings.language == "ru" { return key }
        let bundle = Bundle.main.path(forResource: settings.language, ofType: "lproj").flatMap(Bundle.init(path:))
        return (bundle ?? .main).localizedString(forKey: key, value: nil, table: nil)
    }

    private func time(_ milliseconds: Int) -> String? {
        settings.timeFormat.text(milliseconds, point: " \(phrase("точка")) ", digitSeparator: " ")
    }

    private func position(_ row: LiveDriver) -> String? {
        guard settings.position, let place = row.position, place > 0 else { return nil }
        return phrase("Позиция") + " \(place)"
    }

    func lap(_ row: LiveDriver, previous: Int?, record: Bool, remaining: Int?,
             oldPosition: Int? = nil, ahead: Int? = nil, behind: Int? = nil) -> String? {
        var parts = [position(row)].compactMap { $0 }
        if settings.calls.contains(.positionChange), let oldPosition, oldPosition > 0,
           let place = row.position, place > 0, oldPosition != place {
            let change = place < oldPosition ? phrase("Плюс") : phrase("Минус")
            parts.append(change + " " + String(abs(place - oldPosition)))
        }
        if record { parts.append(phrase("Личный рекорд заезда")) }
        if let last = row.lastLap, last > 0 {
            if settings.lapTime, let value = time(last) { parts.append(value) }
            if settings.delta, let previous, previous > 0, let difference = time(abs(last - previous)) {
                let change = last < previous ? phrase("Быстрее на") : phrase("Медленнее на")
                parts.append(change + " " + difference)
            }
            if settings.calls.contains(.bestDelta), let best = row.bestLap, best > 0, let difference = time(last - best) {
                parts.append(phrase("От лучшего") + " " + difference)
            }
        }
        if settings.calls.contains(.ahead), let ahead, let gap = time(ahead) { parts.append(phrase("До пилота впереди") + " " + gap) }
        if settings.calls.contains(.behind), let behind, let gap = time(behind) { parts.append(phrase("Отрыв от следующего") + " " + gap) }
        if let remaining {
            parts.append(remaining == 1 ? phrase("Последний круг") : phrase("Осталось два круга"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }

    func finish(_ row: LiveDriver) -> String {
        var parts = [phrase("Финиш")]
        if let position = position(row) { parts.append(position) }
        if settings.lapTime, let best = row.bestLap, let value = time(best) {
            parts.append(phrase("Лучший круг") + " " + value)
        }
        return parts.joined(separator: ". ") + "."
    }
}
