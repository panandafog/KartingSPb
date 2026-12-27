import KartingCore
import Foundation

struct ActivityBoxLiveTimingSource: LiveTimingSource {
    let accounts: ActivityBoxAccountClient
    let webSocket: any WebSocketTransport
    let fallback: any LiveTimingSource
    let kartLaps: ActivityBoxKartLapStore
    let raceArchive: ActivityBoxLiveArchiveStore

    func listen(
        to track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        do {
            try await listenToActivityBox(track, onEvent: onEvent)
        } catch {
            try Task.checkCancellation()
            let plan = LiveFeedPlan(track: track, preferActivityBox: true, supportsKartChronoLive: true)
            guard plan.fallback == .publicBoard else { throw error }
            try await fallback.listen(to: track, onEvent: onEvent)
        }
    }

    private func listenToActivityBox(
        _ track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        let endpoint = try await accounts.liveEndpoint(on: track)
        try Task.checkCancellation()
        let socket = webSocket.connect(to: endpoint.request)
        defer { socket.close() }

        try await withTaskCancellationHandler {
            try await socket.send(endpoint.subscription)
            let first = try await firstSnapshot(from: socket)
            await raceArchive.beginConnection(on: track)
            try await onEvent(.connected(.activityBox))

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await socket.keepAlive() }
                group.addTask { try await consume(socket, first: first, on: track, onEvent: onEvent) }
                defer {
                    socket.close()
                    group.cancelAll()
                }
                _ = try await group.next()
            }
        } onCancel: {
            socket.close()
        }
    }

    private func firstSnapshot(from socket: any WebSocketConnection) async throws -> ActivityBoxLiveSnapshot {
        try await withThrowingTaskGroup(of: ActivityBoxLiveSnapshot.self) { group in
            group.addTask { try await receive(from: socket) }
            group.addTask {
                try await Task.sleep(for: .seconds(LiveFeedPlan.firstSnapshotTimeout))
                throw URLError(.timedOut)
            }
            do {
                guard let first = try await group.next() else { throw URLError(.cannotParseResponse) }
                group.cancelAll()
                return first
            } catch {
                socket.close()
                group.cancelAll()
                throw error
            }
        }
    }

    private func consume(
        _ socket: any WebSocketConnection, first: ActivityBoxLiveSnapshot, on track: RaceTrack,
        onEvent: @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        let owner = try? await accounts.cachedAccount(on: track)?.profile.personId
        var lastDiagnostic: String?
        var next = first
        var previousSnapshot: ActivityBoxLiveSnapshot?
        var previous: LiveRace?
        while !Task.isCancelled {
            let receivedAt = Date.now
            var race = next.race(at: receivedAt, previous: previous)
            if let previousSnapshot, let previous, LiveHeat(race) == LiveHeat(previous),
               let observations = next.kartSamples(after: previousSnapshot) {
                let localKey = race.sessionKey == race.id ? nil : race.sessionKey
                await kartLaps.record(observations, on: track, at: receivedAt, localHeatKey: localKey)
            }
            race.startReceivedAt = await raceArchive.observe(race, on: track, at: receivedAt)
            if race.startReceivedAt == nil, race.flag == .finished, let previous,
               previous.flag == .finished, LiveHeat(race) == LiveHeat(previous) {
                race.startReceivedAt = previous.startReceivedAt
            }
            try await onEvent(.update(receivedAt: receivedAt, race: race == previous ? nil : race))
            let diagnostic = next.identityDiagnostic(owner: owner)
            if let diagnostic, diagnostic != lastDiagnostic { try await onEvent(.diagnostic(diagnostic)) }
            lastDiagnostic = diagnostic
            previousSnapshot = next
            previous = race
            next = try await receive(from: socket)
        }
    }

    private func receive(from socket: any WebSocketConnection) async throws -> ActivityBoxLiveSnapshot {
        while !Task.isCancelled {
            let data = switch try await socket.receive() {
            case .text(let text): Data(text.utf8)
            case .binary(let data): data
            case .unknown: Data()
            }
            if let snapshot = ActivityBoxLiveSnapshot.decode(data) {
                return snapshot
            }
        }
        throw CancellationError()
    }
}

struct ActivityBoxLiveEndpoint: Sendable {
    let request: URLRequest
    let subscription: String

    init(settings data: Data, venue: String) throws {
        guard let config = try? ActivityBoxLiveConfiguration(settings: data, venue: venue) else {
            throw ActivityBoxAccountError.unavailable
        }
        request = URLRequest(url: config.url, timeoutInterval: 10)
        subscription = config.subscription
    }
}
