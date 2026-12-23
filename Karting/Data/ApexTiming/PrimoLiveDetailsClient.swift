import KartingCore
import Foundation

struct PrimoLiveDetailsClient: PrimoLiveDetailsSource {
    let http: any HTTPTransport

    func details(for reference: PrimoLiveDriverReference, lapLimit: Int) async throws -> PrimoLiveDriverDetails {
        let route = try PrimoLiveDetailsRequest(reference: reference, lapLimit: lapLimit)
        async let laps = load(route, command: route.laps)
        async let info = load(route, command: route.info)
        let lapResponse = try await laps
        let infoResponse = try? await info
        try Task.checkCancellation()
        return PrimoLiveDriverDetails.parse(laps: lapResponse, info: infoResponse, reference: reference)
    }

    private func load(_ route: PrimoLiveDetailsRequest, command: String) async throws -> String {
        var request = URLRequest(url: route.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(route.origin, forHTTPHeaderField: "Origin")
        request.httpBody = PrimoBestTimesClient.formBody(["port": route.port, "request": command])
        let bytes = try await http.data(for: request, retry: false)
        guard let text = String(data: bytes, encoding: .utf8) else { throw ArchiveError.format }
        return try PrimoLiveDetailsRequest.response(text)
    }
}
