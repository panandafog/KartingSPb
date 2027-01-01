import AVFoundation
import KartingCore
import Testing
@testable import Karting

struct DebugOptionsTests {
    @Test func tenthConsecutiveTapUnlocksOnce() {
        let start = ContinuousClock.now
        var taps = VersionTaps()
        for index in 0..<9 {
            let early = taps.register(at: start + .milliseconds(200 * index))
            #expect(!early)
        }
        let unlocked = taps.register(at: start + .milliseconds(1800))
        #expect(unlocked)
        let extra = taps.register(at: start + .seconds(2))
        #expect(!extra)
    }

    @Test func aPauseStartsANewSequenceWithTheCurrentTap() {
        var taps = VersionTaps()
        let start = ContinuousClock.now
        for index in 0..<9 {
            let early = taps.register(at: start + .milliseconds(100 * index))
            #expect(!early)
        }
        for index in 0..<9 {
            let early = taps.register(at: start + .seconds(2) + .milliseconds(100 * index))
            #expect(!early)
        }
        let unlocked = taps.register(at: start + .milliseconds(2900))
        #expect(unlocked)
    }

    @MainActor @Test func releaseDoesNotInheritDeveloperToolsAndRequiresConsentForTheJournal() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let debugJournal = EngineerJournal(defaults: defaults)
        let debug = DebugOptions(defaults: defaults, developer: true, journal: debugJournal)
        #expect(debug.visible && !debug.enabled && debug.allowsTestDriver)
        debug.setSources(true)
        debug.setEnabled(true)
        debug.setStyle(.track)
        debugJournal.record("developer event")

        let journal = EngineerJournal(defaults: defaults, prefix: DebugOptions.releasePrefix)
        func release() -> DebugOptions { DebugOptions(defaults: defaults, developer: false, journal: journal) }
        let locked = release()
        #expect(!journal.report.contains("developer event"))
        locked.setSources(true)
        locked.setEnabled(true)
        locked.setStyle(.pulse)
        #expect(!locked.visible && !locked.enabled && !locked.sources && !locked.allowsTestDriver)
        #expect(locked.loadingStyle == .shimmer)
        journal.record("before")
        journal.packet(.now)
        #expect(!journal.report.contains("before") && journal.report.contains("packet: none"))

        locked.unlock()
        let options = release()
        #expect(options.visible && !options.enabled && !options.sources && !journal.isEnabled)
        options.setSources(true)
        #expect(!journal.isEnabled && !options.allowsTestDriver)
        options.setEnabled(true)
        options.setStyle(.system)
        journal.record("active event")
        let reopened = release()
        #expect(reopened.visible && reopened.enabled && reopened.sources && reopened.allowsTestDriver)
        #expect(reopened.loadingStyle == .system && journal.report.contains("active event"))
        reopened.setEnabled(false)
        journal.record("after")
        #expect(reopened.loadingStyle == .shimmer && !journal.report.contains("after"))
        #expect(reopened.visible && reopened.sources && !reopened.allowsTestDriver)
        reopened.reset()
        let hidden = release()
        #expect(!hidden.visible && !hidden.enabled && !hidden.sources && !journal.isEnabled)
        #expect(!journal.report.contains("active event"))
        hidden.unlock()
        #expect(!hidden.enabled && !hidden.sources && hidden.style == .shimmer)
        let developer = DebugOptions(defaults: defaults, developer: true, journal: debugJournal)
        #expect(developer.enabled && developer.sources && developer.loadingStyle == .track)
        #expect(EngineerJournal(defaults: defaults).report.contains("developer event"))
        hidden.clearLocalData()
        #expect(!release().visible)
        #expect(!EngineerJournal(defaults: defaults).report.contains("developer event"))
        #expect(!DebugOptions(defaults: defaults, developer: true, journal: debugJournal).enabled)
    }

    @MainActor @Test func disablingToolsDiscardsSimulatedBoardAndBanner() {
        var settings = EngineerSettings()
        settings.enabled = false
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: settings))
        let board = monitor.board(.premium)
        monitor.bannerPreviewTrack = .premium
        monitor.startSimulation(on: .premium)
        #expect(monitor.testPilot != nil && monitor.board(.premium) !== board)
        monitor.stopDiagnostics()
        #expect(monitor.bannerPreviewTrack == nil && monitor.simulation == nil && monitor.testPilot == nil)
        #expect(monitor.board(.premium) === board && monitor.current == nil)
    }

    @MainActor @Test func closingDiagnosticsStopsOnlyTheTestSession() {
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: {},
                                         makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let monitor = PersonalRaceMonitor(engineer: engineer)
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let board = monitor.board(.premium)
        let pilot = LiveDriver(id: "test", position: 1, name: "Test", kart: "17", laps: 3, bestLap: 32005)
        func sample(_ id: String, _ flag: LiveRace.Phase) -> PersonalRace {
            let race = LiveRace(id: id, name: "Test", drivers: [pilot], flag: flag)
            return PersonalRace(scope: scope, driver: pilot, race: race, origin: .activityBox, received: .now)
        }
        board.simulate(sample("previous", .finished))
        monitor.waitForNextHeat(in: scope)
        monitor.stopDiagnostics()
        #expect(engineer.waitingFor == nil)

        monitor.waitForNextHeat(in: scope)
        let current = sample("new", .running)
        board.simulate(current)
        #expect(monitor.startNextHeatIfReady())
        monitor.stopDiagnostics()
        #expect(engineer.entry == nil)
        engineer.start(current, selected: true)
        monitor.stopDiagnostics()
        #expect(engineer.selectedEntry != nil)
        engineer.stop()
    }
}
