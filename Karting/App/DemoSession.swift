import KartingCore
import SwiftUI

// Public demo values only. The demo password field is independent of both providers' credentials.
enum DemoLogin {
    static let address = "demo@demo.com"
    static let password = "demo"

    static func isReserved(_ login: String) -> Bool {
        login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == address
    }
}

struct DemoControl: Sendable {
    let active: Bool
    let toggle: @MainActor @Sendable () -> Void

    func name(for track: RaceTrack) -> String { active ? "Demo Club" : track.name }
    func clubName(for track: RaceTrack) -> String { active ? "Demo Club" : track.clubName }
}

private struct DemoKey: EnvironmentKey {
    static let defaultValue = DemoControl(active: false, toggle: {})
}

extension EnvironmentValues {
    var demo: DemoControl {
        get { self[DemoKey.self] }
        set { self[DemoKey.self] = newValue }
    }
}

@MainActor
final class DemoSession {
    let monitor = PersonalRaceMonitor()
    let services: AppServices
    let pilots: PilotLibrary
    let defaults: UserDefaults
    let primo = PrimoSession()
    private static let suite = "com.panandafog.karting.demo"

    init() {
        let circuit = DemoCircuit()
        let account = DemoAccount(circuit: circuit, portraits: Self.avatars())
        services = AppServices(archive: circuit, primoResults: { throw ArchiveError.format }, pilots: circuit,
                               liveTiming: circuit, primoLiveDetails: circuit, activityBoxLiveTiming: circuit,
                               activityBox: circuit, activityBoxAccounts: account, activityBoxKartObservations: circuit,
                               activityBoxObservedRaces: circuit, clearLocalData: {})
        guard let store = UserDefaults(suiteName: Self.suite) else { preconditionFailure("Missing demo defaults") }
        store.removePersistentDomain(forName: Self.suite)
        defaults = store
        pilots = PilotLibrary(defaults: store)
        pilots.setActivityBoxAccount(account.initialProfile, on: DemoCircuit.track)
        for pilot in circuit.pilots {
            let racer = ActivityBoxFavoritePilot(track: DemoCircuit.track, id: String(pilot.reference.id), name: pilot.displayName)
            pilots.link(pilot, with: racer)
            if pilot.reference.id == 2 { pilots.toggleFavorite(racer) }
        }
    }

    func clear() {
        defaults.removePersistentDomain(forName: Self.suite)
    }

    private static func avatars() -> [String: Data] {
        let colors: [UIColor] = [.systemOrange, .systemIndigo, .systemTeal, .systemRed, .systemPurple, .systemPink, .systemBlue, .systemGreen]
        let size = CGSize(width: 192, height: 192)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        var images: [String: Data] = [:]
        for (index, color) in colors.enumerated() {
            images[String(index + 1)] = renderer.pngData { context in
                UIColor(white: 0.1, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                color.setFill()
                let stripe = UIBezierPath()
                stripe.move(to: CGPoint(x: 0, y: 120))
                stripe.addLine(to: CGPoint(x: 192, y: 30))
                stripe.addLine(to: CGPoint(x: 192, y: 192))
                stripe.addLine(to: CGPoint(x: 0, y: 192))
                stripe.fill()
                let text = String(format: "%02d", index + 1) as NSString
                let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 91, weight: .black), .foregroundColor: UIColor.white]
                let bounds = text.size(withAttributes: style)
                text.draw(at: CGPoint(x: (192 - bounds.width) / 2, y: (192 - bounds.height) / 2), withAttributes: style)
            }
        }
        return images
    }
}
