import Foundation

protocol HTTPTransport: Sendable {
    func data(for request: URLRequest, retry: Bool) async throws -> Data
}

extension HTTPTransport {
    func data(at url: URL, accept: String?) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        return try await data(for: request, retry: true)
    }

    func html(at url: URL) async throws -> String {
        guard let page = String(data: try await data(at: url, accept: nil), encoding: .utf8) else {
            throw ArchiveError.format
        }
        return page.replacingOccurrences(of: "\0", with: "")
    }
}

struct HTTPResponseError: LocalizedError {
    let status: Int?

    var errorDescription: String? { String(localized: "Сервер данных временно недоступен.") }
}

// Shared by the child tasks of one refresh. Interactive requests have no budget.
actor HTTPRequestBudget {
    @TaskLocal static var current: HTTPRequestBudget?
    private(set) var remaining: Int

    init(limit: Int) { remaining = limit }

    func consume() throws {
        try Task.checkCancellation()
        guard remaining > 0 else { throw CancellationError() }
        remaining -= 1
    }
}

struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func privateRequests() -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return Self(session: URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil))
    }

    func data(for request: URLRequest, retry: Bool) async throws -> Data {
        do {
            return try await perform(request)
        } catch let error where retry && Self.canRetry(error) {
            try await Task.sleep(for: .seconds(1))
            return try await perform(request)
        }
    }

    func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        try await HTTPRequestBudget.current?.consume()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw HTTPResponseError(status: nil) }
        return (data, response)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await self.response(for: request)
        guard (200..<300).contains(response.statusCode) else { throw HTTPResponseError(status: response.statusCode) }
        return data
    }

    private static func canRetry(_ error: Error) -> Bool {
        if let status = (error as? HTTPResponseError)?.status {
            return [408, 502, 503, 504].contains(status)
        }
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(code)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
