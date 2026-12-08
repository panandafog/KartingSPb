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
    private(set) var initialLapStarts: [String: Date] = [:]
    private(set) var typicalLapDuration: TimeInterval?
    private var archiveStart: (heatID: String, date: Date)?

    var startedAt: Date? {
        race?.startedAt ?? (archiveStart?.heatID == race?.id ? archiveStart?.date : nil)
    }

    func watch(scope: Scope, source: any LiveTimingSource) async {
        guard !Task.isCancelled else { return }
        if self.scope != scope {
            self.scope = scope
            origin = nil
            resetRace()
        }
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
                guard !Task.isCancelled, race?.id == heatID else { return }
                if let start {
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
        case .connected(let origin):
            if self.origin != origin { resetRace() }
            initialLapStarts = [:]
            typicalLapDuration = nil
            self.origin = origin
            connection = .connected
        case .update(let receivedAt, let snapshot):
            lastPacketAt = receivedAt
            if let snapshot {
                seedLapStarts(for: snapshot, at: receivedAt)
                race = snapshot
            }
        }
    }

    private func resetRace() {
        race = nil
        lastPacketAt = nil
        archiveStart = nil
        initialLapStarts = [:]
        typicalLapDuration = nil
    }

    private func seedLapStarts(for snapshot: LiveRace, at receivedAt: Date) {
        guard snapshot.supportsLapProgress(at: receivedAt) else {
            initialLapStarts = [:]
            typicalLapDuration = nil
            return
        }
        if race?.id != snapshot.id { initialLapStarts = [:] }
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
