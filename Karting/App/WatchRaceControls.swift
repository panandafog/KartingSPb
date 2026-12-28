import Foundation
import KartingCore

/// The watch can control only the phone's own profile. A stale button cannot start a
/// session for a different account or toggle an engineer started manually for a friend.
@MainActor
struct WatchRaceControls {
    private var profile: EngineerRequest?
    private var selection = UUID()
    private var sessionID: UUID?
    private var offeredAction: WatchCommand.Action?
    private var watchWait: UUID?
    private var audioStatus = WatchAudioStatus()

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

    private mutating func select(_ request: EngineerRequest, engineer: RaceEngineer) {
        guard request != profile || sessionID != engineer.sessionID else { return }
        profile = request
        sessionID = engineer.sessionID
        selection = UUID()
        offeredAction = nil
        audioStatus = WatchAudioStatus()
    }

    mutating func respond(to command: WatchCommand, request: EngineerRequest, monitor: PersonalRaceMonitor,
                          sample: PersonalRace?, now: Date = .now) -> WatchSnapshot {
        let track = request.scope.track
        let engineer = monitor.engineer
        select(request, engineer: engineer)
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
        if command.selection == selection, command.action == offeredAction, result.availability == .ready,
           abs(now.timeIntervalSince(command.sentAt)) < WatchCommand.lifetime {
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
        select(request, engineer: engineer)
        let board = monitor.board(track)
        let boardStatus = board.watchStatus(at: now)
        let connected = boardStatus == .online
        result.readiness = WatchReadiness(profile: .ready, output: engineer.watchOutput, board: boardStatus)
        if result.availability == .ready, engineer.monitoredTrack == track {
            if command.action == .status, !engineer.outputRunning { engineer.recoverOutput() }
            if !engineer.allowedRoute {
                result.audio = .headphones
            } else if engineer.issue != nil {
                result.audio = .interrupted
            } else {
                result.audio = engineer.waitingFor != nil ? .waiting : .running
            }
            audioStatus.update(&result, ready: engineer.audioOutputReady, now: now)
            result.signalLost = !connected
        }
        result.selection = selection
        offeredAction = result.action
        if let current { monitor.watchResults.observe(current, for: request) }
        let cached = monitor.watchResults.value(for: request, now: now)
        if cached?.phase == .finished {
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
    private var latest: [RaceTrack: Result] = [:]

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
        var expiry = sample.received.addingTimeInterval(race.phase == .finished ? 300 : 90)
        if sameProfile, let previous, previous.heat == heat, previous.race.phase == .finished, race.phase == .finished {
            // Some boards repeat the finish for hours. Don't renew the five-minute window.
            expiry = previous.expires
        }
        race.expiresAt = expiry
        latest[sample.id] = Result(request: request, heat: heat, received: sample.received, expires: expiry, race: race)
    }

    func value(for request: EngineerRequest, now: Date) -> WatchSnapshot.Race? {
        guard let result = latest[request.scope.track], result.request == request,
              now < result.expires, now.timeIntervalSince(result.received) >= -5 else { return nil }
        return result.race
    }
}

private extension WatchSnapshot.Race {
    init?(_ sample: PersonalRace) {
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
                  lapInterval: phase == .racing ? state.lapInterval : nil)
    }
}
