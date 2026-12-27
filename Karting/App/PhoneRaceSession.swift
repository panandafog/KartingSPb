import KartingCore
import UIKit
import WatchConnectivity

/// Owned by the app, not by a tab. WatchConnectivity can wake iOS before a scene exists.
@MainActor
final class PhoneRaceSession: NSObject, WCSessionDelegate {
    let services = AppServices.live
    let library = PilotLibrary()
    let primo = PrimoSession()
    let monitor: PersonalRaceMonitor
    private var controls = WatchRaceControls()
    // A cold launch from the watch may precede the first SwiftUI scene.
    private var selected = RaceTrack(rawValue: UserDefaults.standard.string(forKey: "raceTrack") ?? "") ?? .drive
    private var clubChange = WatchClubChange(date: .now)
    private var activationRetry: Task<Void, Never>?
    private var previewTimeout: Task<Void, Never>?
    private var headlessFeed: Task<Void, Never>?
    private var headlessScope: LiveTimingModel.Scope?
    var attached = false {
        didSet { if attached { stopHeadlessFeed() } }
    }
    var enabled = true {
        didSet {
            if !enabled {
                controls = WatchRaceControls()
                previewTimeout?.cancel()
                monitor.watchPreview = nil
                stopHeadlessFeed()
            }
        }
    }

    init(monitor: PersonalRaceMonitor) {
        self.monitor = monitor
        super.init()
    }

    override convenience init() {
        self.init(monitor: PersonalRaceMonitor())
        StartRaceEngineerIntent.start = { [weak self] in
            guard let self else { throw StartRaceEngineerIntent.StartError.unavailable }
            try await self.startFromControl()
        }
        activateWatchLink()
    }

    // The connectivity daemon may not be ready yet when iOS wakes the app.
    // Retry activation only, never the start/stop message.
    func activateWatchLink() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate !== self { session.delegate = self }
        guard session.activationState == .notActivated, activationRetry == nil else { return }
        // Schedule retries before activating. A missing delegate callback should
        // behave like a failed activation, not block every future foreground launch.
        activationRetry = Task { [weak self] in
            for delay in WatchActivation.phoneRetryDelays {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, !Task.isCancelled, WCSession.default.delegate === self else { return }
                guard WCSession.default.activationState == .notActivated else { break }
                EngineerJournal.shared.record("Watch: retrying activation")
                WCSession.default.activate()
            }
            self?.activationRetry = nil
        }
        session.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            guard WCSession.default.delegate === self else { return }
            guard state == .activated else {
                EngineerJournal.shared.record("Watch: activation failed")
                return
            }
            self.activationRetry?.cancel()
            self.activationRetry = nil
            EngineerJournal.shared.record("Watch: connectivity activated")
            self.publishClubChange()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            guard WCSession.default.delegate === self else { return }
            self.controls = WatchRaceControls()
            self.activationRetry?.cancel()
            self.activationRetry = nil
            self.activateWatchLink()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        guard let command = try? JSONDecoder().decode(WatchCommand.self, from: data) else {
            replyHandler(Data())
            return
        }
        // WatchConnectivity provides an unannotated Objective-C reply block.
        // Transfer it once to the main actor and never retain it in session state.
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in
            let change = self.clubChange
            var snapshot = await self.respond(to: command)
            snapshot.clubChangedAt = change.date
            if command.action != .status {
                let accepted = command.action == snapshot.acknowledged
                let background = UIApplication.shared.applicationState != .active
                EngineerJournal.shared.record("Watch: \(command.action.rawValue) accepted=\(accepted) background=\(background) " +
                                              "access=\(snapshot.availability.rawValue) audio=\(snapshot.audio.rawValue)")
            }
            reply((try? JSONEncoder().encode(snapshot)) ?? Data())
        }
    }

    private var displayTrack: RaceTrack {
        if monitor.engineer.selectedEntry == nil, let active = monitor.engineer.entry { return active.id }
        return selected
    }

    private func scope(for track: RaceTrack) -> LiveTimingModel.Scope {
        #if DEBUG
        let api = ArchiveAPI(rawValue: UserDefaults.standard.string(forKey: "archiveAPI") ?? "") ?? .activityBox
        #else
        let api = ArchiveAPI.activityBox
        #endif
        return .init(track: track, api: api.effective(on: track),
                     signedIntoActivityBox: track.usesActivityBox && api == .activityBox)
    }

    private func ownRequest(in scope: LiveTimingModel.Scope) -> EngineerRequest? {
        let track = scope.track
        guard track == .primo || (track.usesActivityBox && library.hasActivityBoxSession(on: track)) else { return nil }
        return EngineerRequest.own(in: scope, library: library, primo: primo)
    }

    func selectClub(_ track: RaceTrack) {
        guard selected != track else { return }
        selected = track
        clubChange = WatchClubChange(date: .now)
        previewTimeout?.cancel()
        monitor.watchPreview = nil
        #if DEBUG
        let request = monitor.testPilot == nil ? ownRequest(in: scope(for: track)) : nil
        #else
        let request = ownRequest(in: scope(for: track))
        #endif
        controls.clubChanged(to: request, monitor: monitor)
        publishClubChange()
    }

    private func publishClubChange() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let data = try? JSONEncoder().encode(clubChange) else { return }
        // Wake the visible panel immediately. The latest context also reaches a sleeping watch.
        if session.isReachable { session.sendMessageData(data, replyHandler: nil, errorHandler: nil) }
        do {
            try session.updateApplicationContext([WatchClubChange.contextKey: data])
        } catch {
            EngineerJournal.shared.record("Watch: club refresh deferred to next poll")
        }
    }

    private func respond(to command: WatchCommand) async -> WatchSnapshot {
        let track = displayTrack
        let change = clubChange
        let unavailable = WatchSnapshot(club: track.clubName, availability: .openPhone)
        guard enabled else { return unavailable }
        #if DEBUG
        if let simulation = monitor.simulation, simulation.scope.track == track {
            let request = EngineerRequest(scope: simulation.scope, profile: .simulation)
            var response = handle(command, request: request)
            #if targetEnvironment(simulator)
            response.simulatedRace = simulation.watchTest && ProcessInfo.processInfo.arguments.contains("--watch-test")
            #endif
            return response
        }
        guard monitor.testPilot == nil else { return unavailable }
        #endif
        guard track.usesActivityBox || track == .primo else {
            return WatchSnapshot(club: track.clubName, availability: .unsupported)
        }
        let scope = scope(for: track)
        do {
            try await restoreIdentity(for: track)
        } catch {
            if clubChange.date == change.date { controls = WatchRaceControls() }
            return unavailable
        }
        guard enabled, displayTrack == track, clubChange.date == change.date else {
            return WatchSnapshot(club: displayTrack.clubName, availability: .openPhone)
        }
        if track == .primo, case .unavailable = primo.status { return unavailable }
        guard let request = ownRequest(in: scope) else {
            controls = WatchRaceControls()
            return WatchSnapshot(club: track.clubName, availability: .signIn)
        }
        keepPreview(scope)
        return handle(command, request: request)
    }

    private func handle(_ command: WatchCommand, request: EngineerRequest) -> WatchSnapshot {
        let track = request.scope.track
        let sample = monitor.candidate(track, library: library, primo: primo)
        let before = monitor.engineer.monitoredTrack
        let response = controls.respond(to: command, request: request, monitor: monitor, sample: sample)
        let resume = monitor.backgroundFinished && monitor.engineer.monitoredTrack == track && response.action == .stop
        if UIApplication.shared.applicationState != .active, before != monitor.engineer.monitoredTrack || resume {
            monitor.endBackgroundWork(resuming: true)
            if monitor.engineer.monitoredTrack != nil {
                monitor.enterBackground(library: library, primo: primo)
            }
        }
        return response
    }

    private func restoreIdentity(for track: RaceTrack) async throws {
        if track == .primo {
            await primo.restore()
        } else if library.account(on: track) == nil {
            let accounts = services.activityBoxAccounts
            guard try await accounts.hasSavedSession(on: track), enabled else { return }
            if let cached = try await accounts.cachedAccount(on: track), enabled, library.account(on: track) == nil {
                library.setActivityBoxAccount(cached.profile, on: track)
            }
        }
    }

    // Only keep a passive preview while the watch is requesting it. Active speech has
    // its own lifecycle, independent of whether the driver lowers their wrist.
    private func keepPreview(_ scope: LiveTimingModel.Scope) {
        monitor.watchPreview = scope.track
        previewTimeout?.cancel()
        previewTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.monitor.watchPreview = nil
        }
        guard !attached, headlessScope != scope else { return }
        stopHeadlessFeed()
        headlessScope = scope
        headlessFeed = Task { [weak self] in await self?.listenWithoutScene(scope) }
    }

    private func stopHeadlessFeed() {
        headlessFeed?.cancel()
        headlessFeed = nil
        headlessScope = nil
    }

    private func listenWithoutScene(_ scope: LiveTimingModel.Scope) async {
        let track = scope.track
        let board = monitor.board(track)
        let source = scope.api == .activityBox ? services.activityBoxLiveTiming : services.liveTiming
        let feed = Task { await board.watch(scope: scope, source: source, engineer: monitor.engineer) }
        let archive = Task {
            guard scope.signedIntoActivityBox else { return }
            // The primary socket sets its origin asynchronously. Rejoin the secondary
            // board after a delayed connection or a switch back from a fallback feed.
            while !Task.isCancelled {
                if board.scope == scope, board.origin == .activityBox {
                    await board.watchPublicBoard(scope: scope, source: services.archiveBoard ?? services.liveTiming)
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        let accounts = services.activityBoxAccounts
        var identities: Task<Void, Never>?
        var lastRequest: LiveTimingModel.PortraitRequest?
        var nextRequest = Date.distantPast
        defer {
            feed.cancel()
            archive.cancel()
            identities?.cancel()
            if !Task.isCancelled {
                headlessScope = nil
                headlessFeed = nil
                if identities != nil { Task { await accounts.setEngineerTrack(nil) } }
            }
        }
        while !Task.isCancelled && (monitor.watchPreview == track || monitor.engineer.monitoredTrack == track) {
            let following = monitor.engineer.monitoredTrack == track
            if scope.signedIntoActivityBox, following, identities == nil {
                await accounts.setEngineerTrack(track)
                guard !Task.isCancelled else { return }
                identities = Task { await board.watchEngineerIdentity(accounts: accounts, engineer: monitor.engineer) }
            } else if !following, let task = identities {
                task.cancel()
                identities = nil
                await accounts.setEngineerTrack(nil)
            }
            // Use the same evidence as the foreground view for a passive watch preview.
            if !following, board.scope == scope, board.connection == .connected, let request = board.portraitRequest,
               lastRequest != request || (!request.finished && Date.now >= nextRequest) {
                lastRequest = request
                nextRequest = Date.now.addingTimeInterval(60)
                await board.refreshPortraits(request, accounts: accounts)
            }
            guard !Task.isCancelled else { return }
            board.recoverSilentFeed()
            if track == .primo, case .signedIn(let ranking) = primo.status, let race = board.race,
               let candidate = PrimoLiveCandidate(race: race, nickname: ranking.nickname, member: ranking.memberID),
               monitor.primoMatch?.member != ranking.memberID || monitor.primoMatch?.reference != candidate.reference,
               let details = try? await services.primoLiveDetails.details(for: candidate.reference, lapLimit: 1),
               let reference = candidate.verified(by: details.memberID), !Task.isCancelled {
                monitor.primoMatch = (ranking.memberID, reference)
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }
}

extension PhoneRaceSession {
    // Use the watch's selection token and ownership checks. Repeated taps
    // are idempotent and can attach a Live Activity to an existing wait.
    func startFromControl() async throws {
        typealias Failure = StartRaceEngineerIntent.StartError
        let change = clubChange.date
        guard enabled, displayTrack == selected else { throw Failure.unavailable }
        var state = await respond(to: .init(action: .status))
        guard !Task.isCancelled, change == clubChange.date, state.availability == .ready else { throw Failure.unavailable }
        if state.action == .start {
            state = await respond(to: .init(action: .start, selection: state.selection))
        }
        guard enabled, change == clubChange.date, state.action == .stop, monitor.engineer.monitoredTrack == selected,
              let snapshot = monitor.liveActivity else { throw Failure.unavailable }
        await monitor.publisher.startFromControl(snapshot)
        if state.audio == .headphones { throw Failure.headphones }
        if state.audio == .interrupted { throw Failure.audio }
    }
}
