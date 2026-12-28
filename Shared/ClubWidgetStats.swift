import Foundation

/// Shared with the extension. No account IDs, credentials, names or raw protocols.
struct ClubWidgetStats: Codable, Equatable, Sendable {
    static let kind = "ClubStatistics"
    static let paceKind = "ClubPace"
    static let overviewKind = "ClubOverview"
    static let latestKind = "ClubLatest"
    static let consistencyKind = "ClubConsistency"
    static let topKind = "ClubTop"
    static let kinds = [kind, paceKind, overviewKind, latestKind, consistencyKind, topKind]
    static let limit = 8
    static let group = "group.com.panandafog.karting"
    static let key = "selectedClubStats.v1"

    let club: String
    var best: String?
    var races: String?
    var wins: String?
    var laps: String?
    var lastSession = false
    var linked = false

    var podiums: String?
    var lastRank: String?
    // Oldest to newest. Optional for snapshots written by earlier app versions.
    var samples: [Sample]?

    struct Sample: Codable, Equatable, Sendable {
        let milliseconds: Int
        let label: String
        var position: Int?
        var kart: String?

        var time: String { ClubWidgetStats.time(milliseconds) }
    }

    var hasStats: Bool { best != nil || races != nil || wins != nil || laps != nil || !recent.isEmpty }
    var recent: [Sample] { Array((samples ?? []).filter { $0.milliseconds > 0 }.suffix(Self.limit)) }
    var average: String? {
        let values = recent.map { Double($0.milliseconds) }
        guard values.count > 1, let mean = Int(exactly: (values.reduce(0, +) / Double(values.count)).rounded()) else { return nil }
        return Self.time(mean)
    }

    static func time(_ milliseconds: Int) -> String {
        let minutes = milliseconds / 60000
        let seconds = milliseconds / 1000 % 60
        let fraction = milliseconds % 1000
        if minutes > 0 { return String(format: "%d:%02d.%03d", minutes, seconds, fraction) }
        return String(format: "%d.%03d", seconds, fraction)
    }

    static func delta(_ difference: Int) -> String {
        let sign = difference < 0 ? "−" : difference > 0 ? "+" : ""
        return sign + String(format: "%.3f", abs(Double(difference)) / 1000)
    }

    static func read(from defaults: UserDefaults? = UserDefaults(suiteName: group)) -> Self? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func save(_ value: Self?, to defaults: UserDefaults? = UserDefaults(suiteName: group)) -> Bool {
        guard let defaults, read(from: defaults) != value else { return false }
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
        return true
    }
}

extension ClubWidgetStats {
    var fastestThree: [Sample] {
        // Most recent first for identical times.
        Array(recent.reversed().sorted { $0.milliseconds < $1.milliseconds }.prefix(3))
    }

    var timeRange: ClosedRange<Int>? {
        let times = recent.map(\.milliseconds)
        guard times.count > 1, let low = times.min(), let high = times.max() else { return nil }
        return low ... high
    }
}
