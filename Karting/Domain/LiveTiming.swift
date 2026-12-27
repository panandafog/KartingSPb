import KartingCore
import Foundation

extension LiveDriver {
    func profile(on track: RaceTrack) -> TimingProfileReference? {
        track == .drive ? nil : archiveReference(on: track)
    }

    func pilotDestination(
        on track: RaceTrack, origin: LiveTimingOrigin?, raceName: String = "", observedAt: Date? = nil, sessionKey: String? = nil
    ) -> LivePilotDestination? {
        switch origin {
        case .standard:
            return profile(on: track).map { .timingProfile(reference: $0, name: name) }
        case .activityBox:
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name != "-", name != "—" else { return nil }
            return .activityBoxPilot(ActivityBoxLivePilot(track: track, name: name, raceName: raceName, observedAt: observedAt,
                                                        driver: self, sessionKey: sessionKey))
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
    var sessionKey: String?

    var id: String { driver.id }

    func belongs(to race: LiveRace?, on track: RaceTrack) -> Bool {
        guard let race else { return false }
        return self.track == track && sessionKey == race.sessionKey
    }

    struct FavoriteKey: Hashable {
        let track: RaceTrack
        let sessionKey: String?
        let driverID: String
        let name: String
    }

    var favoriteKey: FavoriteKey {
        .init(track: track, sessionKey: sessionKey, driverID: driver.id, name: name)
    }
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

protocol PrimoLiveDetailsSource: Sendable {
    func details(for reference: PrimoLiveDriverReference, lapLimit: Int) async throws -> PrimoLiveDriverDetails
}

protocol LiveTimingSource: Sendable {
    func listen(
        to track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws
}
