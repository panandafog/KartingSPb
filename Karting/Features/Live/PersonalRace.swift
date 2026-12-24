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

    func selectedUpdate(scope: LiveTimingModel.Scope, race: LiveRace, origin: LiveTimingOrigin, received: Date) -> Self? {
        guard scope == self.scope, let row = target.resolve(race, origin: origin),
              row.id == driver.id, row.kart == driver.kart else { return nil }
        let next = Self(scope: scope, driver: row, race: race, origin: origin, received: received)
        guard next.continuesEngineer(for: self), self.race.flag != .finished || race.flag == .finished else { return nil }
        return next
    }

    typealias Identity = PersonalTiming.Identity

    static func match(in race: LiveRace, track: RaceTrack, origin: LiveTimingOrigin, links: LiveBoardLinks,
                      identity: Identity) -> LiveDriver? {
        PersonalTiming.match(in: race, track: track, origin: origin, links: links, identity: identity)
    }
}

@MainActor @Observable
final class PersonalRaceMonitor {
    private let boards = Dictionary(uniqueKeysWithValues: RaceTrack.allCases.map { ($0, LiveTimingModel()) })
    private(set) var current: PersonalRace?
    let engineer: RaceEngineer
    private let publisher = RaceActivityPublisher()
    var primoMatch: (member: String, reference: PrimoLiveDriverReference)?

    init(engineer: RaceEngineer = RaceEngineer()) {
        self.engineer = engineer
    }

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
    private var testTaskReady = false

    func startSimulation(on track: RaceTrack, audioOnly: Bool = EngineerTestRace.defaultAudioOnly) {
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
        return board(track).engineerEntries()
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
        resetEngineer()
        simulation = nil
        testBoard = nil
        testPilot = nil
        current = nil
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
            guard var entry = testPilot.selectedUpdate(scope: scope, race: race, origin: origin, received: received) else { return nil }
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

    var backgroundReady: Bool {
        guard engineer.entry != nil else { return false }
        #if DEBUG
        if simulation?.audioOnly == false { return testTaskReady }
        #endif
        return engineer.outputRunning
    }

    @discardableResult
    func startSelectedEngineer(_ entry: PersonalRace) -> Bool {
        guard engineer.settings.enabled, engineer.entry == nil,
              let fresh = board(entry.id).follow(entry), fresh.canStartEngineer else { return false }
        if let current, fresh.continuesEngineer(for: current) {
            self.current = fresh
            startEngineer(for: fresh)
        } else {
            engineer.start(fresh, selected: true)
        }
        return engineer.entry != nil
    }

    func startEngineer(for race: PersonalRace, automatically: Bool = false) {
        guard engineer.settings.enabled, let current, current.continuesEngineer(for: race), current.canStartEngineer,
              board(current.id).connection == .connected, Date.now.timeIntervalSince(current.received) < 90 else { return }
        engineer.start(current, automatically: automatically)
        #if DEBUG
        if simulation?.audioOnly == false, #available(iOS 26.0, *) {
            RaceContinuation.shared.finish("engineer restarted")
            RaceContinuation.shared.start(current, on: board(current.id)) { [weak self] in
                self?.testTaskReady = true
            } onEnd: { [weak self] cancelled in
                guard let self else { return }
                self.testTaskReady = false
                if cancelled { self.engineer.stop() }
                if self.completion != nil, self.assertion == .invalid { self.endBackgroundWork() }
            }
        }
        #endif
    }

    func stopEngineer() {
        engineer.stop()
        #if DEBUG
        if simulation?.audioOnly == false, #available(iOS 26.0, *) { RaceContinuation.shared.finish("engineer stopped") }
        #endif
    }

    func automaticStartChanged() {
        if !engineer.settings.automaticStart && engineer.startedAutomatically { resetEngineer() }
    }

    private func resetEngineer() {
        engineer.reset()
        #if DEBUG
        if simulation?.audioOnly == false, #available(iOS 26.0, *) { RaceContinuation.shared.finish("engineer reset") }
        #endif
    }

    private func updateEngineer(_ sample: PersonalRace?) {
        guard let active = engineer.entry else { return }
        let model = board(active.id)
        model.recoverSilentFeed()
        if engineer.selectedEntry != nil, sample == nil, model.connection == .connected, let race = model.race,
           LiveHeat(race) != LiveHeat(active.race) || race.flag == .finished || race.flag == .stopped {
            resetEngineer()
            return
        }
        engineer.observe(sample)
        #if DEBUG
        if simulation?.audioOnly == false, #available(iOS 26.0, *) {
            if let sample { RaceContinuation.shared.report(sample) }
            if engineer.entry == nil { RaceContinuation.shared.finish("session ended") }
        }
        #endif
    }

    private func backgroundSample(_ entry: PersonalRace, library: PilotLibrary, primo: PrimoSession) -> PersonalRace? {
        if let selected = engineer.selectedEntry { return board(selected.id).follow(selected) }
        return candidate(entry.id, library: library, primo: primo)
    }

    private func continueTiming(_ entry: PersonalRace, library: PilotLibrary, primo: PrimoSession) {
        board(entry.id).recordDiagnostic("Continued: entering background")
        completion = Task { [weak self] in
            defer { if !Task.isCancelled { self?.endBackgroundWork() } }
            while !Task.isCancelled {
                guard let self, let active = self.engineer.entry, self.backgroundReady else { return }
                let sample = self.backgroundSample(entry, library: library, primo: primo)
                if self.engineer.selectedEntry == nil, let sample, sample.continuesEngineer(for: active) {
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

    // A race without active audio only gets a short window to finish the current lap.
    func enterBackground(library: PilotLibrary, primo: PrimoSession) {
        guard assertion == .invalid, completion == nil, !backgroundFinished else { return }
        if let entry = engineer.entry, backgroundReady {
            continueTiming(entry, library: library, primo: primo)
            return
        }
        #if DEBUG
        if simulation?.audioOnly == false, #available(iOS 26.0, *) { RaceContinuation.shared.finish("not launched before background") }
        #endif
        if engineer.entry != nil { EngineerJournal.shared.record("Background: current lap only") }
        guard let entry = engineer.selectedEntry ?? current, entry.canFinishLap, publisher.isActive(entry) || engineer.entry != nil else {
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
                guard let self, let sample = self.backgroundSample(entry, library: library, primo: primo),
                      sample.sameEntry(as: entry) else { break }
                let personal = self.engineer.selectedEntry == nil
                self.updateEngineer(sample)
                let updated = personal ? await self.publisher.updateInBackground(sample) : false
                guard !Task.isCancelled, updated || self.engineer.entry != nil else { break }
                // Locking during voice preparation can put us here before the greeting starts.
                if self.backgroundReady {
                    self.endBackgroundWork(resuming: true)
                    self.continueTiming(sample, library: library, primo: primo)
                    return
                }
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
            if let active = engineer.entry, engineer.selectedEntry == nil {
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
            if let selected = engineer.selectedEntry {
                updateEngineer(board(selected.id).follow(selected))
            } else {
                updateEngineer(current)
            }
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
