import Foundation

struct ApexLiveState {
    private var title = ""
    private var configuration: String?
    private var ranking: LiveRace.Ranking?
    private var phase: LiveRace.Phase = .waiting
    private var progress: LiveRace.Progress?
    private var drivers: [String: LiveDriver] = [:]
    private var cells: [String: Cell] = [:]
    private var lastNewLap: Date?

    private struct Cell {
        let driver: String
        let type: String
    }

    mutating func apply(_ message: String, receivedAt: Date) -> LiveRace {
        for line in message.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { continue }
            let (key, kind, value) = (fields[0], fields[1], fields[2])
            switch key {
            case "init": reset(kind)
            case "title1", "title2":
                if let name = PrimoHTML.value(ArchiveHTML.plainText(value)) { title = name }
            case "track": configuration = PrimoHTML.value(ArchiveHTML.plainText(value))
            case "dyn1", "dyn2": updateProgress(kind: kind, value: value)
            case "grid": applyGrid(value)
            default: updateDriver(key, kind: kind, value: value, receivedAt: receivedAt)
            }
        }
        return LiveRace(name: title, drivers: sortLiveDrivers(Array(drivers.values)), flag: phase,
                        lastNewLap: lastNewLap, progress: progress, ranking: ranking, configuration: configuration)
    }

    private mutating func reset(_ mode: String) {
        self = ApexLiveState()
        guard mode != "n" else { return }
        phase = .snapshot
        ranking = mode == "r" ? .position : .bestLap
    }

    private mutating func updateProgress(kind: String, value: String) {
        let time = value.split(separator: "_", maxSplits: 1).first.map(String.init)
        guard let time else { return }
        let milliseconds = time.contains(".") ? ArchiveTime.milliseconds(time) : Int(time)
        guard let milliseconds, milliseconds >= 0 else { return }
        switch kind {
        case "countdown", "countdown_text": progress = .remainingTime(seconds: milliseconds / 1000)
        case "count": progress = .elapsed(seconds: milliseconds / 1000)
        default: return
        }
        phase = .running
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
        if phase == .waiting && !drivers.isEmpty { phase = .snapshot }
    }

    private mutating func updateDriver(_ key: String, kind: String, value: String, receivedAt: Date) {
        if kind == "#" { drivers[key]?.position = Int(value); return }
        if kind == "*", var driver = drivers[key] {
            driver.lapStartedAt = receivedAt
            lastNewLap = receivedAt
            phase = .running
            if let time = value.contains(".") ? ArchiveTime.milliseconds(value) : Int(value), time > 0 {
                driver.lastLap = time
            }
            drivers[key] = driver
        } else if let cell = cells[key], var driver = drivers[cell.driver] {
            Self.set(cell.type, value: value, on: &driver)
            drivers[cell.driver] = driver
        }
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
