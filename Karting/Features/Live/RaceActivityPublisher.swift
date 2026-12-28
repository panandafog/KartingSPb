import ActivityKit
import KartingCore
import UIKit

extension LiveTimingModel {
    func signal(at now: Date = .now) -> RaceActivityAttributes.ContentState.Status {
        if connection == .reconnecting { return .disconnected }
        guard connection == .connected else { return race == nil ? .waiting : .disconnected }
        guard let race else { return .waiting }
        if race.drivers.isEmpty, race.phase(at: now) == .waiting { return .waiting }
        guard race.hasFreshStandings(receivedAt: lastSnapshotAt, at: now) else { return .stale }
        switch race.phase(at: now) {
        case .finished: return .finished
        case .waiting, .stopped, .paused: return .waiting
        default: return .live
        }
    }
}

extension PersonalRaceMonitor {
    func allowsAutoStart(_ sample: PersonalRace) -> Bool {
        #if DEBUG
        if simulation?.watchTest == true { return false }
        #endif
        return engineer.shouldAutoStart(sample)
    }

    var liveActivity: RaceActivitySnapshot? {
        if let wait = engineer.waitingFor { return waitingActivity(at: wait.scope.track) }
        return (engineer.entry ?? current).map(activityForDriver)
    }

    func waitingActivity(at track: RaceTrack) -> RaceActivitySnapshot {
        RaceActivitySnapshot(waitingAt: track).reporting(board(track).signal())
    }

    func waitingActivityChanged() {
        if let request = engineer.waitingFor {
            publisher.beginWaiting(at: request.scope.track)
        } else if engineer.entry == nil {
            publisher.cancelWaiting()
        }
    }

    func activityForDriver(_ sample: PersonalRace) -> RaceActivitySnapshot {
        let personal = current.map { sample.continuesEngineer(for: $0) } == true
        var showName = engineer.selectedEntry != nil && !personal
        #if DEBUG
        if testPilot != nil && simulation == nil { showName = true }
        #endif
        let model = board(sample.id)
        let now = Date.now
        let signal = model.signal(at: now)
        guard signal == .live else { return RaceActivitySnapshot(sample, showName: showName).reporting(signal) }
        // The engineer may still hold the previous lap. Publish the exact row
        // that passed the identity and freshness checks, including its timestamp.
        guard let latest = model.follow(sample, now: now) else {
            return RaceActivitySnapshot(sample, showName: showName).reporting(.stale)
        }
        return RaceActivitySnapshot(latest, showName: showName)
    }
}

@MainActor
final class RaceActivityPublisher {
    typealias Live = Activity<RaceActivityAttributes>
    private var lastMatch: Date? = .now
    private var requested: RaceActivityAttributes?
    private var dismissed: RaceActivityAttributes?
    private var finished: [String: String] = [:]
    private let defaults: UserDefaults
    private let alerts = WatchRaceAlerts()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for item in Live.activities where Self.running(item) {
            alerts.restore(track: item.attributes.track, previous: item.content.state)
        }
    }

    func claimWatchHaptic(_ race: PersonalRace, now: Date) -> Bool {
        enabled && alerts.claim(RaceActivitySnapshot(race), now: now)
    }

    var enabled: Bool { defaults.object(forKey: PersonalRace.activitySetting) as? Bool ?? true }
    var requestedTrack: RaceTrack? { requested.flatMap { RaceTrack(rawValue: $0.track) } }

    // Request immediately while the app is active. The phone may lock before the next timing poll.
    func beginWaiting(at track: RaceTrack) {
        guard enabled else { return }
        let snapshot = RaceActivitySnapshot(waitingAt: track)
        guard !Live.activities.contains(where: {
            snapshot.canUpdate($0.attributes, previous: $0.content.state)
        }) else { return }
        dismissed = nil
        requested = nil
        _ = request(snapshot)
    }

    func cancelWaiting() {
        Task {
            for item in Live.activities where item.content.state.waiting == true {
                if requested?.matches(item.attributes) == true { requested = nil }
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func isActive(_ race: PersonalRace) -> Bool {
        guard enabled else { return false }
        let snapshot = RaceActivitySnapshot(race)
        return Live.activities.contains { snapshot.canUpdate($0.attributes, previous: $0.content.state) && Self.running($0) }
    }

    func updateInBackground(_ snapshot: RaceActivitySnapshot) async -> Bool {
        guard enabled, !Task.isCancelled, !alreadyFinished(snapshot), await updateExisting(snapshot) else { return false }
        remember(snapshot)
        return true
    }

    private func alreadyFinished(_ snapshot: RaceActivitySnapshot) -> Bool {
        finished[snapshot.attributes.track] == snapshot.attributes.race && snapshot.state.waiting != true
    }

    private func remember(_ snapshot: RaceActivitySnapshot) {
        requested = snapshot.attributes
        if snapshot.state.disconnected != true, snapshot.state.outdated != true { lastMatch = .now }
        if snapshot.state.finished { finished[snapshot.attributes.track] = snapshot.attributes.race }
    }

    func refresh(_ snapshot: RaceActivitySnapshot?, signal: RaceActivityAttributes.ContentState.Status = .waiting,
                 immediately: Bool = false) async {
        if immediately || !enabled {
            for item in Live.activities where Self.running(item) { await item.end(nil, dismissalPolicy: .immediate) }
            requested = nil
            lastMatch = nil
            dismissed = nil
            return
        }
        guard let snapshot else { await missing(signal); return }
        guard !alreadyFinished(snapshot) else { return }
        let attributes = snapshot.attributes
        for item in Live.activities where Self.running(item) && !snapshot.canUpdate(item.attributes, previous: item.content.state) {
            await item.end(nil, dismissalPolicy: .immediate)
        }
        guard !Task.isCancelled, ActivityAuthorizationInfo().areActivitiesEnabled,
              dismissed?.matches(attributes) != true else { return }
        if await updateExisting(snapshot) {
            remember(snapshot)
        } else if let item = request(snapshot) {
            remember(snapshot)
            await publish(snapshot, to: item)
        }
    }

    private func missing(_ signal: RaceActivityAttributes.ContentState.Status) async {
        let age = lastMatch.map { Date.now.timeIntervalSince($0) } ?? .infinity
        let outage = signal == .stale || signal == .disconnected
        for item in Live.activities where Self.running(item) {
            var state = item.content.state
            if state.waiting != true, state.driverName == nil {
                if outage, age < RaceAnnouncements.reconnectGrace {
                    state.disconnected = signal == .disconnected ? true : nil
                    state.outdated = signal == .stale ? true : nil
                    if state != item.content.state {
                        await item.update(state.activityContent)
                    }
                    continue
                }
                if !outage, age <= 20 { continue }
            }
            await item.end(nil, dismissalPolicy: .immediate)
            requested = nil
        }
    }

    // Only the system-invoked LiveActivityIntent can start a card from the background.
    // WatchConnectivity may refresh an existing activity.
    func startFromControl(_ snapshot: RaceActivitySnapshot) async {
        guard enabled, !Task.isCancelled, !alreadyFinished(snapshot) else { return }
        let obsolete = Set(Live.activities.filter {
            Self.running($0) && !snapshot.canUpdate($0.attributes, previous: $0.content.state)
        }.map(\.id))
        if !(await updateInBackground(snapshot)) {
            dismissed = nil
            requested = nil
            guard let item = request(snapshot, fromControl: true) else { return }
            remember(snapshot)
            await publish(snapshot, to: item)
        }
        for item in Live.activities where obsolete.contains(item.id) { await item.end(nil, dismissalPolicy: .immediate) }
    }

    private func request(_ snapshot: RaceActivitySnapshot, fromControl: Bool = false) -> sending Live? {
        guard !Task.isCancelled, enabled, fromControl || UIApplication.shared.applicationState == .active else { return nil }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            EngineerJournal.shared.record("Live Activity: disabled in system settings")
            return nil
        }
        let attributes = snapshot.attributes
        if requested?.matches(attributes) == true {
            // A user-dismissed activity disappears from Activity.activities.
            dismissed = attributes
            return nil
        }
        do {
            let item = try Live.request(attributes: attributes, content: snapshot.state.activityContent, pushType: nil)
            requested = attributes
            EngineerJournal.shared.record("Live Activity: started, waiting=\(snapshot.state.waiting == true)")
            return item
        } catch {
            EngineerJournal.shared.record("Live Activity: request failed \((error as NSError).domain)/\((error as NSError).code)")
            // A transient background refusal should allow a foreground retry.
            if !fromControl { dismissed = attributes }
            return nil
        }
    }

    private nonisolated static func running(_ item: Live) -> Bool {
        item.activityState == .active || item.activityState == .stale
    }

    private func updateExisting(_ snapshot: RaceActivitySnapshot) async -> Bool {
        guard let item = Live.activities.first(where: {
            Self.running($0) && snapshot.canUpdate($0.attributes, previous: $0.content.state)
        }) else { return false }
        await publish(snapshot, to: item)
        return true
    }

    private func publish(_ snapshot: RaceActivitySnapshot, to item: sending Live) async {
        let (state, alert) = alerts.presentation(snapshot, notify: WatchRaceAlerts.needsSystemAlert)
        let content = item.content
        let now = Date.now
        let systemStale = item.activityState == .stale
        EngineerJournal.shared.activity(state, previousStale: systemStale, deadline: content.staleDate, now: now)
        if state.finished {
            await item.end(state.activityContent, dismissalPolicy: .after(state.dismissalDate))
            return
        }
        var previous = content.state
        let expired = systemStale || (content.staleDate ?? .distantPast) <= now
        let renew = expired && state.isCurrent(at: now) && state.outdated != true && state.disconnected != true
        let age = state.updatedAt.timeIntervalSince(previous.updatedAt)
        previous.updatedAt = state.updatedAt
        // A packet on the same lap is enough to recover an expired card. Keep
        // the normal heartbeat for healthy activities and never re-date old data.
        if renew || alert != nil || previous != state || age >= 30 {
            await item.update(state.activityContent, alertConfiguration: alert)
        }
    }
}

extension RaceActivityAttributes {
    func matches(_ other: Self) -> Bool { track == other.track && race == other.race }
}
