import KartingCore
import Foundation

struct EngineerSettings: Codable, Equatable {
    static let key = "raceEngineer.v1"
    var enabled = false
    var headphonesOnly = true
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

struct RaceAnnouncements {
    private var previous: PersonalRace?
    private var radio = RaceRadio()

    mutating func next(_ entry: PersonalRace?, settings: EngineerSettings) -> String? {
        guard settings.enabled, let entry else {
            self = Self()
            return nil
        }
        if let previous, !entry.sameEntry(as: previous) || LiveHeat(previous.race) != LiveHeat(entry.race) {
            radio = RaceRadio()
        }
        previous = entry
        var remaining: Int?
        if case .remainingLaps(let count, _) = entry.race.progress { remaining = count }
        guard let cue = radio.next(driver: entry.driver, phase: entry.race.phase(at: entry.received),
                                   remaining: remaining, at: entry.received, frequency: settings.frequency,
                                   records: settings.records, warnings: settings.remaining) else { return nil }
        let speech = EngineerPhrases(settings: settings)
        if cue.finish { return settings.finish ? speech.finish(entry.driver) : nil }
        return speech.lap(entry.driver, previous: cue.previous, record: cue.record, remaining: cue.remaining)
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
