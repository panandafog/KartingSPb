import Foundation

enum SocketMessage: Sendable {
    case text(String)
    case binary(Data)
    case unknown
}

protocol WebSocketTransport: Sendable {
    func connect(to request: URLRequest) -> any WebSocketConnection
}

protocol WebSocketConnection: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> SocketMessage
    func keepAlive() async throws
    func close()
}

struct URLSessionWebSocketTransport: WebSocketTransport {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func connect(to request: URLRequest) -> any WebSocketConnection {
        let task = session.webSocketTask(with: request)
        task.resume()
        return Connection(task: task)
    }

    private struct Connection: WebSocketConnection {
        let task: URLSessionWebSocketTask

        func send(_ text: String) async throws {
            try await task.send(.string(text))
        }

        func receive() async throws -> SocketMessage {
            switch try await task.receive() {
            case .string(let text): .text(text)
            case .data(let data): .binary(data)
            @unknown default: .unknown
            }
        }

        func keepAlive() async throws {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                try await ping()
            }
        }

        func close() {
            task.cancel(with: .goingAway, reason: nil)
        }

        private func ping() async throws {
            let (reply, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
            task.sendPing { error in continuation.finish(throwing: error) }

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    var replies = reply.makeAsyncIterator()
                    _ = try await replies.next()
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(10))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        }
    }
}
