import KartingCore
import Foundation

extension LiveDriver {
    func profile(on track: RaceTrack) -> TimingProfileReference? {
        track == .drive ? nil : archiveReference(on: track)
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

extension LiveGap {
    var formatted: String {
        switch self {
        case .milliseconds(let value): "+\(liveLapTime(value))"
        case .laps(let value): String(localized: "+\(value) кр.")
        case .sectors(let value): String(localized: "+\(value) сект.")
        }
    }
}

extension LiveRace.Progress {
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

extension LiveRace.Ranking {
    var title: String { self == .position ? String(localized: "Зачёт по позиции") : String(localized: "Зачёт по лучшему кругу") }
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
