import AppIntents
import Foundation

/// The system runs a LiveActivityIntent in the iPhone app, including for a
/// mirrored control tapped in Control Center on Apple Watch.
struct StartRaceEngineerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Запустить голосового инженера" }
    static var isDiscoverable: Bool { false }

    // Only the app process owns the session. A control never stores an account
    // or a command to execute later on a different club.
    @MainActor static var start: (() async throws -> Void)?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let start = Self.start else { throw StartError.unavailable }
        try await start()
        return .result()
    }

    enum StartError: LocalizedError {
        case unavailable, headphones, audio

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "Проверьте выбранный клуб, вход и настройки инженера на iPhone.")
            case .headphones: String(localized: "Подключите наушники к iPhone.")
            case .audio: String(localized: "Проверьте звук на iPhone.")
            }
        }
    }
}
