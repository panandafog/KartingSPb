import KartingCore
import Foundation

struct LiveTimingClient: LiveTimingSource {
    let http: any HTTPTransport
    let webSocket: any WebSocketTransport

    var useArchiveForDrive = false

    func listen(
        to track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        do {
            try await listenToSocket(track, onEvent: onEvent)
        } catch {
            try Task.checkCancellation()
            guard track == .primo else { throw error }
            try await onEvent(.diagnostic("Apex WebSocket ended (\((error as NSError).code)); switching to HTTP"))
            try await listenToApexPolling(onEvent: onEvent)
        }
    }

    private func listenToSocket(
        _ track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        let archive = track == .drive && useArchiveForDrive
        let endpoint = archive ? LiveTimingEndpoint.archive(track) : try await LiveTimingEndpoint.make(for: track, http: http)
        try Task.checkCancellation()
        if track == .primo { try await onEvent(.diagnostic("Apex WebSocket connecting")) }
        let socket = webSocket.connect(to: endpoint.request)
        defer { socket.close() }

        try await withTaskCancellationHandler {
            if let subscription = endpoint.subscription { try await socket.send(subscription) }
            try Task.checkCancellation()
            if track != .primo { try await onEvent(.connected(.standard)) }

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await socket.keepAlive() }
                group.addTask { try await Self.consume(socket, track: track, archive: archive, onEvent: onEvent) }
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

    private static func consume(
        _ socket: any WebSocketConnection,
        track: RaceTrack,
        archive: Bool,
        onEvent: @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        var timing = TimingLiveState(track: track)
        var kartChrono = KartChronoLiveState()
        var apex = ApexLiveState()
        var previous: LiveRace?
        var awaitingApexSnapshot = track == .primo
        let apexStartupTimeout = awaitingApexSnapshot ? Task {
            do {
                try await Task.sleep(for: .seconds(10))
                socket.close()
            } catch is CancellationError {
                return
            }
        } : nil
        defer { apexStartupTimeout?.cancel() }

        while !Task.isCancelled {
            let message = try await socket.receive()
            let receivedAt = Date.now
            let race: LiveRace?
            switch message {
            case .text(let text):
                switch track {
                case .drive where !archive: race = kartChrono.apply(text, now: receivedAt)
                case .primo:
                    race = apex.apply(text, receivedAt: receivedAt)
                    try await onEvent(.diagnostic("WS \(ApexLiveState.diagnosticShape(text)) parsed=\(race != nil)"))
                default: race = timing.apply(text, now: receivedAt)
                }
            case .binary(let data):
                race = track == .drive && !archive ? kartChrono.applyLaps(data) : nil
            case .unknown:
                race = nil
            }
            guard let race else { continue }
            if awaitingApexSnapshot {
                apexStartupTimeout?.cancel()
                try await onEvent(.connected(.standard))
                awaitingApexSnapshot = false
            }
            let changed = race != previous
            previous = race
            try await onEvent(.update(receivedAt: receivedAt, race: changed ? race : nil))
        }
    }

    private func listenToApexPolling(onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
        var polling = ApexLivePolling()
        var apex = ApexLiveState()
        var previous: LiveRace?
        var connected = false
        while !Task.isCancelled {
            let response: String
            do {
                response = try await http.html(at: polling.nextURL(at: .now))
            } catch {
                try Task.checkCancellation()
                let code = (error as? HTTPResponseError)?.status ?? (error as NSError).code
                try await onEvent(.diagnostic("Apex HTTP failed (\(code))"))
                throw error
            }
            let receivedAt = Date.now
            if response.isEmpty { try await onEvent(.diagnostic("Apex HTTP 2xx, empty")) }
            let payload: String?
            do {
                payload = try polling.payload(from: response)
            } catch {
                try await onEvent(.diagnostic("Apex HTTP 2xx, unknown framing; bytes=\(response.utf8.count)"))
                throw error
            }
            if !connected {
                try await onEvent(.connected(.standard))
                connected = true
            }
            if let payload {
                let race = apex.apply(payload, receivedAt: receivedAt)
                try await onEvent(.diagnostic("HTTP \(ApexLiveState.diagnosticShape(payload)) parsed=\(race != nil)"))
                if let race {
                    try await onEvent(.update(receivedAt: receivedAt, race: race == previous ? nil : race))
                    previous = race
                }
            }
            try await Task.sleep(for: .seconds(10))
        }
    }
}

struct LiveTimingEndpoint {
    let request: URLRequest
    let subscription: String?

    static func make(for track: RaceTrack, http: any HTTPTransport) async throws -> LiveTimingEndpoint {
        let plan = LiveFeedPlan(track: track, preferActivityBox: false, supportsKartChronoLive: true)
        if plan.primary == .kartChrono {
            let page = URL(string: "https://rodeodrive.kartchrono.com/online/")!
            return try kartChrono(page: await http.html(at: page))
        }
        if plan.primary == .apex {
            var request = URLRequest(url: URL(string: "wss://live-data.apex-timing.com:8303/")!, timeoutInterval: 15)
            request.setValue("https://www.apex-timing.com", forHTTPHeaderField: "Origin")
            return LiveTimingEndpoint(request: request, subscription: nil)
        }
        return archive(track)
    }

    static func archive(_ track: RaceTrack) -> LiveTimingEndpoint {
        var request = URLRequest(url: TimingRoutes.publicSocket, timeoutInterval: 15)
        request.setValue(TimingRoutes.publicOrigin, forHTTPHeaderField: "Origin")
        return LiveTimingEndpoint(request: request, subscription: TimingRoutes.subscription(for: track))
    }

    static func kartChrono(page: String) throws -> LiveTimingEndpoint {
        let pattern = #"\btrackId\s*=\s*['"]([a-zA-Z0-9_-]+)['"]"#
        guard let id = ArchiveHTML.firstCapture(pattern, in: page) else { throw ArchiveError.format }
        var request = URLRequest(url: URL(string: "wss://kartchrono.com:9180")!, timeoutInterval: 15)
        request.setValue("https://rodeodrive.kartchrono.com", forHTTPHeaderField: "Origin")
        return LiveTimingEndpoint(request: request, subscription: "{\"trackId\":\"\(id)\"}")
    }
}
