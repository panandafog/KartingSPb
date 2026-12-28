import AVFoundation
import KartingCore
import Foundation
import Testing
@testable import Karting

struct RaceReliabilityTests {
    @MainActor @Test func repeatedHeatNamesCannotReusePilotSelectionsOrPendingPortraits() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(lap: Int, after previous: LiveRace?) -> PersonalRace {
            let row = LiveDriver(id: "1", name: "Pilot", kart: "5", laps: lap, bestLap: 32_000)
            let received = start.addingTimeInterval(previous == nil ? 0 : 30)
            var race = LiveRace(id: "0:Rental", name: "Rental", drivers: [row], flag: .running, rankingSlot: start)
            race.identifySession(after: previous, at: received)
            return PersonalRace(scope: sample(row).scope, driver: row, race: race, origin: .activityBox, received: received)
        }
        func pilot(_ entry: PersonalRace, track: RaceTrack = .premium) throws -> ActivityBoxLivePilot {
            let destination = entry.driver.pilotDestination(on: track, origin: .activityBox, sessionKey: entry.race.sessionKey)
            guard case .activityBoxPilot(let pilot) = destination else { throw ArchiveError.format }
            return pilot
        }
        let first = entry(lap: 4, after: nil)
        let second = entry(lap: 1, after: first.race)
        let selected = try pilot(first)
        #expect(selected.belongs(to: first.race, on: .premium))
        #expect(!selected.belongs(to: second.race, on: .premium))
        #expect(!selected.belongs(to: first.race, on: .revo))
        #expect(try selected.favoriteKey != pilot(second).favoriteKey)
        #expect(try selected.favoriteKey != pilot(first, track: .revo).favoriteKey)
        #if DEBUG
        let model = LiveTimingModel()
        model.simulate(first)
        let prior = try #require(model.portraitRequest)
        model.simulate(second)
        #expect(model.portraitRequest != prior)
        #endif
    }

    private struct PollOnly: HTTPTransport, WebSocketTransport, WebSocketConnection {
        let response: String
        func data(for request: URLRequest, retry: Bool) async throws -> Data { Data(response.utf8) }
        func connect(to request: URLRequest) -> any WebSocketConnection { self }
        func send(_ text: String) async throws {}
        func receive() async throws -> SocketMessage { throw URLError(.cannotConnectToHost) }
        func keepAlive() async throws { try await Task.sleep(for: .seconds(30)) }
        func close() {}
    }

    @MainActor @Test(arguments: ["", "1@42@"])
    func emptyPollingResponseConfirmsTransportButNotStandings(_ response: String) async throws {
        let transport = PollOnly(response: response)
        let source = LiveTimingClient(http: transport, webSocket: transport)
        let model = LiveTimingModel()
        let scope = LiveTimingModel.Scope(track: .primo, api: .standard, signedIntoActivityBox: false)
        let audio = EngineerAudioSession(outputPorts: { [] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let watch = Task { await model.watch(scope: scope, source: source, engineer: engineer) }
        defer { watch.cancel() }
        for _ in 0..<150 where model.lastPacketAt == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.hasRecentTiming)
        #expect(model.lastSnapshotAt == nil && model.race == nil)
        #expect(model.signal() == .waiting)
        #expect(model.engineerEntries().isEmpty)
    }

    private struct Heartbeats: LiveTimingSource {
        let start: Date
        let race: LiveRace
        let reconnect: Bool

        func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
            try await onEvent(.connected(.activityBox))
            try await onEvent(.update(receivedAt: start, race: race))
            if reconnect { try await onEvent(.connected(.activityBox)) }
            try await onEvent(.update(receivedAt: start.addingTimeInterval(95), race: nil))
            try await onEvent(.update(receivedAt: start.addingTimeInterval(90), race: LiveRace(id: "old", name: "", drivers: [])))
            try await Task.sleep(for: .seconds(30))
        }
    }

    @MainActor @Test(arguments: [false, true])
    func heartbeatCannotRestoreOldStandings(reconnect: Bool) async throws {
        let model = LiveTimingModel()
        let now = Date.now
        let entry = sample(driver)
        var timed = entry.race
        timed.progress = .remainingTime(seconds: 300)
        timed.progressObservedAt = now.addingTimeInterval(-95)
        let source = Heartbeats(start: now.addingTimeInterval(-95), race: timed, reconnect: reconnect)
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let watch = Task { await model.watch(scope: entry.scope, source: source, engineer: engineer) }
        defer { watch.cancel() }
        for _ in 0..<150 where model.lastPacketAt != now { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.hasRecentTiming)
        #expect(model.race?.id == "12")
        #expect(model.lastSnapshotAt == (reconnect ? nil : source.start))
        #expect(model.signal(at: now) == .stale)
        #expect(model.displayedProgress(at: now) == (reconnect ? nil : .remainingTime(seconds: 300)))
        #expect(model.follow(entry, now: now) == nil)
        #expect(model.engineerEntries(now: now).isEmpty)
    }

    @MainActor @Test(arguments: [LiveRace.Phase.running, .waiting, .paused, .finished, .stopped])
    func onlyARunningBoardRetriesWhenStandingsStopChanging(_ phase: LiveRace.Phase) async throws {
        let model = LiveTimingModel()
        let time = Date.now.addingTimeInterval(1)
        let entry = sample(driver, flag: phase)
        let source = Heartbeats(start: time, race: entry.race, reconnect: false)
        let audio = EngineerAudioSession(outputPorts: { [] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let watch = Task { await model.watch(scope: entry.scope, source: source, engineer: engineer) }
        defer { watch.cancel() }
        let packet = time.addingTimeInterval(95)
        for _ in 0..<150 where model.lastPacketAt != packet { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.lastPacketAt == packet)
        model.recoverSilentFeed(now: packet)
        #expect(model.connection == (phase == .running ? .reconnecting : .connected))
    }

    private struct ReconnectingFeed: LiveTimingSource {
        let start: Date
        let race: LiveRace

        func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
            for offset in [0.0, 35, 70] {
                try await onEvent(.connected(.activityBox))
                try await onEvent(.update(receivedAt: start.addingTimeInterval(offset), race: race))
            }
            try await Task.sleep(for: .seconds(30))
        }
    }

    @MainActor @Test func repeatedShortReconnectsCannotRenewAnOldLap() async throws {
        let model = LiveTimingModel()
        let entry = sample(driver)
        let start = Date.now.addingTimeInterval(-70)
        let source = ReconnectingFeed(start: start, race: entry.race)
        let audio = EngineerAudioSession(outputPorts: { [] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let watch = Task { await model.watch(scope: entry.scope, source: source, engineer: engineer) }
        defer { watch.cancel() }
        let latest = start.addingTimeInterval(70)
        for _ in 0..<150 where model.lastPacketAt != latest { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.lastPacketAt == latest)
        #expect(model.signal(at: latest) == .live)
        #expect(model.signal(at: start.addingTimeInterval(95)) == .stale)
        #expect(model.engineerEntries(now: start.addingTimeInterval(95)).isEmpty)
    }

    private actor FrozenFeed: LiveTimingSource {
        let start = Date.now.addingTimeInterval(1)
        private(set) var attempts = 0
        private var publishLap = false

        func advance() { publishLap = true }

        func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
            attempts += 1
            try await onEvent(.connected(.activityBox))
            let first = attempts == 1
            let stamp = start.addingTimeInterval(first ? 0 : 96)
            // Locally estimated timestamps disappear on a new socket even when
            // the actual standings have not moved.
            var row = LiveDriver(id: "1", kart: "5", laps: 3, lastLap: 32_000, lapStartedAt: first ? start : nil)
            let race = LiveRace(id: "12", name: "Heat", drivers: [row], flag: .running, lastNewLap: first ? start : nil)
            try await onEvent(.update(receivedAt: stamp, race: race))
            try await onEvent(.update(receivedAt: stamp.addingTimeInterval(95), race: nil))
            while !publishLap { try await Task.sleep(for: .milliseconds(10)) }
            row.laps = 4
            let next = LiveRace(id: "12", name: "Heat", drivers: [row], flag: .running)
            try await onEvent(.update(receivedAt: stamp.addingTimeInterval(96), race: next))
            try await Task.sleep(for: .seconds(30))
        }
    }

    @MainActor @Test func reconnectingCannotRefreshAnIdenticalRaceOrKeepRetryingIt() async throws {
        let model = LiveTimingModel()
        let source = FrozenFeed()
        let entry = sample(driver)
        let audio = EngineerAudioSession(outputPorts: { [] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let watch = Task { await model.watch(scope: entry.scope, source: source, engineer: engineer) }
        defer { watch.cancel() }
        let initial = source.start.addingTimeInterval(95)
        for _ in 0..<150 where model.lastPacketAt != initial { try await Task.sleep(for: .milliseconds(10)) }
        model.recoverSilentFeed(now: initial, runningOnly: true)
        let repeated = source.start.addingTimeInterval(191)
        for _ in 0..<250 where model.lastPacketAt != repeated { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.lastPacketAt == repeated)
        #expect(model.lastSnapshotAt == nil)
        model.recoverSilentFeed(now: repeated, runningOnly: true)
        try #require(model.connection == .connected)
        await source.advance()
        for _ in 0..<150 where model.race?.drivers.first?.laps != 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.race?.drivers.first?.laps == 4)
        #expect(model.signal(at: repeated.addingTimeInterval(1)) == .live)
        #expect(await source.attempts == 2)
    }

    @Test func legacyActivityDecodingAndSignalPriority() throws {
        let old = Data(#"{"kart":"17","position":2,"finished":false,"updatedAt":100}"#.utf8)
        let state = try JSONDecoder().decode(RaceActivityAttributes.ContentState.self, from: old)
        #expect(state.status(stale: false) == .live)
        #expect(state.staleDate == state.updatedAt.addingTimeInterval(90))
        let wait = RaceActivitySnapshot(waitingAt: .drive)
        #expect(wait.state.status(stale: false) == .waiting)
        let lost = wait.reporting(.disconnected)
        #expect(lost.state.status(stale: true) == .disconnected)
        #expect(lost.state.updatedAt == wait.state.updatedAt)
        #expect(lost.reporting(.live).state.status(stale: false) == .waiting)
        let finish = RaceActivitySnapshot(sample(driver, flag: .finished))
        #expect(finish.reporting(.stale).state.status(stale: true) == .finished)
        #expect(!finish.canUpdate(wait.attributes, previous: RaceActivitySnapshot(sample(driver, heat: "other")).state))
    }

    @Test func silentBaselineAfterAnExtendedGap() {
        var settings = EngineerSettings()
        settings.language = "en"
        settings.calls = [.positionChange, .yellow]
        let stamp = Date(timeIntervalSinceReferenceDate: 100)
        func at(_ seconds: Double, laps: Int, position: Int) -> PersonalRace {
            var row = driver
            row.laps = laps
            row.position = position
            let entry = sample(row)
            return PersonalRace(scope: entry.scope, driver: row, race: entry.race, origin: entry.origin,
                                received: stamp.addingTimeInterval(seconds))
        }
        var events = RaceAnnouncements()
        events.start(at(0, laps: 6, position: 5), settings: settings)
        #expect(events.next(nil, settings: settings, now: stamp.addingTimeInterval(20)) == nil)
        #expect(events.next(at(95, laps: 9, position: 2), settings: settings) == nil)
        let next = events.next(at(105, laps: 10, position: 3), settings: settings)
        #expect(next?.contains("Minus 1") == true)
        #expect(events.next(nil, settings: settings, now: stamp.addingTimeInterval(225)) == nil)
        #expect(events.entry == nil)
    }

    @MainActor @Test func activityCanBeDisabledWithoutDisablingTheEngineer() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let publisher = RaceActivityPublisher(defaults: defaults)
        #expect(publisher.enabled)
        defaults.set(false, forKey: PersonalRace.activitySetting)
        #expect(!publisher.enabled)
        publisher.beginWaiting(at: .premium)
        #expect(publisher.requestedTrack == nil)
        #expect(EngineerSettings().enabled)
        defaults.removeObject(forKey: PersonalRace.activitySetting)
        #expect(publisher.enabled)
    }

    @Test func legacyMixAndOptionalBluetoothRestriction() throws {
        var settings = EngineerSettings()
        settings.rate = 0.41
        let encoded = try JSONEncoder().encode(settings)
        let legacy = try JSONDecoder().decode(EngineerSettings.self, from: encoded)
        #expect(legacy.rate == 0.41 && legacy.calls.isEmpty && !legacy.delta && !legacy.records)
        #expect(legacy.permits([.bluetoothA2DP], bluetoothIDs: ["earbuds"]))
        settings.trustedBluetoothID = "earbuds"
        #expect(settings.permits([.headphones], bluetoothIDs: []))
        #expect(settings.permits([.bluetoothA2DP], bluetoothIDs: ["earbuds"]))
        #expect(!settings.permits([.bluetoothA2DP], bluetoothIDs: ["car"]))
        #expect(!settings.permits([.bluetoothLE], bluetoothIDs: []))
        #expect(!settings.permits([.headphones, .builtInSpeaker], bluetoothIDs: []))
        #expect(!settings.permits([], bluetoothIDs: []))
        settings.headphonesOnly = false
        #expect(settings.permits([.builtInSpeaker], bluetoothIDs: []))
    }

    @Test(arguments: ["en", "ru"])
    func preparedClipsCoverOptionalCallsAndPassesSinceLastCue(language: String) throws {
        var settings = EngineerSettings()
        settings.language = language
        settings.frequency = 2
        settings.calls = [.positionChange, .ahead, .behind, .bestDelta, .yellow]
        var row = driver
        row.position = 4
        var events = RaceAnnouncements()
        events.start(sample(row), settings: settings)
        row.laps = 7
        row.position = 3
        #expect(events.next(sample(row), settings: settings) == nil)
        row.position = 2
        row.laps = 8
        row.lastLap = 32_205
        let next = events.next(sample(row), settings: settings)
        let message = try #require(next)
        #expect(message.contains(language == "en" ? "Plus 2" : "Плюс две позиции"))
        let phrases = EngineerPhrases(settings: settings)
        let clips = Dictionary(uniqueKeysWithValues: phrases.essentialVocabulary.map { ($0, EngineerClip(rate: 1_000, samples: [1])) })
        let lap = try #require(phrases.lap(row, previous: nil, record: false, remaining: 1, oldPosition: 1, ahead: 700, behind: 1400))
        #expect(EngineerClip.assemble(phrases.yellow + ". " + lap, from: clips) != nil)
        #expect(EngineerClip.assemble(message, from: clips) != nil)
    }
    private let driver = LiveDriver(id: "71", position: 2, name: "Alex", kart: "9", laps: 6,
                                    bestLap: 32005, activityBoxPersonID: "123")

    private func sample(_ row: LiveDriver, heat: String = "12", flag: LiveRace.Phase = .running) -> PersonalRace {
        let board = LiveRace(id: heat, name: "Heat", drivers: [row], flag: flag)
        return PersonalRace(scope: .init(track: .premium, api: .activityBox, signedIntoActivityBox: true),
                            driver: row, race: board, origin: .activityBox, received: .now)
    }

    @Test func activityLinksOpenOnlyKnownClubs() throws {
        for club in RaceTrack.allCases {
            let attributes = RaceActivityAttributes(club: club.clubName, track: club.rawValue, race: "12")
            let url = try #require(attributes.liveURL)
            #expect(RaceTrack.liveDestination(url) == club)
        }
        for path in ["kartingspb://live/missing", "kartingspb://live/drive/extra", "https://live/drive", "kartingspb://login/drive",
                     "kartingspb://live/drive?club=primo", "kartingspb://live/drive#tab", "kartingspb://x@live/drive",
                     "kartingspb://live:12/drive", "kartingspb://live/%64rive", "kartingspb://live/drive/"] {
            let url = try #require(URL(string: path))
            #expect(RaceTrack.liveDestination(url) == nil)
        }
    }

    @Test func onlyTheCurrentLapDeadlineCanExpireFreshTiming() throws {
        let fresh = RaceActivitySnapshot(sample(driver), showName: true)
        let state = fresh.state
        let expiry = try #require(state.staleDate)
        #expect(state.status(stale: true, at: state.updatedAt) == .live)
        #expect(state.status(stale: true, at: expiry.addingTimeInterval(-0.1)) == .live)
        #expect(state.status(stale: true, at: expiry) == .stale)
        #expect(fresh.reporting(.stale).state.status(stale: false, at: state.updatedAt) == .stale)
        #expect(fresh.reporting(.disconnected).state.status(stale: true, at: state.updatedAt) == .disconnected)
        let waiting = RaceActivitySnapshot(waitingAt: .revo).state
        #expect(waiting.status(stale: true, at: waiting.updatedAt) == .waiting)
        #expect(waiting.status(stale: true, at: waiting.updatedAt.addingTimeInterval(91)) == .stale)
        var next = state
        next.updatedAt = expiry.addingTimeInterval(-1)
        #expect(next.status(stale: true, at: expiry) == .live)
    }

    @Test func finishOutranksNetworkStateAndHasFixedRetention() {
        var state = sample(driver).state
        #expect(state.status(stale: false) == .live)
        #expect(state.status(stale: true, at: state.updatedAt.addingTimeInterval(91)) == .stale)
        state.disconnected = true
        #expect(state.status(stale: true) == .disconnected)
        let finish = sample(driver, flag: .finished).state
        #expect(finish.status(stale: true) == .finished)
        #expect(finish.staleDate == nil)
        #expect(finish.dismissalDate.timeIntervalSince(finish.updatedAt) == 300)
    }

    @Test func spokenTimeRoundingKeepsZerosAndCarriesIntoTheNextSecond() {
        let cases: [(EngineerTimeFormat.Precision, Int, String, String, String)] = [
            (.seconds, 32_499, "32", "32", "33"),
            (.seconds, 32_500, "32", "33", "33"),
            (.tenths, 32_049, "32.0", "32.0", "32.1"),
            (.tenths, 32_050, "32.0", "32.1", "32.1"),
            (.hundredths, 32_844, "32.84", "32.84", "32.85"),
            (.hundredths, 32_845, "32.84", "32.85", "32.85"),
            (.hundredths, 59_999, "59.99", "60.00", "60.00"),
            (.thousandths, 32_005, "32.005", "32.005", "32.005")
        ]
        for (precision, time, down, nearest, up) in cases {
            #expect(EngineerTimeFormat(precision: precision, rounding: .down).text(time) == down)
            #expect(EngineerTimeFormat(precision: precision, rounding: .nearest).text(time) == nearest)
            #expect(EngineerTimeFormat(precision: precision, rounding: .up).text(time) == up)
        }
        for precision in EngineerTimeFormat.Precision.allCases {
            let up = EngineerTimeFormat(precision: precision, rounding: .up)
            #expect(up.text(32_000) == EngineerTimeFormat(precision: precision, rounding: .down).text(32_000))
            #expect(up.text(0) == nil && up.text(-1) == nil)
        }
    }

    @Test func spokenGapsUseRawDifferencesAndSkipRoundedZero() throws {
        var settings = EngineerSettings()
        settings.language = "en"
        settings.delta = true
        settings.calls = [.bestDelta, .ahead, .behind]
        var row = driver
        row.lastLap = 32_049
        row.bestLap = 32_048
        func lap() -> String? {
            EngineerPhrases(settings: settings).lap(row, previous: 32_051, record: false, remaining: nil, ahead: 1, behind: 90)
        }
        settings.timeFormat = .init(precision: .tenths, rounding: .nearest)
        #expect(lap() == "Position 2. 32 point 0. Gap behind 0 point 1.")
        settings.timeFormat.rounding = .down
        #expect(lap() == "Position 2. 32 point 0.")
        settings.timeFormat.rounding = .up
        #expect(lap() == "Position 2. 32 point 1. Faster by 0 point 1. Off your best by 0 point 1. Gap ahead 0 point 1. Gap behind 0 point 1.")
        settings.timeFormat.precision = .thousandths
        let exact = try #require(lap())
        #expect(exact.contains("Faster by 0 point 0 0 2. Off your best by 0 point 0 0 1."))
        #expect(exact.contains("Gap ahead 0 point 0 0 1. Gap behind 0 point 0 9 0."))
        settings.timeFormat = .init(precision: .seconds, rounding: .down)
        #expect(EngineerPhrases(settings: settings).finish(row) == "Finish. Position 2. Best lap 32.")
        settings.lapTime = false
        settings.position = false
        #expect(lap() == nil)
    }

    @Test func changingRussianStyleBetweenLapsKeepsComparisonsAndDoesNotReplayLaps() {
        var settings = EngineerSettings()
        settings.language = "ru"
        settings.timeFormat.precision = .hundredths
        settings.delta = true
        var row = driver
        row.position = 3
        row.lastLap = 33_060
        var events = RaceAnnouncements()
        events.start(sample(row), settings: settings)
        settings.russianStyle = .team
        row.laps = 7
        row.lastLap = 32_850
        #expect(events.next(sample(row), settings: settings) ==
                "Идём третьими. Тридцать два и восемьдесят пять. Сняли двадцать одну сотую.")
        settings.russianStyle = .timeFirst
        #expect(events.next(sample(row), settings: settings) == nil)
        row.lastLap = 33_060
        row.laps = 8
        #expect(events.next(sample(row), settings: settings) ==
                "Тридцать три, ноль шесть. Плюс двадцать одна сотая. Третье место.")
    }

    @Test func voicePrecisionCanChangeDuringARaceWithoutLosingTheBaseline() throws {
        var settings = EngineerSettings()
        settings.language = "ru"
        settings.delta = true
        var events = RaceAnnouncements()
        var row = driver
        row.lastLap = 32_005
        events.start(sample(row), settings: settings)
        settings.timeFormat = .init(precision: .thousandths, rounding: .up)
        row.laps = 7
        row.lastLap = 32_006
        let crossing = events.next(sample(row), settings: settings)
        #expect(crossing == "Второе место. Тридцать две секунды и шесть тысячных. На одну тысячную медленнее.")
        settings.timeFormat.precision = .tenths
        #expect(events.next(sample(row), settings: settings) == nil)
        let finish = events.next(sample(row, flag: .finished), settings: settings)
        #expect(finish == "Финиш. Второе место. Лучший круг тридцать две и одна.")
    }

    @Test func spokenTimeSettingsUpgradeAndRoundTrip() throws {
        var settings = EngineerSettings()
        settings.frequency = 3
        settings.automaticStart = false
        settings.calls = [.ahead, .behind]
        let oldData = try JSONEncoder().encode(settings)
        var upgraded = try JSONDecoder().decode(EngineerSettings.self, from: oldData)
        #expect(upgraded.timeFormat == EngineerTimeFormat(precision: .tenths, rounding: .nearest))
        #expect(!upgraded.automaticStart && upgraded.frequency == 3 && upgraded.calls == settings.calls)
        upgraded.timeFormat.rounding = .up
        upgraded.timeFormat.precision = .thousandths
        let saved = try JSONEncoder().encode(upgraded)
        var restored = try JSONDecoder().decode(EngineerSettings.self, from: saved)
        #expect(restored == upgraded)
        restored.timeFormat.precision = .seconds
        #expect(restored.timeFormat.rounding == .up)
    }

    @Test func optionalSpeechUsesCorrectDirectionAndBestLap() throws {
        var settings = EngineerSettings()
        settings.language = "en"
        settings.calls = [.ahead, .behind, .positionChange, .bestDelta]
        var row = driver
        row.lastLap = 32_205
        let phrase = try #require(EngineerPhrases(settings: settings).lap(row, previous: nil, record: false,
            remaining: nil, oldPosition: 4, ahead: 700, behind: 1400))
        #expect(phrase.contains("Plus 2"))
        #expect(phrase.contains("Gap ahead 0 point 7."))
        #expect(phrase.contains("Gap behind 1 point 4."))
        #expect(phrase.contains("Off your best by 0 point 2."))
        let restored = try JSONDecoder().decode(EngineerSettings.self, from: JSONEncoder().encode(settings))
        #expect(restored.calls == settings.calls)
    }

    @Test func yellowLapIsAnnouncedOnceAndNeverReplayedFromHistory() throws {
        var settings = EngineerSettings()
        settings.enabled = true
        settings.calls = [.yellow]
        settings.language = "ru"
        var feed = KartChronoLiveState()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let firstFrame = feed.apply(#"{"111":"heat","106":0,"results":{"71":{"1":2}}}"#, now: start)
        let first = try #require(firstFrame)
        let stamp = Int64(start.timeIntervalSince1970 * 1000)
        var packet = Data("BINLAPS:".utf8)
        let record: [Int32] = [-1, 7, 4, 4, 1, 0, 0, 0, 28000, Int32(truncatingIfNeeded: stamp), Int32(stamp >> 32), 4, 0]
        for word in record {
            var value = word.littleEndian
            withUnsafeBytes(of: &value) { packet.append(contentsOf: $0) }
        }
        let updatedFrame = feed.applyLaps(packet)
        let updated = try #require(updatedFrame)
        #expect(updated.yellowLapAt == start)
        func entry(_ race: LiveRace) -> PersonalRace {
            PersonalRace(scope: .init(track: .drive, api: .standard, signedIntoActivityBox: false),
                         driver: driver, race: race, origin: .standard, received: start)
        }
        var events = RaceAnnouncements()
        #expect(entry(first).canStartEngineer)
        events.start(entry(first), settings: settings)
        #expect(events.next(entry(updated), settings: settings, now: start) == "На круге был жёлтый флаг.")
        #expect(events.next(entry(updated), settings: settings, now: start) == nil)
        events = RaceAnnouncements()
        events.start(entry(first), settings: settings)
        #expect(events.next(entry(updated), settings: settings, now: start.addingTimeInterval(30)) == nil)
    }
}
