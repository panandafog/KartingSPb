import KartingCore
import SwiftUI
import UIKit

@MainActor @Observable
final class PersonalRaceMonitor {
    private let boards = Dictionary(uniqueKeysWithValues: RaceTrack.allCases.map { ($0, LiveTimingModel()) })
    private(set) var current: PersonalRace?
    let engineer: RaceEngineer
    let publisher = RaceActivityPublisher()
    var primoMatch: (member: String, reference: PrimoLiveDriverReference)?

    init(engineer: RaceEngineer = RaceEngineer()) {
        self.engineer = engineer
    }

    func board(_ track: RaceTrack) -> LiveTimingModel {
        if simulation?.scope.track == track, let testBoard { return testBoard }
        // Constructed from all cases above.
        return boards[track]!
    }

    var bannerPreviewTrack: RaceTrack?
    private(set) var testPilot: PersonalRace?
    var nextHeatTestID: UUID?
    private var clearTestActivity = false
    private(set) var simulation: EngineerTestRace?
    private var testBoard: LiveTimingModel?
    #if DEBUG
    private var testTaskReady = false
    #endif

    func stopDiagnostics() {
        bannerPreviewTrack = nil
        stopPilotTest()
        if engineer.waitingFor?.waitsForNextHeat == true || nextHeatTestID == engineer.sessionID {
            resetEngineer()
        }
        nextHeatTestID = nil
        engineer.playback = .automatic
        for board in boards.values { board.clearDiagnostics() }
    }

    func startSimulation(on track: RaceTrack, audioOnly: Bool = EngineerTestRace.defaultAudioOnly, delay: TimeInterval = 0) {
        guard testPilot == nil, engineer.entry == nil, engineer.waitingFor == nil else { return }
        let scope = board(track).scope ?? .init(track: track, api: .standard, signedIntoActivityBox: false)
        let test = EngineerTestRace(scope: scope, start: Date.now.addingTimeInterval(delay), audioOnly: audioOnly)
        let sample = test.sample(at: test.start)
        let model = LiveTimingModel()
        model.simulate(test.sample(at: .now))
        testBoard = model
        simulation = test
        testPilot = sample
        if delay > 0 {
            current = nil
            EngineerJournal.shared.record("Simulation: waiting \(Int(delay))s")
            engineer.waitForMe(EngineerRequest(scope: scope, profile: .simulation))
            return
        }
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

    private func candidate(_ track: RaceTrack, library: PilotLibrary, primo: PrimoSession) -> PersonalRace? {
        let model = board(track)
        if let simulation {
            guard simulation.scope.track == track else { return nil }
            let sample = simulation.sample(at: .now)
            model.simulate(sample)
            guard sample.race.flag != .waiting else { return nil }
        }
        guard let scope = model.scope, let origin = model.origin, let race = model.race,
              model.hasRecentTiming, let received = model.lastSnapshotAt,
              race.hasFreshStandings(receivedAt: received, at: .now) else { return nil }
        if let testPilot {
            guard var entry = testPilot.selectedUpdate(scope: scope, race: race, origin: origin, received: received) else { return nil }
            entry.lapInterval = model.lapInterval(for: entry.driver)
            return entry
        }
        var verified: PrimoLiveDriverReference?
        if track == .primo, case .signedIn(let ranking) = primo.status, ranking.memberID == primoMatch?.member {
            verified = primoMatch?.reference
        }
        let person = scope.signedIntoActivityBox ? library.account(on: track)?.id : nil
        let archive = library.myProfile(on: track)?.reference ?? engineer.timingReference(on: track, owner: person, library: library)
        let identity = PersonalRace.Identity(person: person, archive: archive,
                                             verifiedPrimo: verified, portraits: model.racePortraits)
        guard let driver = PersonalRace.match(in: race, track: track, origin: origin, links: model.links,
                                              identity: identity) else { return nil }
        return .init(scope: scope, driver: driver, race: race, origin: origin, received: received,
                     lapInterval: model.lapInterval(for: driver))
    }

    private func profile(for request: EngineerRequest, library: PilotLibrary, primo: PrimoSession) -> EngineerRequest? {
        if simulation?.scope == request.scope, request.profile == .simulation { return request }
        return EngineerRequest.own(in: board(request.scope.track).scope ?? request.scope, library: library, primo: primo)
    }

    private(set) var backgroundFinished = false
    @ObservationIgnored private var assertion: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var completion: Task<Void, Never>?

    var backgroundReady: Bool {
        guard engineer.monitoredTrack != nil else { return false }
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
              board(current.id).follow(current) != nil else { return }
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
        if engineer.waitingFor != nil, UIApplication.shared.applicationState != .active { publisher.cancelWaiting() }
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
                guard let self, let active = self.engineer.entry else { return }
                EngineerJournal.shared.monitorTick()
                if !self.backgroundReady { self.engineer.recoverOutput() }
                let sample = self.backgroundSample(entry, library: library, primo: primo)
                if sample?.continuesEngineer(for: active) != false {
                    if let sample, self.engineer.selectedEntry == nil { self.current = sample }
                    let snapshot = self.activityForDriver(sample ?? active)
                    _ = await self.publisher.updateInBackground(snapshot)
                    guard !Task.isCancelled else { return }
                }
                self.updateEngineer(sample)
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    // A lock can arrive during the first utterance, before the audio graph is running.
    private func waitInBackground(_ request: EngineerRequest, library: PilotLibrary, primo: PrimoSession) {
        let track = request.scope.track
        EngineerJournal.shared.record("Background: awaiting grid, club=\(track.rawValue), audio=\(backgroundReady)")
        if !backgroundReady {
            assertion = UIApplication.shared.beginBackgroundTask(withName: "Prepare race audio") { [weak self] in
                guard let self else { return }
                self.releaseAssertion()
                if !self.backgroundReady { EngineerJournal.shared.record("Grid: no background audio at expiration") }
            }
        }
        completion = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.engineer.waitingFor == request else { break }
                EngineerJournal.shared.monitorTick()
                if !self.backgroundReady { self.engineer.recoverOutput() }
                if self.backgroundReady { self.releaseAssertion() }
                let model = self.board(track)
                model.recoverSilentFeed()
                let sample = self.candidate(track, library: library, primo: primo)
                model.checkGrid(matched: sample != nil)
                let profile = self.profile(for: request, library: library, primo: primo)
                if self.startWaitingRace(sample, profile: profile) {
                    if let activity = self.liveActivity {
                        _ = await self.publisher.updateInBackground(activity)
                        guard !Task.isCancelled else { return }
                    }
                    self.endBackgroundWork(resuming: true)
                    self.enterBackground(library: library, primo: primo)
                    EngineerJournal.shared.record("Background: grid matched, audio=\(self.backgroundReady)")
                    return
                }
                self.engineer.reportWaiting(connected: model.hasRecentTiming)
                if self.engineer.waitingFor == request {
                    _ = await self.publisher.updateInBackground(self.waitingActivity(at: track))
                } else {
                    self.publisher.cancelWaiting()
                    break
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
            if !Task.isCancelled { self?.endBackgroundWork() }
        }
    }

    @discardableResult
    func startWaitingRace(_ sample: PersonalRace?, profile: EngineerRequest?) -> Bool {
        if engineer.waitingFor?.waitsForNextHeat == true { return startNextHeatIfReady() }
        guard let match = engineer.requestedRace(in: [sample].compactMap({ $0 }), profile: profile) else { return false }
        current = match
        startEngineer(for: match)
        return engineer.entry != nil
    }

    func disconnect() {
        stopPilotTest()
        resetEngineer()
        endBackgroundWork(resuming: true)
    }
}

extension PersonalRaceMonitor {
    // A race without active audio only gets a short window to finish the current lap.
    func enterBackground(library: PilotLibrary, primo: PrimoSession) {
        guard assertion == .invalid, completion == nil, !backgroundFinished else { return }
        if let request = engineer.waitingFor {
            waitInBackground(request, library: library, primo: primo)
            return
        }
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
                let activity = self.activityForDriver(sample)
                self.updateEngineer(sample)
                let updated = await self.publisher.updateInBackground(activity)
                guard !Task.isCancelled, updated || self.engineer.entry != nil else { break }
                // Locking during voice preparation can put us here before the greeting starts.
                if !self.backgroundReady { self.engineer.recoverOutput() }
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
        EngineerJournal.shared.monitorTick(ending: true)
        backgroundFinished = !resuming
        completion?.cancel()
        completion = nil
        if engineer.monitoredTrack != nil { EngineerJournal.shared.record("Background: work ended, resuming=\(resuming)") }
        releaseAssertion()
    }

    private func releaseAssertion() {
        guard assertion != .invalid else { return }
        if let current { board(current.id).recordDiagnostic("Background: lap update ended") }
        let token = assertion
        assertion = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    func updateForegroundEngineer() -> RaceActivitySnapshot? {
        guard let selected = engineer.selectedEntry else {
            updateEngineer(current)
            return nil
        }
        let sample = board(selected.id).follow(selected)
        // The finish clears selectedEntry. Capture its name before closing the session.
        let finish = sample?.race.flag == .finished ? sample.map(activityForDriver) : nil
        updateEngineer(sample)
        return finish
    }

    func run(library: PilotLibrary, primo: PrimoSession) async {
        while !Task.isCancelled {
            for (track, model) in boards {
                model.recoverSilentFeed(runningOnly: engineer.monitoredTrack != track)
            }
            let candidates = RaceTrack.allCases.compactMap { candidate($0, library: library, primo: primo) }
            let profile = engineer.waitingFor.flatMap {
                self.profile(for: $0, library: library, primo: primo)
            }
            if let track = engineer.waitingFor?.scope.track {
                board(track).checkGrid(matched: candidates.contains { $0.id == track })
            }
            let requested = engineer.requestedRace(in: candidates, profile: profile)
            // Another club's latest result must not end a session during a brief outage.
            if let active = engineer.entry, engineer.selectedEntry == nil {
                current = candidates.first { $0.id == active.id }
            } else {
                current = requested ?? candidates.max { first, second in
                    if (first.race.flag == .finished) != (second.race.flag == .finished) { return first.race.flag == .finished }
                    return (first.race.latestTiming?.date ?? first.race.startedAt ?? first.received)
                        < (second.race.latestTiming?.date ?? second.race.startedAt ?? second.received)
                }
            }
            if UIApplication.shared.applicationState == .active { startNextHeatIfReady() }
            if testPilot != nil {
                if let current { testPilot = current } else if engineer.entry == nil && engineer.waitingFor == nil { stopPilotTest() }
            }
            if clearTestActivity {
                clearTestActivity = false
                await publisher.refresh(nil, immediately: true)
                guard !Task.isCancelled else { return }
            }
            let finish = updateForegroundEngineer()
            if let current, UIApplication.shared.applicationState == .active, requested != nil || engineer.shouldAutoStart(current) {
                startEngineer(for: current, automatically: requested == nil)
            }
            let signal = publisher.requestedTrack.map { board($0).signal() } ?? .waiting
            await publisher.refresh(finish ?? liveActivity, signal: signal)
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func stop() async {
        disconnect()
        current = nil
        await publisher.refresh(nil, immediately: true)
    }
}
