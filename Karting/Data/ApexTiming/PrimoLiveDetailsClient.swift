import KartingCore
import Foundation

struct PrimoLiveDetailsClient: PrimoLiveDetailsSource {
    let http: any HTTPTransport

    func details(for reference: PrimoLiveDriverReference, lapLimit: Int) async throws -> PrimoLiveDriverDetails {
        let driver = "D\(reference.driverID)"
        async let laps = load("D#-\(lapLimit)#\(driver).L")
        async let info = load("D#-999#\(driver).P#1#\(driver).INF")
        let lapResponse = try await laps
        let infoResponse = try? await info
        try Task.checkCancellation()
        return Self.parse(laps: lapResponse, info: infoResponse, driverID: reference.driverID)
    }

    // Both requests are read-only. Either response can return no data for a driver.
    private func load(_ command: String) async throws -> String {
        let url = URL(string: "https://live-data.apex-timing.com/live-timing/commonv2/functions/request.php")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.apex-timing.com", forHTTPHeaderField: "Origin")
        request.httpBody = PrimoBestTimesClient.formBody(["port": "8300", "request": command])
        let bytes = try await http.data(for: request, retry: false)
        guard let text = String(data: bytes, encoding: .utf8) else { throw ArchiveError.format }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "error" { return "" }
        guard !trimmed.hasPrefix("<") else { throw ArchiveError.format }
        return trimmed
    }

    static func parse(laps lapResponse: String, info: String?, driverID: String) -> PrimoLiveDriverDetails {
        let prefix = "D\(driverID)."
        var laps: [Int: LapResult] = [:]
        for line in lapResponse.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix + "L") {
            let parts = line.dropFirst(prefix.count + 1).split(separator: "#", maxSplits: 1)
            guard parts.count == 2, let number = positive(parts[0]) else { continue }
            let times = parts[1].split(separator: "|", omittingEmptySubsequences: false).prefix(4).map(milliseconds)
            guard times.count == 4, let time = times[3] else { continue }
            laps[number] = LapResult(id: number, number: number, time: time, sectors: Array(times.prefix(3)))
        }

        var pits: [Int: PrimoLiveDriverDetails.PitStop] = [:]
        var memberID: String?
        for line in (info ?? "").split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
            let fields = line.dropFirst(prefix.count).split(separator: "#", maxSplits: 1)
            guard fields.count == 2 else { continue }
            if fields[0] == "INF" {
                memberID = member(in: fields[1], driverID: driverID)
            } else if fields[0].hasPrefix("P") {
                let values = fields[1].split(separator: "|", omittingEmptySubsequences: false)
                guard values.count >= 5, let id = positive(values[0]), let duration = milliseconds(values[4]) else { continue }
                pits[id] = .init(id: id, lap: positive(values[1]), duration: duration)
            }
        }
        return .init(laps: laps.values.sorted { $0.id < $1.id }, pits: pits.values.sorted { $0.id < $1.id },
                     memberID: memberID, infoAvailable: info != nil)
    }

    private static func milliseconds(_ value: Substring) -> Int? {
        guard let digits = value.prefixMatch(of: /[0-9]+/)?.output else { return nil }
        return positive(digits)
    }

    private static func positive(_ value: Substring) -> Int? {
        guard let number = Int(value), number > 0 else { return nil }
        return number
    }

    private static func member(in info: Substring, driverID: String) -> String? {
        guard let opening = ArchiveHTML.firstCapture(#"<([a-zA-Z][^<>]*)>"#, in: String(info)),
              let id = attribute("id", in: opening), id == driverID || id == "r" + driverID,
              attribute("center", in: opening) == PrimoBestTimesClient.center,
              let member = attribute("member", in: opening),
              member.wholeMatch(of: /[1-9][0-9]{0,17}/) != nil else { return nil }
        return member
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        ArchiveHTML.firstCapture(#"(?i)\s\#(name)\s*=\s*["']([^"']*)["']"#, in: tag)
    }
}
