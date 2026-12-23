import ActivityKit
import SwiftUI
import UIKit

struct PersonalRace: Identifiable {
    static let activitySetting = "automaticRaceActivity"
    static let bannerSetting = "showsPersonalRaceBanner"

    var id: RaceTrack { scope.track }
    let scope: LiveTimingModel.Scope
    let driver: LiveDriver
    let race: LiveRace
    let origin: LiveTimingOrigin
    let received: Date

    struct BannerID: Equatable {
        let track: RaceTrack
        let race: String
    }

    var bannerID: BannerID {
        BannerID(track: id, race: race.sessionKey)
    }

    func shouldShowBanner(visibleTrack: RaceTrack?, dismissed: BannerID?) -> Bool {
        visibleTrack != id && dismissed != bannerID && race.flag != .finished
    }

    var target: DriverDisplayTarget { DriverDisplayTarget(driver: driver, race: race, origin: origin) }

    var attributes: RaceActivityAttributes {
        .init(club: scope.track.clubName, track: scope.track.rawValue, race: race.sessionKey)
    }

    var state: RaceActivityAttributes.ContentState {
        var remaining: Int?
        if case .remainingLaps(let count, _) = race.progress, count >= 0 { remaining = count }
        return .init(kart: driver.kart?.isEmpty == false ? driver.kart : nil,
                     position: driver.position.flatMap { $0 > 0 ? $0 : nil },
                     best: driver.bestLap.flatMap { $0 > 0 ? liveLapTime($0) : nil },
                     remaining: remaining, laps: driver.laps, finished: race.flag == .finished, updatedAt: received)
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

    #if DEBUG
    func testUpdate(scope: LiveTimingModel.Scope, race: LiveRace, origin: LiveTimingOrigin, received: Date) -> Self? {
        guard scope == self.scope, let row = target.resolve(race, origin: origin),
              row.id == driver.id, row.kart == driver.kart else { return nil }
        if let before = driver.laps, let now = row.laps, now < before { return nil }
        if self.race.flag == .finished && race.flag != .finished { return nil }
        if race.id == nil, let start = self.race.startedAt, let next = race.startedAt, start != next { return nil }
        return Self(scope: scope, driver: row, race: race, origin: origin, received: received)
    }
    #endif

    // Row IDs belong to the feed, not necessarily to the pilot.
    struct Identity {
        var person: String?
        var archive: TimingProfileReference?
        var verifiedPrimo: PrimoLiveDriverReference?
        var portraits: ActivityBoxRacePortraits?
    }

    static func match(in race: LiveRace, track: RaceTrack, origin: LiveTimingOrigin, links: LiveBoardLinks,
                      identity: Identity) -> LiveDriver? {
        let matches = race.drivers.filter { driver in
            if track == .primo {
                guard let verifiedPrimo = identity.verifiedPrimo else { return false }
                return PrimoLiveDriverReference(raceID: race.id, driverID: driver.id) == verifiedPrimo
            }
            if origin == .activityBox, let person = identity.person {
                if let id = ActivityBoxPilotIdentity.id(driver.activityBoxPersonID) { return id == person }
                if let name = driver.name, let portraits = identity.portraits, portraits.track == track,
                   let ranked = portraits.pilot(name: name, kart: driver.kart, bestLap: driver.bestLap) {
                    return ranked.id == person
                }
            }
            guard let archive = identity.archive, archive.track == track else { return false }
            if origin == .activityBox || track == .drive {
                return links.pilot(for: driver, in: race.id)?.reference == archive
            }
            return driver.profile(on: track) == archive
        }
        guard matches.count == 1, let row = matches.first else { return nil }
        return DriverDisplayTarget(driver: row, race: race, origin: origin).resolve(race, origin: origin)
    }
}

@MainActor @Observable
final class PersonalRaceMonitor {
    private let boards = Dictionary(uniqueKeysWithValues: RaceTrack.allCases.map { ($0, LiveTimingModel()) })
    private(set) var current: PersonalRace?
    let engineer = RaceEngineer()
    private let publisher = RaceActivityPublisher()
    private var lastEntry: PersonalRace?

    enum Signal { case waiting, ready, disconnected, stale, finished }

    var signal: Signal {
        if let current {
            switch current.race.phase(at: current.received) {
            case .finished: return .finished
            case .waiting, .stopped, .paused: return .waiting
            default: return .ready
            }
        }
        guard let lastEntry, lastEntry.race.flag != .finished else { return .waiting }
        let model = board(lastEntry.id)
        if model.connection != .connected { return .disconnected }
        if model.race?.sessionKey == lastEntry.race.sessionKey,
           model.lastSnapshotAt.map({ Date.now.timeIntervalSince($0) >= 90 }) == true { return .stale }
        return .waiting
    }
    var primoMatch: (member: String, reference: PrimoLiveDriverReference)?

    func board(_ track: RaceTrack) -> LiveTimingModel {
        // Constructed from all cases above.
        boards[track]!
    }

    #if DEBUG
    var bannerPreviewTrack: RaceTrack?
    private(set) var testPilot: PersonalRace?
    private var clearTestActivity = false

    func testEntries(on track: RaceTrack) -> [PersonalRace] {
        let model = board(track)
        guard model.connection == .connected, let scope = model.scope, let origin = model.origin,
              let race = model.race, let received = model.lastSnapshotAt,
              Date.now.timeIntervalSince(received) < 90 else { return [] }
        switch race.phase(at: .now) {
        case .running, .warmup, .snapshot: break
        default: return []
        }
        return race.drivers.compactMap { driver in
            let sample = PersonalRace(scope: scope, driver: driver, race: race, origin: origin, received: received)
            return sample.testUpdate(scope: scope, race: race, origin: origin, received: received)
        }
    }

    func startPilotTest(_ entry: PersonalRace) {
        guard let fresh = testEntries(on: entry.id).first(where: { $0.sameEntry(as: entry) }) else { return }
        engineer.stop()
        testPilot = fresh
        current = fresh
        engineer.observe(fresh)
    }

    func stopPilotTest() {
        guard testPilot != nil else { return }
        testPilot = nil
        current = nil
        engineer.stop()
        clearTestActivity = true
    }
    #endif

    private func candidate(_ track: RaceTrack, library: PilotLibrary, primo: PrimoSession) -> PersonalRace? {
        let model = board(track)
        guard let scope = model.scope, let origin = model.origin, let race = model.race,
              model.connection == .connected, let received = model.lastSnapshotAt,
              Date.now.timeIntervalSince(received) < 90 else { return nil }
        #if DEBUG
        if let testPilot {
            return testPilot.testUpdate(scope: scope, race: race, origin: origin, received: received)
        }
        #endif
        var verified: PrimoLiveDriverReference?
        if track == .primo, case .signedIn(let ranking) = primo.status, ranking.memberID == primoMatch?.member {
            verified = primoMatch?.reference
        }
        let person = scope.signedIntoActivityBox ? library.account(on: track)?.id : nil
        let identity = PersonalRace.Identity(person: person, archive: library.myProfile(on: track)?.reference,
                                             verifiedPrimo: verified, portraits: model.racePortraits)
        guard let driver = PersonalRace.match(in: race, track: track, origin: origin, links: model.links,
                                              identity: identity) else { return nil }
        return .init(scope: scope, driver: driver, race: race, origin: origin, received: received)
    }

    private(set) var backgroundFinished = false
    @ObservationIgnored private var assertion: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var completion: Task<Void, Never>?

    @available(iOS 26.0, *)
    private func continueTiming(_ entry: PersonalRace, library: PilotLibrary, primo: PrimoSession) {
        board(entry.id).recordDiagnostic("Continued: entering background")
        completion = Task { [weak self] in
            while !Task.isCancelled, RaceContinuation.shared.running(for: entry) {
                guard let self else { return }
                guard let sample = self.candidate(entry.id, library: library, primo: primo) else {
                    self.engineer.observe(nil)
                    await self.publisher.noteInterruption(disconnected: self.board(entry.id).connection != .connected)
                    RaceContinuation.shared.update(nil)
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    continue
                }
                guard sample.sameEntry(as: entry) else {
                    RaceContinuation.shared.finish("entry changed")
                    return
                }
                self.engineer.observe(sample)
                let updated = await self.publisher.updateInBackground(sample)
                guard !Task.isCancelled else { return }
                guard updated || self.engineer.settings.enabled else {
                    RaceContinuation.shared.finish("activity unavailable")
                    return
                }
                RaceContinuation.shared.update(sample)
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    // Called synchronously by the personal display button or the live voice toggle.
    func startContinuation(for race: PersonalRace) {
        guard #available(iOS 26.0, *), let current, current.sameEntry(as: race),
              publisher.isActive(current) || engineer.settings.enabled else { return }
        RaceContinuation.shared.observe(current, on: board(current.id)) { [weak self] in
            guard let self, self.completion != nil, self.assertion == .invalid else { return }
            self.endBackgroundWork()
        }
    }

    func disconnect() {
        #if DEBUG
        stopPilotTest()
        #endif
        engineer.stop()
        endBackgroundWork(resuming: true)
        if #available(iOS 26.0, *) { RaceContinuation.shared.finish("monitor disconnected") }
    }

    // Without a running continued task, finish only the lap already being timed.
    func enterBackground(library: PilotLibrary, primo: PrimoSession) {
        guard assertion == .invalid, completion == nil, !backgroundFinished else { return }
        if #available(iOS 26.0, *) {
            if let current, RaceContinuation.shared.running(for: current) {
                continueTiming(current, library: library, primo: primo)
                return
            }
            RaceContinuation.shared.finish("not launched before background")
        }
        guard let entry = current, entry.canFinishLap, publisher.isActive(entry) || engineer.settings.enabled else {
            backgroundFinished = true
            return
        }
        let app = UIApplication.shared
        assertion = app.beginBackgroundTask(withName: "Finish current kart lap") { [weak self] in
            self?.endBackgroundWork()
        }
        guard assertion != .invalid else {
            backgroundFinished = true
            return
        }
        board(entry.id).recordDiagnostic("Background: finishing current lap")
        completion = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(25))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self else { break }
                guard let sample = self.candidate(entry.id, library: library, primo: primo) else {
                    await self.publisher.noteInterruption(disconnected: self.board(entry.id).connection != .connected)
                    break
                }
                guard sample.sameEntry(as: entry) else { break }
                self.engineer.observe(sample)
                let updated = await self.publisher.updateInBackground(sample)
                guard !Task.isCancelled, updated || self.engineer.settings.enabled else { break }
                if sample.completedLap(since: entry) { break }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            if !Task.isCancelled { self?.endBackgroundWork() }
        }
    }

    func endBackgroundWork(resuming: Bool = false) {
        backgroundFinished = !resuming
        completion?.cancel()
        completion = nil
        guard assertion != .invalid else { return }
        if let current { board(current.id).recordDiagnostic("Background: lap update ended") }
        let token = assertion
        assertion = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    func run(library: PilotLibrary, primo: PrimoSession) async {
        while !Task.isCancelled {
            let candidates = RaceTrack.allCases.compactMap { candidate($0, library: library, primo: primo) }
            current = candidates.max { first, second in
                if (first.race.flag == .finished) != (second.race.flag == .finished) { return first.race.flag == .finished }
                return (first.race.latestTiming?.date ?? first.race.startedAt ?? first.received)
                    < (second.race.latestTiming?.date ?? second.race.startedAt ?? second.received)
            }
            #if DEBUG
            if testPilot != nil {
                if let current { testPilot = current } else { stopPilotTest() }
            }
            if clearTestActivity {
                clearTestActivity = false
                await publisher.refresh(nil, immediately: true)
                guard !Task.isCancelled else { return }
            }
            #endif
            if let current {
                lastEntry = current
            } else if let lastEntry, Date.now.timeIntervalSince(lastEntry.received) > 210 {
                self.lastEntry = nil
            }
            engineer.observe(current)
            await publisher.refresh(current, signal: signal)
            if #available(iOS 26.0, *), !Task.isCancelled {
                RaceContinuation.shared.update(current)
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func stop() async {
        disconnect()
        lastEntry = nil
        current = nil
        await publisher.refresh(nil, immediately: true)
    }
}

@MainActor
private final class RaceActivityPublisher {
    typealias Live = Activity<RaceActivityAttributes>
    private var lastMatch: Date? = .now
    private var requested: RaceActivityAttributes?
    private var dismissed: RaceActivityAttributes?
    private var finished: RaceActivityAttributes?
    private var enabled: Bool { UserDefaults.standard.object(forKey: PersonalRace.activitySetting) as? Bool ?? true }

    func isActive(_ race: PersonalRace) -> Bool {
        Live.activities.contains { $0.attributes.matches(race.attributes) && $0.activityState == .active }
    }

    func updateInBackground(_ race: PersonalRace) async -> Bool {
        guard enabled else { return false }
        if race.state.finished { finished = race.attributes }
        return await Self.updateExisting(race.attributes, state: race.state)
    }

    func noteInterruption(disconnected: Bool) async {
        for item in Live.activities {
            var state = item.content.state
            guard !state.finished, (state.disconnected == true) != disconnected else { continue }
            state.disconnected = disconnected ? true : nil
            await item.update(ActivityContent(state: state, staleDate: state.staleDate))
        }
    }

    func refresh(_ race: PersonalRace?, signal: PersonalRaceMonitor.Signal = .waiting, immediately: Bool = false) async {
        if !enabled || immediately {
            for item in Live.activities { await item.end(nil, dismissalPolicy: .immediate) }
            requested = nil
            lastMatch = nil
            if immediately { dismissed = nil }
            return
        }
        // Keep the last reading through short outages, without advancing its timestamp.
        guard let race else {
            if signal == .disconnected || signal == .stale {
                await noteInterruption(disconnected: signal == .disconnected)
                if let lastMatch, Date.now.timeIntervalSince(lastMatch) < 120 { return }
            }
            guard lastMatch.map({ Date.now.timeIntervalSince($0) > 20 }) == true else { return }
            lastMatch = nil
            for item in Live.activities { await item.end(nil, dismissalPolicy: .immediate) }
            requested = nil
            return
        }
        lastMatch = .now
        let attributes = race.attributes
        for item in Live.activities where !item.attributes.matches(attributes) {
            await item.end(nil, dismissalPolicy: .immediate)
        }
        guard !Task.isCancelled, ActivityAuthorizationInfo().areActivitiesEnabled,
              dismissed?.matches(attributes) != true else { return }
        guard finished?.matches(attributes) != true else { return }
        let state = race.state
        let content = ActivityContent(state: state, staleDate: state.staleDate)
        if await Self.updateExisting(attributes, state: state) {
            requested = attributes
        } else {
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            if requested?.matches(attributes) == true {
                // A user-dismissed activity disappears from Activity.activities.
                dismissed = attributes
                return
            }
            do {
                let item = try Live.request(attributes: attributes, content: content, pushType: nil)
                if state.finished { await item.end(content, dismissalPolicy: .after(state.dismissalDate)) }
                requested = attributes
            } catch {
                // ActivityKit may deny a request. The in-app shortcut remains available.
                dismissed = attributes
            }
        }
        if state.finished { finished = attributes }
    }

    // Keep ActivityKit handles on the executor that performs the asynchronous update.
    nonisolated private static func updateExisting(_ attributes: RaceActivityAttributes,
                                                   state: RaceActivityAttributes.ContentState) async -> Bool {
        guard let item = Live.activities.first(where: { $0.attributes.matches(attributes) }) else { return false }
        let content = ActivityContent(state: state, staleDate: state.staleDate)
        if state.finished {
            await item.end(content, dismissalPolicy: .after(state.dismissalDate))
            return true
        }
        var previous = item.content.state
        let age = state.updatedAt.timeIntervalSince(previous.updatedAt)
        previous.updatedAt = state.updatedAt
        if previous != state || age >= 30 {
            await item.update(content)
        }
        return true
    }
}

private extension RaceActivityAttributes {
    func matches(_ other: Self) -> Bool { track == other.track && race == other.race }
}

extension RaceTrack {
    static func liveDestination(_ url: URL) -> RaceTrack? {
        guard url.scheme == "kartingspb", url.host == "live", url.pathComponents.count == 2,
              url.user == nil, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        return RaceTrack(rawValue: url.lastPathComponent)
    }
}
