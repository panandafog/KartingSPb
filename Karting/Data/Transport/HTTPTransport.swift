import KartingCore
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
    var retryDelay: TimeInterval?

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
        let (data, response) = try await self.response(for: request, retry: retry)
        guard (200..<300).contains(response.statusCode) else {
            let delay = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw HTTPResponseError(status: response.statusCode, retryDelay: delay)
        }
        return data
    }

    func response(for request: URLRequest, retry: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard retry, request.httpMethod == "GET" else { return try await perform(request) }
        do {
            let result = try await perform(request)
            guard ReadPolicy.action(status: result.1.statusCode) == .retry,
                  result.1.value(forHTTPHeaderField: "Retry-After") == nil else { return result }
        } catch {
            guard Self.canRetry(error) else { throw error }
        }
        try await Task.sleep(for: .seconds(ReadPolicy.retryDelaySeconds))
        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        try await HTTPRequestBudget.current?.consume()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw HTTPResponseError(status: nil) }
        return (data, response)
    }

    private static func canRetry(_ error: Error) -> Bool {
        let transient = (error as? URLError).map {
            [URLError.Code.timedOut, .networkConnectionLost, .cannotConnectToHost].contains($0.code)
        } ?? false
        return ReadPolicy.action(status: (error as? HTTPResponseError)?.status, transientNetworkFailure: transient) == .retry
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

// Share public profile and calendar pages between the race screen and individual driver lookups.
actor PublicArchiveTransport: HTTPTransport {
    private let upstream: any HTTPTransport
    private let pages = NSCache<NSURL, Page>()
    private var resumeAt = Date.distantPast

    private final class Page {
        let data: Data
        let expires = Date.now.addingTimeInterval(120)
        init(_ data: Data) { self.data = data }
    }

    init(upstream: any HTTPTransport) {
        self.upstream = upstream
        pages.countLimit = 32
        pages.totalCostLimit = 4 * 1024 * 1024
    }

    func data(for request: URLRequest, retry: Bool) async throws -> Data {
        guard let url = request.url, url.host == TimingArchiveParser.baseURL.host, request.httpMethod == "GET" else {
            return try await upstream.data(for: request, retry: retry)
        }
        try Task.checkCancellation()
        let key = url as NSURL
        let reusable = url.path.contains("/drivers/") || (url.lastPathComponent == "heats" && url.query != nil)
        if reusable, let page = pages.object(forKey: key), page.expires > .now { return page.data }
        guard resumeAt <= .now else { throw HTTPResponseError(status: 429) }
        do {
            let data = try await upstream.data(for: request, retry: retry)
            if reusable, !data.isEmpty { pages.setObject(Page(data), forKey: key, cost: data.count) }
            return data
        } catch let error as HTTPResponseError where error.status == 429 {
            resumeAt = max(resumeAt, Date.now.addingTimeInterval(max(error.retryDelay ?? 60, 60)))
            throw error
        }
    }
}
