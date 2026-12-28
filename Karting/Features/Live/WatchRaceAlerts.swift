import ActivityKit
import Foundation
import WatchConnectivity

/// Only one of the foreground watch and the system Live Activity may announce a heat.
/// A grid can become a race in the same Activity, so use the heat, not the Activity ID.
@MainActor
final class WatchRaceAlerts {
    private struct Heat: Equatable {
        let track: String
        let id: String
    }

    private var announced: [Heat] = []

    static var needsSystemAlert: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if EngineerAudioSession.silentWatchTest || ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1" { return false }
        #endif
        guard #available(iOS 18, *), WCSession.isSupported() else { return false }
        let watch = WCSession.default
        return watch.activationState == .activated && watch.isPaired && watch.isWatchAppInstalled && !watch.isReachable
    }

    func restore(track: String, previous: RaceActivityAttributes.ContentState) {
        guard previous.detectionAnnounced == true, let heat = previous.heat else { return }
        remember(Heat(track: track, id: heat))
    }

    @discardableResult
    private func remember(_ heat: Heat) -> Bool {
        guard !announced.contains(heat) else { return false }
        announced.append(heat)
        if announced.count > 12 { announced.removeFirst() }
        return true
    }

    func claim(_ snapshot: RaceActivitySnapshot, now: Date = .now) -> Bool {
        guard snapshot.personalDetection, let deadline = snapshot.state.staleDate,
              now < deadline, snapshot.state.updatedAt.timeIntervalSince(now) <= 5 else { return false }
        return remember(Heat(track: snapshot.attributes.track, id: snapshot.attributes.race))
    }

    func presentation(_ snapshot: RaceActivitySnapshot, notify: Bool)
        -> (state: RaceActivityAttributes.ContentState, alert: AlertConfiguration?) {
        let send = notify && claim(snapshot)
        var state = snapshot.state
        let heat = Heat(track: snapshot.attributes.track, id: snapshot.attributes.race)
        if announced.contains(heat) { state.detectionAnnounced = true }
        guard send else { return (state, nil) }
        let club = snapshot.attributes.club
        return (state, AlertConfiguration(title: "Ваш заезд на табло", body: "\(club)", sound: .default))
    }
}
