import KartingCore
import ActivityKit
import SwiftUI
import UIKit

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

    typealias Identity = PersonalTiming.Identity

    static func match(in race: LiveRace, track: RaceTrack, origin: LiveTimingOrigin, links: LiveBoardLinks,
                      identity: Identity) -> LiveDriver? {
        PersonalTiming.match(in: race, track: track, origin: origin, links: links, identity: identity)
    }
}

#if DEBUG
struct EngineerTestRace {
    let scope: LiveTimingModel.Scope
    let start: Date
    var audioOnly = false
    private let id = "test-" + UUID().uuidString

    // Alternate 29 s and 31 s laps. A delayed poll must not replay missed crossings.
    func sample(at date: Date) -> PersonalRace {
        let duration = 12 * 60
        let elapsed = min(duration, max(0, Int(date.timeIntervalSince(start))))
        let odd = elapsed % 60 >= 29
        let laps = elapsed / 60 * 2 + (odd ? 1 : 0)
        let crossing = start.addingTimeInterval(Double(elapsed / 60 * 60 + (odd ? 29 : 0)))
        let finished = elapsed == duration
        let driver = LiveDriver(id: "test-driver", position: 1, name: "TEST", kart: "17", laps: laps,
                                lastLap: laps == 0 ? nil : (odd ? 29_000 : 31_000),
                                bestLap: laps == 0 ? nil : 29_000,
                                averageLap: laps == 0 ? 30_000 : nil,
                                previousLap: laps < 2 ? nil : (odd ? 31_000 : 29_000),
                                lapStartedAt: finished ? nil : crossing)
        let race = LiveRace(id: id, name: String(localized: "Тестовый заезд на 12 минут"), drivers: [driver],
                            flag: finished ? .finished : .running, lastNewLap: crossing,
                            progress: .remainingTime(seconds: duration - elapsed), progressObservedAt: date,
                            startedAt: start, ranking: .position)
        return PersonalRace(scope: scope, driver: driver, race: race, origin: .standard, received: date)
    }
}
#endif

@MainActor @Observable
final class PersonalRaceMonitor {
    private let boards = Dictionary(uniqueKeysWithValues: RaceTrack.allCases.map { ($0, LiveTimingModel()) })
    private(set) var current: PersonalRace?
    let engineer = RaceEngineer()
    private let publisher = RaceActivityPublisher()
    var primoMatch: (member: String, reference: PrimoLiveDriverReference)?

    func board(_ track: RaceTrack) -> LiveTimingModel {
        #if DEBUG
        if simulation?.scope.track == track, let testBoard { return testBoard }
        #endif
        // Constructed from all cases above.
        return boards[track]!
    }

    #if DEBUG
    var bannerPreviewTrack: RaceTrack?
    private(set) var testPilot: PersonalRace?
    private var clearTestActivity = false
    private(set) var simulation: EngineerTestRace?
    private var testBoard: LiveTimingModel?

    func startSimulation(on track: RaceTrack, audioOnly: Bool = false) {
        guard testPilot == nil, engineer.entry == nil else { return }
        let scope = board(track).scope ?? .init(track: track, api: .standard, signedIntoActivityBox: false)
        let test = EngineerTestRace(scope: scope, start: .now, audioOnly: audioOnly)
        let sample = test.sample(at: test.start)
        let model = LiveTimingModel()
        model.simulate(sample)
        testBoard = model
        simulation = test
        testPilot = sample
        current = sample
        EngineerJournal.shared.record("Simulation: 12 min, 24 laps, offline, audioOnly=\(audioOnly)")
        if engineer.shouldAutoStart(sample) { startEngineer(for: sample, automatically: true) }
    }

    func testEntries(on track: RaceTrack) -> [PersonalRace] {
        guard simulation == nil else { return [] }
        let model = board(track)
        guard model.connection == .connected, let scope = model.scope, let origin = model.origin,
              let race = model.race, let received = model.lastPacketAt,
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
        resetEngineer()
        testPilot = fresh
        current = fresh
    }

    func stopPilotTest() {
        guard testPilot != nil else { return }
        if simulation != nil { EngineerJournal.shared.record("Simulation: closed") }
        simulation = nil
        testBoard = nil
        testPilot = nil
        current = nil
        resetEngineer()
        clearTestActivity = true
    }
    #endif

    private func candidate(_ track: RaceTrack, library: PilotLibrary, primo: PrimoSession) -> PersonalRace? {
        let model = board(track)
        #if DEBUG
        if let simulation {
            guard simulation.scope.track == track else { return nil }
            model.simulate(simulation.sample(at: .now))
        }
        #endif
        guard let scope = model.scope, let origin = model.origin, let race = model.race,
              model.connection == .connected, let received = model.lastPacketAt,
              Date.now.timeIntervalSince(received) < 90 else { return nil }
        #if DEBUG
        if let testPilot {
            guard var entry = testPilot.testUpdate(scope: scope, race: race, origin: origin, received: received) else { return nil }
            entry.lapInterval = model.lapInterval(for: entry.driver)
            return entry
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
        return .init(scope: scope, driver: driver, race: race, origin: origin, received: received,
                     lapInterval: model.lapInterval(for: driver))
    }

    private(set) var backgroundFinished = false
    @ObservationIgnored private var assertion: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var completion: Task<Void, Never>?

    private(set) var backgroundReady = false

    func startEngineer(for race: PersonalRace, automatically: Bool = false) {
        guard let current, current.continuesEngineer(for: race), current.canStartEngineer,
              board(current.id).connection == .connected, Date.now.timeIntervalSince(current.received) < 90 else { return }
        if #available(iOS 26.0, *) { RaceContinuation.shared.finish("engineer restarted") }
        engineer.start(current, automatically: automatically)
        #if DEBUG
        if simulation?.audioOnly == true { return }
        #endif
        if #available(iOS 26.0, *) {
            RaceContinuation.shared.start(current, on: board(current.id)) { [weak self] in
                self?.backgroundReady = true
            } onEnd: { [weak self] cancelled in
                guard let self else { return }
                self.backgroundReady = false
                if cancelled { self.engineer.stop() }
                if self.completion != nil, self.assertion == .invalid { self.endBackgroundWork() }
            }
        }
    }

    func stopEngineer() {
        engineer.stop()
        if #available(iOS 26.0, *) { RaceContinuation.shared.finish("engineer stopped") }
    }

    func automaticStartChanged() {
        if !engineer.settings.automaticStart && engineer.startedAutomatically { resetEngineer() }
    }

    private func resetEngineer() {
        engineer.reset()
        if #available(iOS 26.0, *) { RaceContinuation.shared.finish("engineer reset") }
    }

    private func updateEngineer(_ sample: PersonalRace?) {
        guard let active = engineer.entry else { return }
        board(active.id).recoverSilentFeed()
        engineer.observe(sample)
        if #available(iOS 26.0, *) {
            if let sample { RaceContinuation.shared.report(sample) }
            if engineer.entry == nil { RaceContinuation.shared.finish("session ended") }
        }
    }

    private func canContinue(_ entry: PersonalRace) -> Bool {
        #if DEBUG
        if simulation?.audioOnly == true { return engineer.outputRunning }
        #endif
        if #available(iOS 26.0, *) { return RaceContinuation.shared.running(for: entry) }
        return false
    }

    private func continueTiming(_ entry: PersonalRace, library: PilotLibrary, primo: PrimoSession) {
        board(entry.id).recordDiagnostic("Continued: entering background")
        completion = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let active = self.engineer.entry, self.canContinue(active) else { return }
                let sample = self.candidate(entry.id, library: library, primo: primo)
                if let sample, sample.continuesEngineer(for: active) {
                    self.current = sample
                    _ = await self.publisher.updateInBackground(sample)
                    guard !Task.isCancelled else { return }
                }
                self.updateEngineer(sample)
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    func disconnect() {
        #if DEBUG
        stopPilotTest()
        #endif
        resetEngineer()
        endBackgroundWork(resuming: true)
    }

    // Without a running continued task, finish only the lap already being timed.
    func enterBackground(library: PilotLibrary, primo: PrimoSession) {
        guard assertion == .invalid, completion == nil, !backgroundFinished else { return }
        if let entry = engineer.entry {
            if canContinue(entry) {
                continueTiming(entry, library: library, primo: primo)
                return
            }
            if #available(iOS 26.0, *) { RaceContinuation.shared.finish("not launched before background") }
        }
        if engineer.entry != nil { EngineerJournal.shared.record("Background: no continued task, current lap only") }
        guard let entry = current, entry.canFinishLap, publisher.isActive(entry) || engineer.entry != nil else {
            backgroundFinished = true
            return
        }
        let app = UIApplication.shared
        assertion = app.beginBackgroundTask(withName: "Finish current kart lap") { [weak self] in
            if self?.engineer.entry != nil { EngineerJournal.shared.record("Background: current lap expired") }
            self?.endBackgroundWork()
        }
        guard assertion != .invalid else {
            if engineer.entry != nil { EngineerJournal.shared.record("Background: current lap rejected") }
            backgroundFinished = true
            return
        }
        board(entry.id).recordDiagnostic("Background: finishing current lap")
        completion = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(25))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self, let sample = self.candidate(entry.id, library: library, primo: primo),
                      sample.sameEntry(as: entry) else { break }
                self.updateEngineer(sample)
                let updated = await self.publisher.updateInBackground(sample)
                guard !Task.isCancelled, updated || self.engineer.entry != nil else { break }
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
        if engineer.entry != nil { EngineerJournal.shared.record("Background: current lap ended, resuming=\(resuming)") }
        let token = assertion
        assertion = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    func run(library: PilotLibrary, primo: PrimoSession) async {
        while !Task.isCancelled {
            let candidates = RaceTrack.allCases.compactMap { candidate($0, library: library, primo: primo) }
            // Another club's latest result must not end a session during a brief outage.
            if let active = engineer.entry {
                current = candidates.first { $0.id == active.id }
            } else {
                current = candidates.max { first, second in
                    if (first.race.flag == .finished) != (second.race.flag == .finished) { return first.race.flag == .finished }
                    return (first.race.latestTiming?.date ?? first.race.startedAt ?? first.received)
                        < (second.race.latestTiming?.date ?? second.race.startedAt ?? second.received)
                }
            }
            #if DEBUG
            if testPilot != nil {
                if let current { testPilot = current } else if engineer.entry == nil { stopPilotTest() }
            }
            if clearTestActivity {
                clearTestActivity = false
                await publisher.refresh(nil, immediately: true)
                guard !Task.isCancelled else { return }
            }
            #endif
            updateEngineer(current)
            if let current, UIApplication.shared.applicationState == .active, engineer.shouldAutoStart(current) {
                startEngineer(for: current, automatically: true)
            }
            await publisher.refresh(current)
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func stop() async {
        disconnect()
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

    func isActive(_ race: PersonalRace) -> Bool {
        Live.activities.contains { $0.attributes.matches(race.attributes) && $0.activityState == .active }
    }

    func updateInBackground(_ race: PersonalRace) async -> Bool {
        await Self.updateExisting(race.attributes, state: race.state)
    }

    func refresh(_ race: PersonalRace?, immediately: Bool = false) async {
        // Allow a short reconnect or a partial roster without recreating the island.
        guard let race else {
            guard immediately || lastMatch.map({ Date.now.timeIntervalSince($0) > 20 }) == true else { return }
            lastMatch = nil
            for item in Live.activities { await item.end(nil, dismissalPolicy: .immediate) }
            requested = nil
            if immediately { dismissed = nil }
            return
        }
        lastMatch = .now
        let attributes = race.attributes
        for item in Live.activities where !item.attributes.matches(attributes) {
            await item.end(nil, dismissalPolicy: .immediate)
        }
        guard !Task.isCancelled, ActivityAuthorizationInfo().areActivitiesEnabled,
              dismissed?.matches(attributes) != true else { return }
        let state = race.state
        let content = ActivityContent(state: state, staleDate: race.received.addingTimeInterval(90))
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
                _ = try Live.request(attributes: attributes, content: content, pushType: nil)
                requested = attributes
            } catch {
                // ActivityKit may deny a request. The in-app shortcut remains available.
                dismissed = attributes
            }
        }
    }

    // Keep ActivityKit handles on the executor that performs the asynchronous update.
    nonisolated private static func updateExisting(_ attributes: RaceActivityAttributes,
                                                   state: RaceActivityAttributes.ContentState) async -> Bool {
        guard let item = Live.activities.first(where: { $0.attributes.matches(attributes) }) else { return false }
        var previous = item.content.state
        let age = state.updatedAt.timeIntervalSince(previous.updatedAt)
        previous.updatedAt = state.updatedAt
        if previous != state || age >= 30 {
            await item.update(ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(90)))
        }
        return true
    }
}

private extension RaceActivityAttributes {
    func matches(_ other: Self) -> Bool { track == other.track && race == other.race }
}
