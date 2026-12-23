import KartingCore
import Foundation

struct ApexLiveState {
    private var title = ""
    private var configuration: String?
    private var ranking: LiveRace.Ranking?
    private var phase: LiveRace.Phase = .waiting
    private var progress: LiveRace.Progress?
    private var clockKey: String?
    private var progressObservedAt: Date?
    private var raceID: String?
    private var drivers: [String: LiveDriver] = [:]
    private var cells: [String: Cell] = [:]
    private var lastNewLap: Date?

    private struct Cell {
        let driver: String
        let type: String
    }

    mutating func apply(_ message: String, receivedAt: Date) -> LiveRace? {
        var recognized = false
        for line in message.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { continue }
            let (key, kind) = (fields[0], fields[1])
            let value = fields.count == 3 ? fields[2] : ""
            switch key {
            case "init" where !kind.isEmpty:
                reset(kind)
                recognized = true
            case "title1", "title2":
                if let name = PrimoHTML.value(ArchiveHTML.plainText(value)) {
                    title = name
                    recognized = true
                }
            case "track":
                configuration = PrimoHTML.value(ArchiveHTML.plainText(value))
                recognized = true
            case "dyn1", "dyn2":
                if updateProgress(key: key, kind: kind, value: value, receivedAt: receivedAt) { recognized = true }
            case "grid":
                applyGrid(value)
                recognized = true
            default:
                if updateDriver(key, kind: kind, value: value, receivedAt: receivedAt) { recognized = true }
            }
        }
        guard recognized else { return nil }
        return LiveRace(id: raceID, name: title, drivers: sortLiveDrivers(Array(drivers.values)), flag: phase, lastNewLap: lastNewLap,
                        progress: progress, progressObservedAt: progressObservedAt, ranking: ranking, configuration: configuration)
    }

    private mutating func reset(_ mode: String) {
        self = ApexLiveState()
        guard mode != "n" else { return }
        raceID = UUID().uuidString
        phase = .snapshot
        ranking = mode == "r" ? .position : .bestLap
    }

    private mutating func updateProgress(key: String, kind: String, value: String, receivedAt: Date) -> Bool {
        if kind == "text", clockKey == key {
            progress = nil
            progressObservedAt = nil
            clockKey = nil
            return true
        }
        let time = value.split(separator: "_", maxSplits: 1).first.map(String.init)
        guard let time else { return false }
        let milliseconds = time.contains(".") ? ArchiveTime.milliseconds(time) : Int(time)
        guard let milliseconds, milliseconds >= 0 else { return false }
        switch kind {
        case "countdown", "countdown_text": progress = .remainingTime(seconds: milliseconds / 1000)
        case "count": progress = .elapsed(seconds: milliseconds / 1000)
        default: return false
        }
        clockKey = key
        progressObservedAt = receivedAt
        phase = .running
        return true
    }

    private mutating func applyGrid(_ html: String) {
        let tableRows = ArchiveHTML.matches(#"(?is)<tr\b([^>]*)>(.*?)</tr>"#, in: html)
        var columns: [String] = []
        var updated: [String: LiveDriver] = [:]
        var updatedCells: [String: Cell] = [:]
        for row in tableRows {
            guard let attributes = ArchiveHTML.group(1, of: row, in: html),
                  let contents = ArchiveHTML.group(2, of: row, in: html) else { continue }
            let columnsAndValues = ArchiveHTML.matches(#"(?is)<t[dh]\b([^>]*)>(.*?)</t[dh]>"#, in: contents)
            let rowCells = columnsAndValues.map { cell in
                (Self.attribute("data-type", in: ArchiveHTML.group(1, of: cell, in: contents) ?? ""),
                 Self.attribute("data-id", in: ArchiveHTML.group(1, of: cell, in: contents) ?? ""),
                 ArchiveHTML.group(2, of: cell, in: contents) ?? "")
            }
            guard let id = Self.attribute("data-id", in: attributes), !id.isEmpty,
                  let position = Self.attribute("data-pos", in: attributes).flatMap(Int.init), position > 0 else {
                columns = rowCells.map { type, _, content in
                    let label = ArchiveHTML.plainText(content).lowercased()
                    return ["laps", "tours", "круги"].contains(label) ? "laps" : type ?? ""
                }
                continue
            }
            var driver = LiveDriver(id: id, position: position)
            driver.lapStartedAt = drivers[id]?.lapStartedAt
            for (index, cell) in rowCells.enumerated() {
                let type = cell.0 ?? (columns.indices.contains(index) ? columns[index] : "")
                Self.set(type, value: cell.2, on: &driver)
                if let cellID = cell.1 { updatedCells[cellID] = Cell(driver: id, type: type) }
            }
            updated[id] = driver
        }
        drivers = updated
        cells = updatedCells
        if !drivers.isEmpty, raceID == nil { raceID = UUID().uuidString }
        if phase == .waiting && !drivers.isEmpty { phase = .snapshot }
    }

    private mutating func updateDriver(_ key: String, kind: String, value: String, receivedAt: Date) -> Bool {
        if kind == "#" {
            guard let position = Int(value), position > 0, drivers[key] != nil else { return false }
            drivers[key]?.position = position
            return true
        }
        if kind == "*", var driver = drivers[key] {
            recordPassing(for: &driver, receivedAt: receivedAt)
            if let time = value.contains(".") ? ArchiveTime.milliseconds(value) : Int(value), time > 0 {
                driver.lastLap = time
            }
            drivers[key] = driver
            return true
        }
        guard let cell = cells[key], var driver = drivers[cell.driver] else { return false }
        let previousLapCount = driver.laps
        Self.set(cell.type, value: value, on: &driver)
        if let previousLapCount, let lapCount = driver.laps, lapCount > previousLapCount {
            recordPassing(for: &driver, receivedAt: receivedAt)
        }
        drivers[cell.driver] = driver
        return true
    }

    private mutating func recordPassing(for driver: inout LiveDriver, receivedAt: Date) {
        driver.lapStartedAt = receivedAt
        lastNewLap = receivedAt
        phase = .running
    }

    private static func set(_ type: String, value: String, on driver: inout LiveDriver) {
        let text = PrimoHTML.value(ArchiveHTML.plainText(value))
        switch type {
        case "rk": driver.position = text.flatMap(Int.init) ?? driver.position
        case "dr": driver.name = text
        case "no": driver.kart = text
        case "lap", "laps", "lps", "nlp": driver.laps = text.flatMap(Int.init)
        case "llp": driver.lastLap = ArchiveTime.milliseconds(text)
        case "blp": driver.bestLap = ArchiveTime.milliseconds(text)
        case "gap": driver.leaderGap = gap(text)
        case "int": driver.interval = gap(text)
        default: break
        }
    }

    private static func gap(_ text: String?) -> LiveGap? {
        guard let text else { return nil }
        if let count = ArchiveHTML.firstCapture(#"(?i)^\+?(\d+)\s+laps?$"#, in: text).flatMap(Int.init) { return .laps(count) }
        return ArchiveTime.milliseconds(String(text.drop(while: { $0 == "+" }))).map(LiveGap.milliseconds)
    }

    private static func attribute(_ name: String, in html: String) -> String? {
        ArchiveHTML.firstCapture("(?i)\\b\(name)=['\"]([^'\"]*)['\"]", in: html)
    }

    static func diagnosticShape(_ message: String) -> String {
        let lines = message.split(whereSeparator: \.isNewline)
        var counts: [String: Int] = [:]
        var columns: Set<String> = []
        for line in lines.prefix(1_000) {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let kind: String
            switch parts[0] {
            case "init": kind = ["r", "n"].contains(parts[1]) ? "init/\(parts[1])" : "init/other"
            case "dyn1", "dyn2":
                kind = ["count", "countdown", "countdown_text", "text"].contains(parts[1]) ? "timer/\(parts[1])" : "timer/other"
            case "grid":
                kind = "grid"
                if parts.count == 3, let firstRow = ArchiveHTML.firstCapture(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, in: String(parts[2])) {
                    for field in ArchiveHTML.matches(#"(?i)\bdata-type=[\"']([a-z0-9_]{1,12})[\"']"#, in: firstRow) {
                        if let column = ArchiveHTML.group(1, of: field, in: firstRow) { columns.insert(column) }
                    }
                }
            default:
                switch parts[1] {
                case "#": kind = "position"
                case "*": kind = "passing"
                default: kind = "cell/other"
                }
            }
            counts[kind, default: 0] += 1
        }
        let records = counts.keys.sorted().map { "\($0)=\(counts[$0, default: 0])" }.joined(separator: ", ")
        return "bytes=\(message.utf8.count) records=[\(records)] columns=[\(columns.sorted().prefix(24).joined(separator: ","))]"
    }
}

struct ApexLivePolling {
    private var start = Date.now
    private var index = 0
    private var initial = 0
    private var counter = 0
    private let client = Int.random(in: 1...999_999_999)

    mutating func nextURL(at now: Date) -> URL {
        var url = URL(string: "https://live-data.apex-timing.com/live-timing/commonv2/functions/live_ajax.php")!
        let values = ["version": "1.0.0", "port": "8304", "init": String(initial), "index": String(index),
                      "counter": String(counter), "duration": String(max(0, Int(now.timeIntervalSince(start) * 1000))),
                      "id": String(client), "ignored": "0"]
        url.append(queryItems: values.map { .init(name: $0.key, value: $0.value) })
        counter += 1
        return url
    }

    mutating func payload(from response: String) throws -> String? {
        guard !response.isEmpty else { return nil }
        let parts = response.split(separator: "@", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let initial = Int(parts[0]), let index = Int(parts[1]) else { throw ArchiveError.format }
        if parts[2] == "REFRESH_BROWSER" {
            self.initial = 0
            self.index = 0
            counter = 0
            start = .now
            return "init|n|"
        }
        self.initial = initial
        self.index = index
        return String(parts[2])
    }
}
