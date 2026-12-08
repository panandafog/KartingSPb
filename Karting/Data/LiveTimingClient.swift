import Foundation

struct LiveTimingClient: LiveTimingSource {
    let http: any HTTPTransport
    let webSocket: any WebSocketTransport

    func listen(
        to track: RaceTrack,
        onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        let endpoint = try await LiveTimingEndpoint.make(for: track, http: http)
        try Task.checkCancellation()
        let socket = webSocket.connect(to: endpoint.request)
        defer { socket.close() }

        try await withTaskCancellationHandler {
            try await socket.send(endpoint.subscription)
            try Task.checkCancellation()
            try await onEvent(.connected(.standard))

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await socket.keepAlive() }
                group.addTask { try await Self.consume(socket, track: track, onEvent: onEvent) }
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
        onEvent: @Sendable (LiveTimingEvent) async throws -> Void
    ) async throws {
        var timing = TimingLiveState(track: track)
        var kartChrono = KartChronoLiveState()
        var previous: LiveRace?

        while !Task.isCancelled {
            let message = try await socket.receive()
            let receivedAt = Date.now
            let race: LiveRace?
            switch message {
            case .text(let text):
                race = track == .drive ? kartChrono.apply(text, now: receivedAt) : timing.apply(text, now: receivedAt)
            case .binary(let data):
                race = track == .drive ? kartChrono.applyLaps(data) : nil
            case .unknown:
                race = nil
            }
            guard let race else { continue }
            let changed = race != previous
            previous = race
            try await onEvent(.update(receivedAt: receivedAt, race: changed ? race : nil))
        }
    }
}

struct LiveTimingEndpoint {
    let request: URLRequest
    let subscription: String

    static func make(for track: RaceTrack, http: any HTTPTransport) async throws -> LiveTimingEndpoint {
        if track == .drive {
            let page = URL(string: "https://rodeodrive.kartchrono.com/online/")!
            return try kartChrono(page: await http.html(at: page))
        }
        var request = URLRequest(url: URL(string: "wss://timing.batyrshin.name/ws")!, timeoutInterval: 15)
        request.setValue("https://timing.batyrshin.name", forHTTPHeaderField: "Origin")
        return LiveTimingEndpoint(request: request, subscription: "listen track:\(track.rawValue)")
    }

    static func kartChrono(page: String) throws -> LiveTimingEndpoint {
        let pattern = #"\btrackId\s*=\s*['"]([a-zA-Z0-9_-]+)['"]"#
        guard let id = ArchiveHTML.firstCapture(pattern, in: page) else { throw ArchiveError.format }
        var request = URLRequest(url: URL(string: "wss://kartchrono.com:9180")!, timeoutInterval: 15)
        request.setValue("https://rodeodrive.kartchrono.com", forHTTPHeaderField: "Origin")
        return LiveTimingEndpoint(request: request, subscription: "{\"trackId\":\"\(id)\"}")
    }
}
