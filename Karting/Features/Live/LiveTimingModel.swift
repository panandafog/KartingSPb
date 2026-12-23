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
    private(set) var lastSnapshotAt: Date?
    private(set) var scope: Scope?
    private(set) var initialLapStarts: [String: Date] = [:]
    private(set) var typicalLapDuration: TimeInterval?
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

    func watch(scope: Scope, source: any LiveTimingSource) async {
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
            let previousPacket = lastPacketAt
            do {
                try await source.listen(to: scope.track) { event in
                    await self.apply(event, scope: scope)
                }
            } catch {
                // The next attempt handles transport failures for either provider.
            }
            guard !Task.isCancelled else { return }
            if previousPacket != lastPacketAt { retryDelay = 2 }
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

    private func apply(_ event: LiveTimingEvent, scope: Scope) {
        guard !Task.isCancelled, self.scope == scope else { return }
        switch event {
        case .diagnostic(let message):
            recordDiagnostic(message)
        case .connected(let origin):
            if self.origin != origin { resetRace() }
            initialLapStarts = [:]
            typicalLapDuration = nil
            self.origin = origin
            connection = .connected
        case .update(let receivedAt, let snapshot):
            lastPacketAt = receivedAt
            if var snapshot {
                snapshot.identifySession(after: race, at: receivedAt)
                lastSnapshotAt = receivedAt
                if origin == .activityBox || scope.track == .drive { reconcile(snapshot, track: scope.track) }
                seedLapStarts(for: snapshot, at: receivedAt)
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
        return (header + events).joined(separator: "\n")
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
        lastSnapshotAt = nil
        archiveStart = nil
        portraits = nil
        publicBoard = nil
        links = LiveBoardLinks()
        initialLapStarts = [:]
        typicalLapDuration = nil
    }

    private func seedLapStarts(for snapshot: LiveRace, at receivedAt: Date) {
        guard snapshot.supportsLapProgress(at: receivedAt) else {
            initialLapStarts = [:]
            typicalLapDuration = nil
            return
        }
        if race?.sessionKey != snapshot.sessionKey { initialLapStarts = [:] }
        let durations = snapshot.drivers.compactMap(\.estimatedLapDuration).sorted()
        typicalLapDuration = durations.isEmpty ? nil : durations[durations.count / 2]
        let driversNeedingEstimates = snapshot.drivers.filter { $0.lapStartedAt == nil }
        let driverIDs = Set(driversNeedingEstimates.map(\.id))
        var starts = initialLapStarts.filter { driverIDs.contains($0.key) }
        let raceTime: TimeInterval?
        if case .elapsed(let seconds) = snapshot.progress {
            raceTime = TimeInterval(seconds)
        } else {
            raceTime = snapshot.startedAt.map { receivedAt.timeIntervalSince($0) }
        }
        for driver in driversNeedingEstimates where starts[driver.id] == nil {
            guard let duration = driver.estimatedLapDuration ?? typicalLapDuration else { continue }
            let pastLaps = Double(driver.laps ?? 0) * duration
            let offset = max(0, (raceTime ?? 0) - pastLaps).truncatingRemainder(dividingBy: duration)
            starts[driver.id] = receivedAt.addingTimeInterval(-offset)
        }
        initialLapStarts = starts
    }
}
