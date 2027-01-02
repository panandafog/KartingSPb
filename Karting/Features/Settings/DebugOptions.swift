import SwiftUI

/// The gesture reveals the controls. Recording still requires an explicit opt-in.
@MainActor @Observable
final class DebugOptions {
    #if DEBUG
    static let developerBuild = true
    #else
    static let developerBuild = false
    #endif
    static let releasePrefix = "release."

    private let defaults: UserDefaults
    private let developer: Bool
    private let journal: EngineerJournal
    private let prefix: String
    private(set) var visible: Bool
    private(set) var enabled: Bool
    private(set) var sources: Bool
    private(set) var style: LoadingStyle

    init(defaults: UserDefaults = .standard, developer: Bool = DebugOptions.developerBuild, journal: EngineerJournal = .shared) {
        self.defaults = defaults
        self.developer = developer
        self.journal = journal
        // A Release install can replace a developer build without clearing its preferences.
        let prefix = developer ? "" : Self.releasePrefix
        self.prefix = prefix
        let visible = developer || defaults.bool(forKey: prefix + "debugOptionsUnlocked")
        self.visible = visible
        let enabled = visible && defaults.bool(forKey: prefix + "showsDebugOptions")
        self.enabled = enabled
        sources = visible && defaults.bool(forKey: prefix + "showsDataSources")
        style = visible ? LoadingStyle(rawValue: defaults.string(forKey: prefix + LoadingStyle.key) ?? "") ?? .shimmer : .shimmer
        journal.isEnabled = developer || enabled
    }

    var allowsTestDriver: Bool { developer || enabled }
    var loadingStyle: LoadingStyle { developer || enabled ? style : .shimmer }

    func unlock() {
        guard !visible else { return }
        visible = true
        defaults.set(true, forKey: prefix + "debugOptionsUnlocked")
    }

    func setEnabled(_ value: Bool) {
        guard visible else { return }
        enabled = value
        defaults.set(value, forKey: prefix + "showsDebugOptions")
        journal.isEnabled = developer || enabled
    }

    func setSources(_ value: Bool) {
        guard visible else { return }
        sources = value
        defaults.set(value, forKey: prefix + "showsDataSources")
    }

    func setStyle(_ value: LoadingStyle) {
        guard enabled else { return }
        style = value
        defaults.set(value.rawValue, forKey: prefix + LoadingStyle.key)
    }

    func reset() {
        enabled = false
        sources = false
        style = .shimmer
        visible = developer
        journal.isEnabled = developer
        journal.clear()
        clearPreferences(prefix: prefix)
    }

    func clearLocalData() {
        reset()
        let otherPrefix = developer ? Self.releasePrefix : ""
        clearPreferences(prefix: otherPrefix)
        EngineerJournal(defaults: defaults, prefix: otherPrefix).clear()
    }

    private func clearPreferences(prefix: String) {
        for key in ["debugOptionsUnlocked", "showsDebugOptions", "showsDataSources", LoadingStyle.key] {
            defaults.removeObject(forKey: prefix + key)
        }
    }
}

struct VersionTaps {
    private var last: ContinuousClock.Instant?
    private var count = 0

    mutating func register(at now: ContinuousClock.Instant = .now) -> Bool {
        if let last, now < last || now - last > .seconds(1) { count = 0 }
        last = now
        count += 1
        guard count == 10 else { return false }
        self = Self()
        return true
    }
}
