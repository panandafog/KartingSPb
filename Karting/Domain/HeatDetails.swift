import Foundation

struct HeatDetails: Sendable {
    var sourceURL: URL?
    var title: String?
    var startedAt: Date?
    var metadata: [ResultFact] = []
    var highlights: [ResultFact] = []
    var lapDataUnavailable = false
    var drivers: [DriverResult] = []
    var pits: [PitVisitResult] = []
    var kartChanges: [KartChangeResult] = []

    var fastestDriver: DriverResult? {
        drivers.filter { ArchiveTime.milliseconds($0.bestLap) != nil }.min {
            (ArchiveTime.milliseconds($0.bestLap) ?? Int.max) < (ArchiveTime.milliseconds($1.bestLap) ?? Int.max)
        }
    }
}

struct DriverResult: Identifiable, Sendable {
    let id: Int
    let position: String?
    let name: String
    let kart: String?
    let laps: Int?
    let bestLap: String?
    var bestLapNumber: Int?
    var bestLapKart: String?
    var leaderGap: String?
    var crew: String?
    var nickname: String?
    var profile: TimingProfileReference?
    var activityBoxPersonID: String?
    var kartProfile: TimingProfileReference?
    var facts: [ResultFact] = []
    var stints: [StintResult] = []
    var lapResults: [LapResult] = []

    var kartForBestLap: String? { bestLapKart ?? kart }
}

struct ResultFact: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let value: String
    var comparison: String?

    var localizedLabel: String { label.localizedResultText }

    var localizedValue: String {
        switch label {
        case "Направление", "Погода", "Зачёт": value.localizedResultText
        default: value
        }
    }
}

struct StintResult: Identifiable, Sendable {
    var id: Int { number }
    let number: Int
    var facts: [ResultFact] = []
}

struct LapResult: Identifiable, Sendable {
    let id: Int
    let number: Int?
    let time: Int?
    var position: String?
    var raceLap: Int?
    var gap: String?
    var interval: String?
    var stint: Int?
    var sectors: [Int?] = []
    var recordedAt: Date?
    var labels: [String] = []
    var isPaceLap = true
    var countsForRace = true

    var localizedLabels: [String] { labels.map(\.localizedResultText) }
}

extension String {
    // Archive facts and lap flags keep their original keys for matching and comparisons.
    var localizedResultText: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }

    var localizedDriverName: String { self == "Без имени" ? String(localized: "Без имени") : self }
}

struct PitVisitResult: Identifiable, Sendable {
    let id: Int
    let lap: Int
    let time: String?
    let driverID: Int?
    let driver: String?
    let change: String?
    let pitlane: String?
}

struct KartChangeResult: Identifiable, Codable, Sendable {
    let id: Int
    let driver: String?
    let previousKart: String
    let nextKart: String
    let lap: Int
    let receivedAt: Date
}
