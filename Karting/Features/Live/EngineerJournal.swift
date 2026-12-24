import Foundation

/// Only local diagnostic events. Never persist provider payloads, names, IDs or spoken text.
@MainActor
final class EngineerJournal {
    static let shared = EngineerJournal()

    #if DEBUG
    private let defaults: UserDefaults
    private static let eventsKey = "raceEngineer.events"
    private static let packetKey = "raceEngineer.lastPacket"
    private static let capacity = 200
    private var events: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        events = defaults.stringArray(forKey: Self.eventsKey) ?? []
    }

    func clear() {
        events.removeAll()
        defaults.removeObject(forKey: Self.eventsKey)
        defaults.removeObject(forKey: Self.packetKey)
    }

    var report: String {
        let last = defaults.string(forKey: Self.packetKey) ?? "none"
        return (["Race engineer · UTC", "Last observed timing packet: \(last)"] + events).joined(separator: "\n")
    }
    #endif

    func record(_ event: @autoclosure () -> String, at date: Date = .now) {
        #if DEBUG
        events.append("\(date.formatted(.iso8601)) \(event().prefix(160))")
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
        defaults.set(events, forKey: Self.eventsKey)
        #endif
    }

    func packet(_ date: Date) {
        #if DEBUG
        defaults.set(date.formatted(.iso8601), forKey: Self.packetKey)
        #endif
    }
}
