import KartingCore
import ActivityKit
import Foundation

struct PersonalRace: Identifiable {
    static let bannerSetting = "showsPersonalRaceBanner"

    var id: RaceTrack { scope.track }
    let scope: LiveTimingModel.Scope
    let driver: LiveDriver
    let race: LiveRace
    let origin: LiveTimingOrigin
    let received: Date
    var lapInterval: ClosedRange<Date>?

    struct BannerID: Equatable {
        let track: RaceTrack
        let race: String
        let start: Date?
    }

    var bannerID: BannerID {
        BannerID(track: id, race: race.id ?? race.name, start: race.id == nil ? race.startedAt : nil)
    }

    func shouldShowBanner(visibleTrack: RaceTrack?, dismissed: BannerID?) -> Bool {
        visibleTrack != id && dismissed != bannerID && race.flag != .finished
    }

    var target: DriverDisplayTarget { DriverDisplayTarget(driver: driver, race: race, origin: origin) }

    var attributes: RaceActivityAttributes {
        .init(club: scope.track.clubName, track: scope.track.rawValue, race: race.id ?? race.name)
    }

    var state: RaceActivityAttributes.ContentState {
        var remaining: Int?
        if case .remainingLaps(let count, _) = race.progress, count >= 0 { remaining = count }
        return .init(kart: driver.kart?.isEmpty == false ? driver.kart : nil,
                     position: driver.position.flatMap { $0 > 0 ? $0 : nil },
                     best: driver.bestLap.flatMap { $0 > 0 ? liveLapTime($0) : nil },
                     remaining: remaining, laps: driver.laps, finished: race.flag == .finished,
                     lapInterval: race.supportsLapProgress(at: received) ? lapInterval : nil, updatedAt: received)
    }

    var canFinishLap: Bool {
        guard driver.laps != nil || driver.lapStartedAt != nil else { return false }
        switch race.phase(at: received) {
        case .running, .warmup, .snapshot: return true
        case .finished, .stopped, .paused, .waiting: return false
        }
    }

    func sameEntry(as previous: Self) -> Bool {
        scope == previous.scope && origin == previous.origin && attributes.matches(previous.attributes)
            && driver.id == previous.driver.id && driver.kart == previous.driver.kart
    }

    func completedLap(since previous: Self) -> Bool {
        if !canFinishLap { return true }
        if let before = previous.driver.laps, let now = driver.laps { return now != before }
        if let before = previous.driver.lapStartedAt, let now = driver.lapStartedAt { return now > before }
        return false
    }

    typealias Identity = PersonalTiming.Identity

    static func match(in race: LiveRace, track: RaceTrack, origin: LiveTimingOrigin, links: LiveBoardLinks,
                      identity: Identity) -> LiveDriver? {
        PersonalTiming.match(in: race, track: track, origin: origin, links: links, identity: identity)
    }
}

/// Only the Live Activity follows a manually chosen driver. Personal banners,
/// and profile shortcuts still require an identity match.
struct RaceActivitySnapshot {
    let attributes: RaceActivityAttributes
    let state: RaceActivityAttributes.ContentState

    init(_ race: PersonalRace, showName: Bool = false) {
        attributes = race.attributes
        var content = race.state
        content.heat = attributes.race
        if showName {
            let name = race.driver.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            content.driverName = name.isEmpty ? String(localized: "Без имени") : String(name.prefix(64))
        }
        state = content
    }

    init(waitingAt track: RaceTrack) {
        attributes = .init(club: track.clubName, track: track.rawValue, race: "waiting")
        state = .init(kart: nil, position: nil, best: nil, remaining: nil, laps: nil, finished: false, waiting: true)
    }

    func canUpdate(_ existing: RaceActivityAttributes, previous: RaceActivityAttributes.ContentState) -> Bool {
        guard attributes.track == existing.track else { return false }
        if previous.waiting == true { return true }
        return state.waiting != true && (previous.heat ?? existing.race) == attributes.race
    }
}
