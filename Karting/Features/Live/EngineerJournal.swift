import Foundation
import AVFAudio
import UIKit

/// Only local diagnostic events. Never persist provider payloads, names, IDs or spoken text.
@MainActor
final class EngineerJournal {
    static let shared = EngineerJournal(enabled: DebugOptions.developerBuild,
                                        prefix: DebugOptions.developerBuild ? "" : DebugOptions.releasePrefix)

    var isEnabled: Bool {
        didSet {
            if !isEnabled {
                lastBlock = nil
                lastActivityStatus = nil
                lastMonitorTick = nil
            }
        }
    }

    private let defaults: UserDefaults
    private let eventsKey: String
    private let packetKey: String
    private static let capacity = 200
    private var events: [String]
    private var lastBlock: String?
    private var lastActivityStatus: String?
    private var lastMonitorTick: ContinuousClock.Instant?

    init(defaults: UserDefaults = .standard, enabled: Bool = true, prefix: String = "") {
        isEnabled = enabled
        self.defaults = defaults
        eventsKey = prefix + "raceEngineer.events"
        packetKey = prefix + "raceEngineer.lastPacket"
        events = defaults.stringArray(forKey: eventsKey) ?? []
    }

    func clear() {
        events.removeAll()
        lastBlock = nil
        lastActivityStatus = nil
        lastMonitorTick = nil
        defaults.removeObject(forKey: eventsKey)
        defaults.removeObject(forKey: packetKey)
    }

    var report: String {
        let last = defaults.string(forKey: packetKey) ?? "none"
        return (["Race engineer · UTC", "Last observed timing packet: \(last)"] + events).joined(separator: "\n")
    }

    func record(_ event: @autoclosure () -> String, at date: Date = .now) {
        guard isEnabled else { return }
        let timestamp = date.formatted(.iso8601.time(includingFractionalSeconds: true))
        events.append("\(timestamp) \(event().prefix(200))")
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
        defaults.set(events, forKey: eventsKey)
    }

    // Port types only. Bluetooth device names and identifiers can identify the driver.
    func audio(_ event: @autoclosure () -> String) {
        guard isEnabled else { return }
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        let volume = Int((session.outputVolume * 100).rounded())
        let state = UIApplication.shared.applicationState
        let app = state == .active ? "active" : (state == .background ? "background" : "inactive")
        record("\(event()) app=\(app) out=\(ports.isEmpty ? "none" : ports) vol=\(volume)% channels=\(session.outputNumberOfChannels)")
    }

    // The monitor retries on every tick. Keep the start of the outage in the ring.
    func audioBlock(_ reason: @autoclosure () -> String?) {
        guard isEnabled else { return }
        let next = reason()
        guard next != lastBlock else { return }
        lastBlock = next
        if let next { audio("Audio: blocked \(next)") }
    }

    // Measure the local polling loop independently of the timestamps sent by the timing board.
    func monitorTick(ending: Bool = false, now: ContinuousClock.Instant = .now) {
        guard isEnabled else { return }
        defer { lastMonitorTick = ending ? nil : now }
        guard let lastMonitorTick else { return }
        let gap = lastMonitorTick.duration(to: now)
        if gap >= .seconds(10) { audio("Background: monitor gap=\(gap.components.seconds)s") }
    }

    func disconnected(_ error: Error, retry: Int) {
        guard isEnabled else { return }
        let failure = error as NSError
        let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        let detail = cause.map { " cause=\($0.domain)/\($0.code)" } ?? ""
        record("Timing: disconnected \(failure.domain) code=\(failure.code)\(detail), retry in \(retry)s")
    }

    func crossing(_ sample: PersonalRace?, after previous: PersonalRace, announcement: Bool, frequency: Int) {
        guard isEnabled else { return }
        guard let sample, sample.received >= previous.received else { return }
        let driver = sample.driver
        let gap = Int(sample.received.timeIntervalSince(previous.received))
        let changed: Bool
        if let before = previous.driver.laps, let count = driver.laps {
            changed = count > before
        } else if let before = previous.driver.lapStartedAt, let start = driver.lapStartedAt {
            changed = start > before
        } else {
            changed = false
        }
        guard announcement || changed || gap >= 90 else { return }
        let phase = sample.race.phase(at: sample.received)
        let lap = driver.laps.map(String.init) ?? "?"
        record("Timing: \(phase) lap=\(lap) time=\(driver.lastLap != nil) gap=\(gap)s every=\(frequency) announce=\(announcement)")
    }

    // Keep board status separate from the system's verdict on the preceding card.
    func activity(_ state: RaceActivityAttributes.ContentState, previousStale: Bool, deadline: Date?, now: Date) {
        guard isEnabled else { return }
        let lap = state.laps.map(String.init) ?? "-"
        let status = "feed=\(state.status(stale: false, at: now)) previousOSStale=\(previousStale) lap=\(lap)"
        guard lastActivityStatus != status else { return }
        lastActivityStatus = status
        let age = String(format: "%.0fs", now.timeIntervalSince(state.updatedAt))
        let previous = deadline.map { String(format: "%.0fs", $0.timeIntervalSince(now)) } ?? "none"
        record("Live Activity: \(status) age=\(age) previousExpiresIn=\(previous)", at: now)
    }

    func packet(_ date: Date) {
        guard isEnabled else { return }
        defaults.set(date.formatted(.iso8601), forKey: packetKey)
    }
}
