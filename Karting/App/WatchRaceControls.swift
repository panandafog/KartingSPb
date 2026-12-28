import Foundation
import KartingCore

/// A start always requires the phone's verified profile. An existing phone selection
/// has a separate, stop-only control bound to the exact engineer session.
@MainActor
struct WatchRaceControls {
    private enum Target: Equatable {
        case personal(EngineerRequest)
        case phoneWait
        case phoneDriver
    }

    private var target: Target?
    private var selection = UUID()
    private var sessionID: UUID?
    private var offeredAction: WatchCommand.Action?
    private var watchWait: UUID?
    private var audioStatus = WatchAudioStatus()
    private var lastFollowed: (received: Date, race: WatchSnapshot.Race)?

    /// Only a wait armed on the watch follows the club picker. Never move a running
    /// race, a manually selected driver or a wait started on the phone.
    mutating func clubChanged(to request: EngineerRequest?, monitor: PersonalRaceMonitor) {
        let engineer = monitor.engineer
        let moveWait = watchWait == engineer.sessionID && engineer.waitingFor != nil
        self = WatchRaceControls()
        guard moveWait else { return }
        monitor.endBackgroundWork(resuming: true)
        guard let request else {
            engineer.cancelWait()
            return
        }
        engineer.waitForMe(request)
        watchWait = engineer.sessionID
    }

    private mutating func select(_ newTarget: Target, engineer: RaceEngineer) {
        guard target != newTarget || sessionID != engineer.sessionID else { return }
        target = newTarget
        sessionID = engineer.sessionID
        selection = UUID()
        offeredAction = nil
        audioStatus = WatchAudioStatus()
        lastFollowed = nil
    }

    private func accepts(_ command: WatchCommand, now: Date) -> Bool {
        command.selection == selection && command.action == offeredAction &&
            abs(now.timeIntervalSince(command.sentAt)) < WatchCommand.lifetime
    }

    private mutating func reportAudio(_ result: inout WatchSnapshot, engineer: RaceEngineer, command: WatchCommand, now: Date) {
        if command.action == .status, !engineer.outputRunning { engineer.recoverOutput() }
        if !engineer.allowedRoute {
            result.audio = .headphones
        } else if engineer.issue != nil {
            result.audio = .interrupted
        } else {
            result.audio = engineer.waitingFor != nil ? .waiting : .running
        }
        audioStatus.update(&result, ready: engineer.audioOutputReady, now: now)
    }

    // Read the same row as the iPhone engineer, even in a club with no saved login.
    // A personal match on the same board must never replace it or trigger a haptic.
    mutating func followPhone(_ command: WatchCommand, monitor: PersonalRaceMonitor, now: Date = .now) -> WatchSnapshot? {
        guard let track = monitor.watchFollowedTrack else { return nil }
        let engineer = monitor.engineer
        let waiting = engineer.waitingFor?.waitsForNextHeat == true
        select(waiting ? .phoneWait : .phoneDriver, engineer: engineer)
        var result = WatchSnapshot(club: track.clubName)
        if engineer.monitoredTrack == track {
            if command.action == .stop, accepts(command, now: now) {
                monitor.stopEngineer()
                self = WatchRaceControls()
                result.acknowledged = .stop
                return result
            }
            reportAudio(&result, engineer: engineer, command: command, now: now)
            result.selection = selection
        }
        offeredAction = result.action
        let board = monitor.board(track)
        result.signalLost = board.watchStatus(at: now) != .online
        if waiting {
            result.waitingForNextHeat = true
        } else if let selected = monitor.watchFollowedDriver {
            let fresh = board.follow(selected, now: now)
            let sample = fresh ?? selected
            // A watch poll can see a crossing before the engineer's own update.
            // Do not roll back a lap if the board then briefly loses the driver.
            if sample.received >= lastFollowed?.received ?? .distantPast,
               sample.received.timeIntervalSince(now) <= 5, lastFollowed?.race.phase != .finished,
               let race = WatchSnapshot.Race(sample, showDriver: true) {
                lastFollowed = (sample.received, race)
            }
            if let cached = lastFollowed, let expiry = cached.race.expiresAt, expiry > now {
                result.race = cached.race
            }
            if result.race?.phase == .finished {
                result.signalLost = false
            } else if fresh == nil || result.race == nil {
                result.signalLost = true
            }
        }
        return result
    }

    mutating func respond(to command: WatchCommand, request: EngineerRequest, monitor: PersonalRaceMonitor,
                          sample: PersonalRace?, now: Date = .now) -> WatchSnapshot {
        let track = request.scope.track
        let engineer = monitor.engineer
        select(.personal(request), engineer: engineer)
        var result = WatchSnapshot(club: track.clubName)
        #if DEBUG
        if request.profile == .simulation {
            result = WatchSnapshot(club: String(localized: "Тест") + " · " + track.name)
        }
        #endif
        let activeElsewhere = engineer.monitoredTrack.map { $0 != track } ?? false
        if activeElsewhere || engineer.selectedEntry != nil || (engineer.waitingFor != nil && engineer.waitingFor != request) {
            result.availability = .busy
        } else if !engineer.settings.enabled {
            result.availability = .disabled
        }
        let current = sample.flatMap { entry -> PersonalRace? in
            guard entry.scope == request.scope, entry.race.hasFreshStandings(receivedAt: entry.received, at: now) else { return nil }
            return entry
        }
        if accepts(command, now: now), result.availability == .ready {
            result.acknowledged = command.action
            switch command.action {
            case .start:
                if engineer.monitoredTrack == nil {
                    #if DEBUG
                    if request.profile == .simulation { monitor.beginWatchTestIfNeeded(at: now) }
                    #endif
                    if let current { monitor.startFromWatch(current) }
                    if engineer.entry == nil {
                        engineer.waitForMe(request)
                        watchWait = engineer.sessionID
                    }
                }
            case .stop: monitor.stopEngineer()
            case .status: break
            }
        }
        select(.personal(request), engineer: engineer)
        let board = monitor.board(track)
        let boardStatus = board.watchStatus(at: now)
        let connected = boardStatus == .online
        result.readiness = WatchReadiness(profile: .ready, output: engineer.watchOutput, board: boardStatus)
        if result.availability == .ready, engineer.monitoredTrack == track {
            reportAudio(&result, engineer: engineer, command: command, now: now)
            result.signalLost = !connected
        }
        result.selection = selection
        offeredAction = result.action
        if let current { monitor.watchResults.observe(current, for: request) }
        let cached = monitor.watchResults.value(for: request, now: now)
        if current == nil, let finish = monitor.watchFollowedFinish(on: track, now: now) {
            result.race = finish
        } else if cached?.phase == .finished {
            if engineer.waitingFor == nil {
                result.race = cached
                result.signalLost = false
            }
        } else if let cached, current != nil || !connected {
            result.race = cached
            if current == nil || !connected { result.signalLost = true }
        }
        if command.action == .status, command.acceptsRaceHaptic == true, connected, let current,
           result.availability != .busy, result.race?.phase == .racing,
           abs(now.timeIntervalSince(command.sentAt)) < WatchCommand.lifetime,
           monitor.publisher.claimWatchHaptic(current, now: now) {
            result.raceDetected = true
        }
        return result
    }
}

extension LiveTimingModel {
    func watchStatus(at now: Date) -> WatchReadiness.Board {
        switch connection {
        case .connecting: return .connecting
        case .reconnecting: return .offline
        case .connected:
            guard lastPacketAt != nil else { return .connecting }
            guard hasRecentTiming(at: now), signal(at: now) != .stale else { return .stale }
            return .online
        }
    }
}

/// Allow time for the first output retry. A stalled graph should not leave
/// the watch showing "Preparing audio" for the entire race.
struct WatchAudioStatus {
    private var preparingSince: Date?

    mutating func update(_ snapshot: inout WatchSnapshot, ready: Bool, now: Date) {
        snapshot.preparingAudio = false
        if ready || (snapshot.audio != .running && snapshot.audio != .waiting) {
            preparingSince = nil
        } else if let preparingSince, now.timeIntervalSince(preparingSince) >= 15 {
            snapshot.audio = .interrupted
        } else {
            if preparingSince == nil { preparingSince = now }
            snapshot.preparingAudio = true
        }
    }
}

/// Keep one verified result per club, including finishes received while the watch is asleep.
/// A cached result is for display only. It can never select a driver or start playback.
struct WatchRaceResults {
    private struct Result {
        let request: EngineerRequest
        let heat: LiveHeat
        let received: Date
        let expires: Date
        let race: WatchSnapshot.Race
    }
    private struct FollowedFinish {
        let track: RaceTrack
        let session: UUID
        let race: WatchSnapshot.Race
    }

    private var latest: [RaceTrack: Result] = [:]
    private var followed: FollowedFinish?

    mutating func recordFollowedFinish(_ sample: PersonalRace, session: UUID) {
        guard let race = WatchSnapshot.Race(sample, showDriver: true), race.phase == .finished else { return }
        followed = FollowedFinish(track: sample.id, session: session, race: race)
    }

    func followedFinish(on track: RaceTrack, session: UUID, now: Date) -> WatchSnapshot.Race? {
        guard let followed, followed.track == track, followed.session == session,
              let expiry = followed.race.expiresAt, now < expiry else { return nil }
        return followed.race
    }

    mutating func observe(_ sample: PersonalRace, for request: EngineerRequest) {
        guard request.scope == sample.scope else { return }
        let previous = latest[sample.id]
        let sameProfile = previous?.request == request
        if sameProfile, let previous, previous.received > sample.received { return }
        guard var race = WatchSnapshot.Race(sample) else {
            latest[sample.id] = nil
            return
        }
        let heat = LiveHeat(sample.race)
        if sameProfile, let previous, previous.heat == heat, previous.race.phase == .finished, race.phase == .finished {
            // Some boards repeat the finish for hours. Don't renew the five-minute window.
            race.expiresAt = previous.expires
        }
        guard let expiry = race.expiresAt else { return }
        latest[sample.id] = Result(request: request, heat: heat, received: sample.received, expires: expiry, race: race)
    }

    func value(for request: EngineerRequest, now: Date) -> WatchSnapshot.Race? {
        guard let result = latest[request.scope.track], result.request == request,
              now < result.expires, now.timeIntervalSince(result.received) >= -5 else { return nil }
        return result.race
    }
}

private extension WatchSnapshot.Race {
    init?(_ sample: PersonalRace, showDriver: Bool = false) {
        let phase: WatchSnapshot.Phase
        switch sample.race.phase(at: sample.received) {
        case .running, .warmup, .snapshot: phase = .racing
        case .paused: phase = .paused
        case .finished: phase = .finished
        case .waiting, .stopped: return nil
        }
        let state = sample.state
        self.init(phase: phase, kart: state.kart, position: state.position, laps: state.laps,
                  last: sample.driver.lastLap.flatMap { $0 > 0 ? liveLapTime($0) : nil }, best: state.best,
                  lapInterval: phase == .racing ? state.lapInterval : nil,
                  expiresAt: sample.received.addingTimeInterval(phase == .finished ? 300 : 90),
                  driverName: showDriver ? sample.timingDisplayName : nil)
    }
}
