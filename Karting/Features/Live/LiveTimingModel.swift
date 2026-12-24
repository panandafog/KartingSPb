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
    private(set) var scope: Scope?
    @ObservationIgnored private var listener: Task<Void, Error>?
    @ObservationIgnored private var attemptStarted = Date.distantPast
    private var estimates = LiveLapEstimates()
    var initialLapStarts: [String: Date] { estimates.initialLapStarts }
    var typicalLapDuration: TimeInterval? { estimates.typicalLapDuration }

    func lapInterval(for driver: LiveDriver) -> ClosedRange<Date>? {
        guard let start = driver.lapStartedAt ?? initialLapStarts[driver.id],
              let duration = driver.estimatedLapDuration ?? typicalLapDuration,
              duration.isFinite, duration > 0 else { return nil }
        return start...start.addingTimeInterval(duration)
    }

    func follow(_ selected: PersonalRace, now: Date = .now) -> PersonalRace? {
        guard connection == .connected, let scope, let origin, let race, let received = lastPacketAt,
              now.timeIntervalSince(received) < 90, !race.timingIsStale(at: now) else { return nil }
        return selected.selectedUpdate(scope: scope, race: race, origin: origin, received: received)
    }

    func engineerEntries(now: Date = .now) -> [PersonalRace] {
        guard let scope, let origin, let race, let received = lastPacketAt else { return [] }
        return race.drivers.compactMap { driver in
            let entry = PersonalRace(scope: scope, driver: driver, race: race, origin: origin, received: received)
            return entry.canStartEngineer ? follow(entry, now: now) : nil
        }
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
        let date: Date
        let finished: Bool
    }

    var portraitRequest: PortraitRequest? {
        guard let scope, origin == .activityBox, scope.signedIntoActivityBox, let race, let date = rankingDate,
              race.drivers.contains(where: { $0.activityBoxPersonID == nil && $0.kart != nil && $0.bestLap != nil }) else { return nil }
        return .init(track: scope.track, date: date, finished: race.flag == .finished)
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

    // A socket may answer ping frames without delivering timing data.
    func recoverSilentFeed(now: Date = .now) {
        guard let listener, !listener.isCancelled,
              now.timeIntervalSince(max(attemptStarted, lastPacketAt ?? .distantPast)) >= 45 else { return }
        EngineerJournal.shared.record("Timing: silent feed, reconnecting")
        connection = .reconnecting
        listener.cancel()
    }

    func watch(scope: Scope, source: any LiveTimingSource, engineer: RaceEngineer) async {
        guard !Task.isCancelled else { return }
        if self.scope != scope {
            self.scope = scope
            origin = nil
            #if DEBUG
            diagnostics = []
            #endif
            resetRace()
        }
        lastPacketAt = nil
        connection = .connecting
        var retryDelay = 2
        while !Task.isCancelled {
            attemptStarted = .now
            let attempt = Task {
                try Task.checkCancellation()
                try await source.listen(to: scope.track) { event in
                    try await self.receive(event, scope: scope, engineer: engineer)
                }
            }
            listener = attempt
            let result = await withTaskCancellationHandler {
                await attempt.result
            } onCancel: {
                attempt.cancel()
            }
            guard !Task.isCancelled, self.scope == scope else { return }
            listener = nil
            if let lastPacketAt, lastPacketAt >= attemptStarted { retryDelay = 2 }
            if engineer.entry?.scope == scope {
                retryDelay = min(retryDelay, 5)
                if case .failure(let error) = result {
                    EngineerJournal.shared.record("Timing: disconnected code=\((error as NSError).code), retry in \(retryDelay)s")
                }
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

    private func receive(_ event: LiveTimingEvent, scope: Scope, engineer: RaceEngineer) throws {
        guard !Task.isCancelled, self.scope == scope else { return }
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
            if self.origin != origin { resetRace() }
            lastPacketAt = nil
            estimates = LiveLapEstimates()
            self.origin = origin
            connection = .connected
        case .update(let receivedAt, let snapshot):
            lastPacketAt = receivedAt
            if let snapshot {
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
        if race?.drivers.first?.laps != sample.driver.laps {
            EngineerJournal.shared.record("Simulation: lap \(sample.driver.laps ?? 0)")
        }
        scope = sample.scope
        origin = sample.origin
        connection = .connected
        lastPacketAt = sample.received
        estimates.update(sample.race, at: sample.received)
        race = sample.race
    }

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
            "Last timing packet: \(lastPacket)"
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
        let actualStart = race.id == self.race?.id ? startedAt : race.startedAt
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
    #endif

    private func resetRace() {
        #if DEBUG
        lastBoard = nil
        #endif
        race = nil
        lastPacketAt = nil
        archiveStart = nil
        portraits = nil
        publicBoard = nil
        links = LiveBoardLinks()
        estimates = LiveLapEstimates()
    }
}
