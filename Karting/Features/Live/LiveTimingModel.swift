import KartingCore
import Foundation
import Observation

@MainActor
@Observable
final class LiveTimingModel {
    struct Scope: Equatable, Sendable {
        let track: RaceTrack
        let api: ArchiveAPI
        let signedIntoActivityBox: Bool
    }

    enum Connection {
        case connecting, connected, reconnecting
    }

    private(set) var connection: Connection = .connecting
    private(set) var origin: LiveTimingOrigin?
    private(set) var race: LiveRace?
    private(set) var lastPacketAt: Date?
    // Transport heartbeats keep an idle connection alive but carry no standings.
    private(set) var lastSnapshotAt: Date?
    private(set) var scope: Scope?
    @ObservationIgnored private var listener: Task<Void, Error>?
    @ObservationIgnored private var watchID: UUID?
    @ObservationIgnored private var attemptStarted = Date.distantPast
    // A reconnect invalidates the displayed snapshot until the source replies,
    // but repeated short outages must not restart the age of a running board.
    @ObservationIgnored private var lastRunningChangeAt: Date?
    @ObservationIgnored private var awaitingChangedStandings = false
    @ObservationIgnored private var lastGridReport = Date.distantPast
    @ObservationIgnored private var lastGridState = ""
    #if DEBUG
    private(set) var connectionNumber = 0
    #endif
    private var estimates = LiveLapEstimates()
    var initialLapStarts: [String: Date] { estimates.initialLapStarts }
    var typicalLapDuration: TimeInterval? { estimates.typicalLapDuration }

    func lapInterval(for driver: LiveDriver) -> ClosedRange<Date>? {
        guard let start = driver.lapStartedAt ?? initialLapStarts[driver.id],
              let duration = driver.estimatedLapDuration ?? typicalLapDuration,
              duration.isFinite, duration > 0 else { return nil }
        return start...start.addingTimeInterval(duration)
    }

    private(set) var links = LiveBoardLinks()
    private var portraits: ActivityBoxRacePortraits?

    var rankingDate: Date? { race?.rankingSlot ?? startedAt ?? race?.startReceivedAt }

    var racePortraits: ActivityBoxRacePortraits? {
        guard portraits?.track == scope?.track, portraits?.startedAt == rankingDate else { return nil }
        return portraits
    }

    struct PortraitRequest: Equatable {
        let track: RaceTrack
        let heat: LiveHeat
        let date: Date
        let finished: Bool
    }

    var portraitRequest: PortraitRequest? {
        guard let scope, origin == .activityBox, scope.signedIntoActivityBox, let race, let date = rankingDate,
              race.drivers.contains(where: { $0.activityBoxPersonID == nil && $0.kart != nil && $0.bestLap != nil }) else { return nil }
        return .init(track: scope.track, heat: LiveHeat(race), date: date, finished: race.flag == .finished)
    }

    func refreshPortraits(_ request: PortraitRequest, accounts: any ActivityBoxAccounts) async {
        if let result = await accounts.racePortraits(on: request.track, startedAt: request.date),
           !Task.isCancelled, request == portraitRequest { portraits = result }
    }

    @ObservationIgnored private var publicBoard: LiveRace?
    private var archiveStart: (heatID: String, date: Date)?
    #if DEBUG
    @ObservationIgnored private var lastBoard: (race: LiveRace, received: Date)?
    private var diagnostics: [(date: Date, message: String)] = []
    #endif

    var startedAt: Date? {
        if let archiveStart, archiveStart.heatID == archiveHeatID { return archiveStart.date }
        return race?.startedAt
    }

    var archiveHeatID: String? {
        origin == .activityBox ? links.heatID : race?.id
    }

    func watchPublicBoard(scope: Scope, source: any LiveTimingSource) async {
        guard scope.track == .drive || scope.api == .activityBox else { return }
        while !Task.isCancelled, self.scope == scope, origin == .activityBox || scope.track == .drive {
            do {
                try await source.listen(to: scope.track) { event in
                    if case .update(_, let board?) = event { await self.receivePublicBoard(board, scope: scope) }
                }
            } catch {
                guard !Task.isCancelled else { return }
            }
            if !Task.isCancelled { try? await Task.sleep(for: .seconds(8)) }
        }
    }

    private func receivePublicBoard(_ board: LiveRace, scope: Scope) {
        guard self.scope == scope, origin == .activityBox || scope.track == .drive, !Task.isCancelled else { return }
        publicBoard = board
        if let race { reconcile(race, track: scope.track) }
    }

    private func reconcile(_ snapshot: LiveRace, track: RaceTrack) {
        guard let publicBoard else { return }
        let previous = links.count
        links.update(primary: snapshot, secondary: publicBoard, track: track)
        if previous != links.count {
            recordDiagnostic("Public profiles matched=\(links.count) board rows=\(snapshot.drivers.count)")
        }
    }

    func checkGrid(matched: Bool, now: Date = .now) {
        let age = lastPacketAt.map { Int(now.timeIntervalSince($0)) } ?? -1
        let rows = race?.drivers ?? []
        let ids = rows.filter { $0.activityBoxPersonID != nil }.count
        let phase = race.map { String(describing: $0.phase(at: now)) } ?? "empty"
        let source = origin.map { String(describing: $0) } ?? "none"
        let state = "\(connection) \(source) \(phase) rows=\(rows.count) ids=\(ids) links=\(links.count) matched=\(matched)"
        let elapsed = lastGridReport == .distantPast ? 0 : now.timeIntervalSince(lastGridReport)
        if elapsed >= 30 || state != lastGridState {
            EngineerJournal.shared.record("Grid: \(state) packetAge=\(age) gap=\(min(Int(elapsed), 999))")
            lastGridReport = now
            lastGridState = state
        }
        // A public fallback can stay connected for an entire heat without any person IDs.
        // Leave it enough time to match an archive profile, then retry the primary feed.
        if !matched, scope?.signedIntoActivityBox == true, origin == .standard, connection == .connected,
           now.timeIntervalSince(attemptStarted) >= 25, let listener, !listener.isCancelled {
            EngineerJournal.shared.record("Grid: retrying Activity Box after public fallback")
            connection = .reconnecting
            listener.cancel()
        }
    }

    func isListening(to scope: Scope) -> Bool {
        self.scope == scope && listener?.isCancelled == false
    }

    var hasRecentTiming: Bool {
        hasRecentTiming(at: .now)
    }

    func hasRecentTiming(at now: Date) -> Bool {
        connection == .connected && lastPacketAt.map { (-5..<45).contains(now.timeIntervalSince($0)) } == true
    }

    // A healthy socket can keep repeating a frozen running board. Retry it once
    // and wait for an actual change before treating that board as fresh again.
    func recoverSilentFeed(now: Date = .now, runningOnly: Bool = false) {
        guard let listener, !listener.isCancelled else { return }
        let running = race?.phase(at: now) == .running && race?.drivers.isEmpty == false
        guard !runningOnly || running else { return }
        let silent = now.timeIntervalSince(max(attemptStarted, lastPacketAt ?? .distantPast)) >= 45
        let frozen = running && !awaitingChangedStandings && connection == .connected &&
            now.timeIntervalSince(max(attemptStarted, lastSnapshotAt ?? .distantPast)) >= 90
        guard silent || frozen else { return }
        if frozen { awaitingChangedStandings = true }
        EngineerJournal.shared.record(frozen ? "Timing: frozen standings, reconnecting" : "Timing: silent feed, reconnecting")
        connection = .reconnecting
        listener.cancel()
    }

    func watch(scope: Scope, source: any LiveTimingSource, engineer: RaceEngineer) async {
        guard !Task.isCancelled else { return }
        // SwiftUI can replace a task before its predecessor has finished cancelling.
        let id = UUID()
        watchID = id
        listener?.cancel()
        defer {
            if watchID == id {
                watchID = nil
                listener = nil
                lastPacketAt = nil
                lastSnapshotAt = nil
                connection = .connecting
            }
        }
        if self.scope != scope {
            self.scope = scope
            origin = nil
            #if DEBUG
            diagnostics = []
            #endif
            resetRace()
        }
        lastPacketAt = nil
        lastSnapshotAt = nil
        connection = .connecting
        var retryDelay = 2
        while !Task.isCancelled, watchID == id {
            attemptStarted = .now
            let attempt = Task {
                try Task.checkCancellation()
                try await source.listen(to: scope.track) { event in
                    try await self.receive(event, watch: id, scope: scope, engineer: engineer)
                }
            }
            listener = attempt
            let result = await withTaskCancellationHandler {
                await attempt.result
            } onCancel: {
                attempt.cancel()
            }
            guard !Task.isCancelled, watchID == id else { return }
            listener = nil
            if let lastPacketAt, lastPacketAt >= attemptStarted { retryDelay = 2 }
            if engineer.monitoredTrack == scope.track {
                retryDelay = min(retryDelay, 5)
                if case .failure(let error) = result { EngineerJournal.shared.disconnected(error, retry: retryDelay) }
            }
            connection = .reconnecting
            do {
                try await Task.sleep(for: .seconds(retryDelay))
            } catch {
                return
            }
            retryDelay = min(retryDelay * 2, 20)
        }
    }

    func loadArchiveStart(heatID: String, track: RaceTrack, archive: any RaceArchive) async {
        guard let id = Int(heatID), id > 0, archiveStart?.heatID != heatID else { return }
        for delay in [0, 4, 12] {
            do {
                try await Task.sleep(for: .seconds(delay))
                let start = try await archive.startTime(track: track, heatID: id)
                guard !Task.isCancelled, self.scope?.track == track, archiveHeatID == heatID else { return }
                if let start, start <= Date.now.addingTimeInterval(5) {
                    archiveStart = (heatID, start)
                    return
                }
            } catch {
                guard !Task.isCancelled else { return }
            }
        }
    }

    private func receive(_ event: LiveTimingEvent, watch: UUID, scope: Scope, engineer: RaceEngineer) throws {
        guard !Task.isCancelled, watchID == watch, self.scope == scope else { return }
        switch event {
        case .diagnostic(let message):
            recordDiagnostic(message)
        case .connected(let origin):
            if let entry = engineer.entry, entry.scope == scope {
                // A fallback board uses different identifiers. Retry the original feed during recovery.
                guard entry.origin == origin else {
                    EngineerJournal.shared.record("Timing: holding original source during reconnect")
                    throw URLError(.networkConnectionLost)
                }
                EngineerJournal.shared.record("Timing: connected, waiting for packet")
            }
            #if DEBUG
            connectionNumber += 1
            #endif
            if engineer.waitingFor?.scope == scope {
                EngineerJournal.shared.record("Grid: connected to \(origin)")
            }
            if self.origin != origin { resetRace() }
            lastPacketAt = nil
            lastSnapshotAt = nil
            estimates = LiveLapEstimates()
            self.origin = origin
            connection = .connected
        case .update(let receivedAt, let snapshot):
            if let lastPacketAt, receivedAt < lastPacketAt { return }
            lastPacketAt = receivedAt
            if var snapshot {
                snapshot.identifySession(after: race, at: receivedAt)
                if lastSnapshotAt == nil, let change = lastRunningChangeAt, snapshot.repeatsStandings(of: race) {
                    if !awaitingChangedStandings, snapshot.hasFreshStandings(receivedAt: change, at: receivedAt) {
                        lastSnapshotAt = change
                    }
                    return
                }
                awaitingChangedStandings = false
                lastRunningChangeAt = snapshot.phase(at: receivedAt) == .running && !snapshot.drivers.isEmpty ? receivedAt : nil
                lastSnapshotAt = receivedAt
                if let race, LiveHeat(race) != LiveHeat(snapshot) {
                    links = LiveBoardLinks()
                    archiveStart = nil
                    portraits = nil
                }
                if origin == .activityBox || scope.track == .drive { reconcile(snapshot, track: scope.track) }
                estimates.update(snapshot, at: receivedAt)
                #if DEBUG
                if origin == .activityBox, !snapshot.drivers.isEmpty {
                    lastBoard = (snapshot, receivedAt)
                }
                #endif
                race = snapshot
            }
        }
    }

    func recordDiagnostic(_ message: String, at date: Date = .now) {
        #if DEBUG
        diagnostics.append((date, message))
        if diagnostics.count > 40 { diagnostics.removeFirst() }
        #endif
    }

    #if DEBUG
    func simulate(_ sample: PersonalRace) {
        if race?.drivers.first?.laps != sample.race.drivers.first?.laps {
            EngineerJournal.shared.record("Simulation: lap \(sample.driver.laps ?? 0)")
        }
        scope = sample.scope
        origin = sample.origin
        connection = .connected
        lastPacketAt = sample.received
        lastSnapshotAt = sample.received
        estimates.update(sample.race, at: sample.received)
        race = sample.race
    }

    #endif

    private func resetRace() {
        #if DEBUG
        lastBoard = nil
        #endif
        race = nil
        lastRunningChangeAt = nil
        awaitingChangedStandings = false
        lastPacketAt = nil
        lastSnapshotAt = nil
        archiveStart = nil
        portraits = nil
        publicBoard = nil
        links = LiveBoardLinks()
        estimates = LiveLapEstimates()
    }
}

private extension LiveRace {
    // The local lap clock and previous-lap estimates reset with the socket.
    // They cannot confirm that a provider has resumed publishing results.
    func repeatsStandings(of old: LiveRace?) -> Bool {
        guard let old, LiveHeat(self) == LiveHeat(old), flag == old.flag, progress == old.progress,
              drivers.count == old.drivers.count else { return false }
        if let startedAt, let prior = old.startedAt, startedAt != prior { return false }
        return zip(drivers, old.drivers).allSatisfy { row, prior in
            row.id == prior.id && row.name == prior.name && row.kart == prior.kart && row.position == prior.position &&
                row.laps == prior.laps && row.lastLap == prior.lastLap && row.bestLap == prior.bestLap &&
                row.currentLapTime == prior.currentLapTime && row.activityBoxPersonID == prior.activityBoxPersonID
        }
    }
}

extension LiveTimingModel {
    func displayedProgress(at date: Date) -> LiveRace.Progress? {
        let advancing = connection == .connected && signal(at: date) != .stale
        guard let clock = advancing ? date : lastSnapshotAt else { return nil }
        return race?.progress(at: clock)
    }

    func follow(_ selected: PersonalRace, now: Date = .now) -> PersonalRace? {
        guard connection == .connected, let scope, let origin, let race, let received = lastSnapshotAt,
              race.hasFreshStandings(receivedAt: received, at: now) else { return nil }
        guard var entry = selected.selectedUpdate(scope: scope, race: race, origin: origin, received: received) else { return nil }
        entry.lapInterval = lapInterval(for: entry.driver)
        return entry
    }

    func engineerEntries(now: Date = .now) -> [PersonalRace] {
        guard let scope, let origin, let race, let received = lastSnapshotAt else { return [] }
        return race.drivers.compactMap { driver in
            let entry = PersonalRace(scope: scope, driver: driver, race: race, origin: origin, received: received)
            return entry.canStartEngineer ? follow(entry, now: now) : nil
        }
    }

    // Locked screens may not recompute the SwiftUI task ID when a new grid arrives.
    // Poll the model independently. Never block timing or audio on a rankings request.
    func watchEngineerIdentity(accounts: any ActivityBoxAccounts, engineer: RaceEngineer) async {
        guard let track = engineer.monitoredTrack else { return }
        var previous: PortraitRequest?
        var next = Date.distantPast
        while !Task.isCancelled, engineer.monitoredTrack == track {
            if connection == .connected, let request = portraitRequest, request.track == engineer.monitoredTrack,
               request != previous || (!request.finished && Date.now >= next) {
                previous = request
                await refreshPortraits(request, accounts: accounts)
                guard !Task.isCancelled else { return }
                next = Date.now.addingTimeInterval(engineer.waitingFor == nil ? 60 : 25)
                EngineerJournal.shared.record("Timing: ranking evidence available=\(racePortraits != nil)")
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
        if !Task.isCancelled, engineer.monitoredTrack == nil {
            await accounts.setEngineerTrack(nil)
        }
    }
}

#if DEBUG
extension LiveTimingModel {
    func debugReport(for scope: Scope, at date: Date = .now) -> String {
        let current = self.scope == scope
        let board = current ? race : nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let phase = board.map { String(describing: $0.phase(at: date)) } ?? "none"
        let lapCounts = board?.drivers.prefix(20).map { $0.laps.map(String.init) ?? "-" }.joined(separator: ",") ?? "-"
        let lastPacket = (current ? lastPacketAt : nil)?.formatted(.iso8601) ?? "none"
        let header = [
            "Live Timing · \(version) (\(build)) · \(date.formatted(.iso8601))",
            "Track: \(scope.track.rawValue) · API: \(scope.api.rawValue)",
            "Connection: \(current ? String(describing: connection) : "connecting") · source: \(current ? String(describing: origin) : "none")",
            "Phase: \(phase) · drivers: \(board?.drivers.count ?? 0) · lap counts in board order: \(lapCounts)",
            "Last timing packet: \(lastPacket)",
            "Last standings: \((current ? lastSnapshotAt : nil)?.formatted(.iso8601) ?? "none")"
        ]
        let events = current ? diagnostics.map { "\($0.date.formatted(.iso8601)) \($0.message)" } : []
        return (header + events + ["", EngineerJournal.shared.report]).joined(separator: "\n")
    }

    // Only explicit debug exports request rankings. Keep the final board available across an idle frame.
    func exportReport(for scope: Scope, accounts: any ActivityBoxAccounts, at date: Date = .now) async -> String {
        let base = debugReport(for: scope, at: date)
        guard scope == self.scope, scope.signedIntoActivityBox, origin == .activityBox,
              let board = lastBoard, (0...1800).contains(date.timeIntervalSince(board.received)) else { return base }
        let race = board.race
        let header = base + "\nActivity Box M check · board received " + board.received.formatted(.iso8601)
        guard race.drivers.contains(where: { $0.diagnosticWebMemberID != nil }) else { return header + " · no M values" }
        let actualStart = LiveHeat(race) == self.race.map(LiveHeat.init) ? startedAt : race.startedAt
        guard let start = race.rankingSlot ?? actualStart ?? race.startReceivedAt else { return header + " · start unavailable" }
        guard race.drivers.contains(where: { $0.diagnosticWebMemberID != nil && $0.bestLap != nil && $0.kart != nil }) else {
            return header + " · waiting for timed laps"
        }
        let windows = ActivityBoxRankingTime.raceWindows(start: start, end: min(board.received, start.addingTimeInterval(1800)))
        let day = ArchiveTime.day(containing: start).map { [$0] } ?? []
        guard let records = try? await accounts.publishedPilotRecords(on: scope.track, during: windows + day, raceID: nil),
              scope == self.scope, !Task.isCancelled else { return header + " · ranking unavailable" }
        return header + "\n" + race.memberComparison(track: scope.track, startedAt: start, records: records, windows: windows)
    }
}
#endif
