#if DEBUG
import AVFoundation
import Foundation
import KartingCore
import Security
import Testing
import os
@testable import Karting

private final class TimingStorage: ActivityBoxTrackStorage {
    private let records = OSAllocatedUnfairLock(initialState: [RaceTrack: Data]())
    let locked: Bool

    init(locked: Bool = false) { self.locked = locked }

    func load(for track: RaceTrack) throws -> Data? {
        if locked { throw ActivityBoxAccountError.storage }
        return records.withLock { $0[track] }
    }

    func save(_ data: Data, for track: RaceTrack) { records.withLock { $0[track] = data } }
    func remove(for track: RaceTrack) { records.withLock { $0[track] = nil } }
}

private struct NoWatchHTTP: HTTPTransport {
    func data(for request: URLRequest, retry: Bool) async throws -> Data {
        Issue.record("Watch preflight attempted a login or a network profile read")
        throw URLError(.notConnectedToInternet)
    }
}

// Exercise the real subscription, first frame decoder, identity matching and
// headless watch listener without using an account or a simulator's network.
private final class TimingSocket: WebSocketTransport, WebSocketConnection {
    let frames = AsyncStream<String>.makeStream()
    let subscriptions = OSAllocatedUnfairLock(initialState: [String]())

    func connect(to request: URLRequest) -> any WebSocketConnection {
        #expect(request.url?.absoluteString == "wss://webserver7.sms-timing.com:444/")
        #expect(request.allHTTPHeaderFields?.isEmpty != false)
        return self
    }

    func send(_ text: String) async throws { subscriptions.withLock { $0.append(text) } }
    func receive() async throws -> SocketMessage {
        for await frame in frames.stream { return .text(frame) }
        throw CancellationError()
    }
    func keepAlive() async throws { try await Task.sleep(for: .seconds(60)) }
    func close() { frames.continuation.finish() }
}

private struct IdleArchiveBoard: LiveTimingSource {
    func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
        try await Task.sleep(for: .seconds(60))
    }
}

private func watchServices(_ accounts: ActivityBoxAccountClient, socket: TimingSocket) -> AppServices {
    let base = AppServices.live
    let archive = ActivityBoxLiveArchiveStore(archiveURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let laps = ActivityBoxKartLapStore(archiveURL: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let timing = ActivityBoxLiveTimingSource(accounts: accounts, webSocket: socket, fallback: IdleArchiveBoard(),
                                              kartLaps: laps, raceArchive: archive)
    return AppServices(archive: base.archive, primoResults: base.primoResults, pilots: base.pilots, liveTiming: IdleArchiveBoard(),
                       archiveBoard: IdleArchiveBoard(), primoLiveDetails: base.primoLiveDetails, activityBoxLiveTiming: timing,
                       activityBox: base.activityBox, activityBoxAccounts: accounts, activityBoxKartObservations: laps,
                       activityBoxObservedRaces: archive, clearLocalData: {})
}

private func watchBoard() throws -> ActivityBoxLiveEndpoint {
    let json = #"{"settings":{"host":"webserver7.sms-timing.com","wssPort":444},"resources":[{"resourceId":"Test 1"}]}"#
    return try ActivityBoxLiveEndpoint(settings: Data(json.utf8), venue: "premium")
}

struct WatchCacheTests {
    @Test func onlyTimingStorageIsAccessibleAfterLock() {
        #expect(ActivityBoxKeychain.watchTiming.accessibility == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        #expect(ActivityBoxKeychain().accessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        #expect(ActivityBoxKeychain(service: "regular").accessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }

    @Test func oneClubOnlyExpiresAndRevalidatesTheBoard() throws {
        let now = Date.now
        let store = TimingStorage()
        let cache = WatchRaceCache(storage: store)
        let pilot = try #require(WatchRacePilot(track: .premium, id: "42", nickname: "private-name"))
        let endpoint = try watchBoard()
        cache.prepare(pilot, endpoint: endpoint, at: now)
        let entry = try #require(cache.read(.premium, at: now))
        #expect(entry.pilot.id == "42" && entry.pilot.nickname == nil)
        #expect(entry.endpoint?.subscription == endpoint.subscription)
        #expect(entry.endpoint?.request.url == endpoint.request.url)
        let bytes = try #require(try store.load(for: .premium))
        #expect(cache.read(.premium, at: now.addingTimeInterval(-6)) == nil)
        store.save(bytes, for: .premium)
        #expect(cache.read(.premium, at: now.addingTimeInterval(WatchRaceCache.lifetime)) == nil)
        #expect(try store.load(for: .premium) == nil)
        let json = String(decoding: bytes, as: UTF8.self)
        #expect(!json.contains("private-name") && !json.contains("headers") && !json.contains("request"))
        store.save(bytes, for: .revo)
        #expect(cache.read(.revo, at: now) == nil)
        let changed = json.replacingOccurrences(of: "webserver7.sms-timing.com", with: "untrusted.invalid")
        store.save(Data(changed.utf8), for: .premium)
        #expect(cache.read(.premium, at: now)?.endpoint == nil)
        store.save(Data("{}".utf8), for: .premium)
        #expect(cache.read(.premium, at: now) == nil)
    }

    @Test func noBoardInheritanceAcrossAccountsOrProviders() throws {
        let cache = WatchRaceCache(storage: TimingStorage())
        let endpoint = try watchBoard()
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")), endpoint: endpoint)
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "77")))
        #expect(cache.read(.premium)?.endpoint == nil)
        cache.prepare(try #require(WatchRacePilot(track: .primo, id: "17", nickname: "Rider")), endpoint: endpoint)
        #expect(cache.read(.primo)?.endpoint == nil)
        #expect(WatchRacePilot(track: .primo, id: "1", nickname: " - ") == nil)
        #expect(WatchRacePilot(track: .primo, id: "pilot", nickname: "Rider") == nil)
        #expect(WatchRacePilot(track: .premium, id: "0") == nil)
        #expect(WatchRacePilot(track: .drive, id: "42") == nil)
        try cache.remove(.premium)
        #expect(cache.read(.premium) == nil && cache.read(.primo) != nil)
    }

    @Test func coldBoardRequiresRequestedTrackAndDoesNotAuthorizeProfile() async throws {
        let cache = WatchRaceCache(storage: TimingStorage())
        let pilot = try #require(WatchRacePilot(track: .premium, id: "42"))
        cache.prepare(pilot, endpoint: try watchBoard())
        let client = ActivityBoxAccountClient(http: NoWatchHTTP(), keychain: TimingStorage(locked: true),
                                              profileCache: TimingStorage(), signInCodeStore: TimingStorage(), watchCache: cache)
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.liveEndpoint(on: .premium) }
        #expect(await client.watchTimingPilot(on: .premium) == pilot)
        #expect(try await client.liveEndpoint(on: .premium).subscription == "START Test 1@premium")
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.liveEndpoint(on: .revo) }
        await client.setEngineerTrack(.premium)
        #expect(await client.timing.session == nil)
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.account(on: .premium) }
        try await client.signOut(on: .premium)
        #expect(await client.watchTimingPilot(on: .premium) == nil)
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.liveEndpoint(on: .premium) }
    }
}

struct WatchFreshnessTests {
    @Test(arguments: [WatchCommand.Action.start, .stop])
    func expiryDisablesControlsAndDoesNotReplay(_ action: WatchCommand.Action) throws {
        var link = WatchExchange()
        let now = Date.now
        let status = WatchSnapshot(club: "A", selection: UUID(), audio: action == .start ? .off : .waiting)
        let initialID = link.begin(.init(action: .status, sentAt: now))
        let first = try #require(initialID)
        link.receive(status, id: first, now: now)
        let deadline = try #require(link.controlsExpireAt)
        #expect(deadline == now.addingTimeInterval(10))
        let pending = link.begin(.init(action: .status, sentAt: now.addingTimeInterval(5)))
        let poll = try #require(pending)
        link.updateFreshness(at: deadline.addingTimeInterval(-0.1))
        #expect(!link.refreshing)
        link.updateFreshness(at: deadline)
        #expect(link.refreshing)
        let tap = WatchCommand(action: action, selection: status.selection, sentAt: deadline.addingTimeInterval(1))
        let rejected = link.begin(tap)
        #expect(rejected == nil && link.retryTap && link.isPending(poll) && !link.sending)
        let fresh = deadline.addingTimeInterval(2)
        link.receive(status, id: poll, now: fresh)
        #expect(link.retryTap && !link.refreshing && !link.sending && link.snapshot?.action == action)
        let explicit = link.begin(.init(action: action, selection: status.selection, sentAt: fresh))
        #expect(explicit != nil && link.sending && !link.retryTap)
    }

    @Test func aClockJumpOrSwitchOfClubsCannotQueueATap() throws {
        let now = Date.now
        var link = WatchExchange()
        let status = WatchSnapshot(club: "A", selection: UUID())
        let initialID = link.begin(.init(action: .status, sentAt: now))
        let first = try #require(initialID)
        link.receive(status, id: first, now: now)
        let stale = link.begin(.init(action: .start, selection: status.selection, sentAt: now.addingTimeInterval(-1)))
        #expect(stale == nil && link.refreshing && link.retryTap)
        let changed = link.clubChanged(.init(date: now.addingTimeInterval(1)))
        #expect(changed && !link.refreshing && !link.retryTap && !link.sending && link.snapshot == nil)
    }

    @Test func earlierPhoneSnapshotRemainsDecodable() throws {
        let data = Data(#"{"club":"Test","availability":"signIn","audio":"off","signalLost":false}"#.utf8)
        let old = try JSONDecoder().decode(WatchSnapshot.self, from: data)
        #expect(old.readiness == nil && old.availability == .signIn && old.action == nil)
    }

    @Test func aPressOnThePreviousClubCannotToggleTheNewOne() throws {
        var link = WatchExchange()
        let original = WatchSnapshot(club: "A", selection: UUID())
        let changed = WatchSnapshot(club: "B", selection: UUID(), audio: .running)
        for reply in [original, changed] {
            let pending = link.begin(.init(action: .status))
            link.receive(reply, id: try #require(pending))
        }
        let rejected = link.begin(.init(action: .start, selection: original.selection))
        #expect(rejected == nil && !link.sending && link.retryTap && link.snapshot?.action == .stop)
        let accepted = link.begin(.init(action: .stop, selection: changed.selection))
        #expect(accepted != nil && link.sending && !link.retryTap)
    }
}

@MainActor
struct WatchPhoneTests {
    private let cache = WatchRaceCache(storage: TimingStorage())
    private let status = WatchCommand(action: .status)

    private func phone(_ track: RaceTrack, locked: Bool = true, ports: [AVAudioSession.Port] = [.headphones],
                       headphonesOnly: Bool = true, trusted: String? = nil, bluetooth: [String] = [],
                       socket: TimingSocket? = nil, isUnlocked: (@MainActor () -> Bool)? = nil) throws -> PhoneRaceSession {
        let account = ActivityBoxAccountClient(http: NoWatchHTTP(), keychain: TimingStorage(locked: locked),
                                               profileCache: TimingStorage(), signInCodeStore: TimingStorage(), watchCache: cache)
        var settings = EngineerSettings()
        settings.headphonesOnly = headphonesOnly
        settings.trustedBluetoothID = trusted
        let audio = EngineerAudioSession(outputPorts: { ports }, activate: {}, deactivate: {},
                                         bluetoothIDs: { bluetooth }, makeUtterance: { _, _ in nil })
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: settings, audio: audio))
        let defaults = try #require(UserDefaults(suiteName: "WatchTests.\(UUID().uuidString)"))
        let session = PhoneRaceSession(monitor: monitor, services: watchServices(account, socket: socket ?? TimingSocket()),
                                       library: PilotLibrary(defaults: defaults), primo: PrimoSession(watchCache: cache),
                                       protectedDataAvailable: isUnlocked ?? { !locked })
        session.attached = socket == nil
        session.selectClub(track)
        return session
    }

    private func race(in scope: LiveTimingModel.Scope, id: String = "42", at now: Date = .now) -> PersonalRace {
        let row = LiveDriver(id: "77", position: 2, name: "Rider", kart: "14", laps: 3, lastLap: 32005,
                             bestLap: 31002, activityBoxPersonID: id)
        let board = LiveRace(id: "heat", name: "Test", drivers: [row], flag: .running)
        return PersonalRace(scope: scope, driver: row, race: board, origin: scope.track == .primo ? .standard : .activityBox, received: now)
    }

    private func followedRace(_ scope: LiveTimingModel.Scope, heat: String = "test", laps: Int = 3,
                              phase: LiveRace.Phase = .running, at now: Date = .now) -> PersonalRace {
        let row = LiveDriver(id: "guest-id", position: 4, name: "  Alex Kart  ", kart: "8", laps: laps,
                             lastLap: 30205, bestLap: 29804, lapStartedAt: now.addingTimeInterval(-12), activityBoxPersonID: "123456789")
        let race = LiveRace(id: heat, name: "Test", drivers: [row], flag: phase)
        return PersonalRace(scope: scope, driver: row, race: race, origin: .activityBox, received: now)
    }

    @Test func manualPhoneDriverOverridesPersonalTimingUntilAConfirmedStop() async throws {
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")))
        let session = try phone(.premium)
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let board = monitor.board(.premium)
        let personal = race(in: scope)
        board.simulate(personal)
        let preview = await session.respond(to: status)
        #expect(preview.race?.kart == "14" && preview.race?.driverName == nil)
        let guest = followedRace(scope)
        board.simulate(guest)
        #expect(monitor.startSelectedEngineer(guest))
        let active = await session.respond(to: .init(action: .status, acceptsRaceHaptic: true))
        #expect(active.audio == .running && active.action == .stop && active.selection != preview.selection)
        #expect(active.race?.driverName == "Alex Kart" && active.race?.kart == "8" && active.race?.position == 4)
        #expect(active.race?.laps == 3 && active.race?.best == liveLapTime(29804) && active.race?.last == liveLapTime(30205))
        #expect(active.lapProgress(at: .now) != nil && active.raceDetected == nil && !active.signalLost)
        let data = try JSONEncoder().encode(active)
        #expect(try JSONDecoder().decode(WatchSnapshot.self, from: data) == active)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("guest-id") && !json.contains("123456789"))
        let staleStart = await session.respond(to: .init(action: .start, selection: preview.selection))
        #expect(staleStart.acknowledged == nil && staleStart.action == .stop)
        board.simulate(followedRace(scope, laps: 4))
        let update = await session.respond(to: status)
        #expect(update.race?.laps == 4 && update.selection == active.selection)
        board.simulate(personal)
        let lost = await session.respond(to: status)
        #expect(lost.signalLost && lost.race?.kart == "8" && lost.race?.laps == 4 && lost.lapProgress(at: .now) == nil)
        let stopped = await session.respond(to: .init(action: .stop, selection: update.selection))
        #expect(stopped.acknowledged == .stop && stopped.action == .start && stopped.selection != active.selection)
        #expect(stopped.race?.driverName == nil && stopped.race?.kart == "14")
        #expect(monitor.engineer.monitoredTrack == nil)
        let own = await session.respond(to: .init(action: .start, selection: stopped.selection))
        #expect(own.acknowledged == .start && monitor.engineer.entry?.driver.id == personal.driver.id)
        #expect(monitor.engineer.selectedEntry == nil)
    }

    @Test func randomNextHeatOnPhoneMirrorsOnlyTheNewDriverEvenAfterSwitchingClub() async throws {
        let session = try phone(.premium)
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let board = monitor.board(.premium)
        board.simulate(followedRace(scope, heat: "previous"))
        monitor.waitForNextHeat(in: scope)
        let waiting = await session.respond(to: status)
        #expect(waiting.audio == .waiting && waiting.race == nil && waiting.action == .stop)
        #expect(waiting.waitingForNextHeat == true && !monitor.startNextHeatIfReady())
        session.selectClub(.drive)
        let stillWaiting = await session.respond(to: status)
        #expect(stillWaiting.club == RaceTrack.premium.clubName && stillWaiting.waitingForNextHeat == true)
        board.simulate(followedRace(scope, heat: "new"))
        #expect(monitor.startNextHeatIfReady())
        let active = await session.respond(to: .init(action: .status, acceptsRaceHaptic: true))
        #expect(active.audio == .running && active.race?.driverName == "Alex Kart" && active.raceDetected == nil)
        #expect(active.waitingForNextHeat != true && active.club == RaceTrack.premium.clubName)
        #expect(active.selection != stillWaiting.selection)
        #expect(monitor.watchPilot == nil && monitor.watchFeed == nil && monitor.current == nil)
        let oldStop = await session.respond(to: .init(action: .stop, selection: stillWaiting.selection))
        #expect(oldStop.acknowledged == nil && monitor.engineer.selectedEntry != nil)
        let stopped = await session.respond(to: .init(action: .stop, selection: active.selection))
        #expect(stopped.acknowledged == .stop && stopped.club == RaceTrack.drive.clubName && stopped.action == nil)
        #expect(stopped.race == nil && stopped.availability == .unsupported && monitor.engineer.entry == nil)
    }

    @Test func aDebugPilotCanOnlyBeStartedOnThePhone() async throws {
        let session = try phone(.premium, ports: [.builtInSpeaker])
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: false)
        let driver = followedRace(scope)
        monitor.board(.premium).simulate(driver)
        monitor.startPilotTest(driver)
        let preview = await session.respond(to: status)
        #expect(preview.action == nil && preview.race?.driverName == "Alex Kart" && preview.audio == .off)
        let rejected = await session.respond(to: .init(action: .start, selection: preview.selection))
        #expect(rejected.acknowledged == nil && monitor.engineer.entry == nil)
        monitor.startEngineer(for: driver)
        let active = await session.respond(to: status)
        #expect(active.audio == .headphones && active.action == .stop && active.race?.driverName == "Alex Kart")
        let stopped = await session.respond(to: .init(action: .stop, selection: active.selection))
        #expect(stopped.acknowledged == .stop && stopped.action == nil && monitor.testPilot != nil)
        monitor.stopPilotTest()
        let idle = await session.respond(to: status)
        #expect(idle.race == nil && idle.availability == .openPhone)
    }

    @Test func oneStopCannotAffectAnotherDriverAndFinishSurvivesWatchSleep() async throws {
        let session = try phone(.premium)
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let board = monitor.board(.premium)
        let first = followedRace(scope, heat: "first")
        board.simulate(first)
        #expect(monitor.startSelectedEngineer(first))
        let old = await session.respond(to: status)
        monitor.stopEngineer()
        let second = followedRace(scope, heat: "second")
        board.simulate(second)
        #expect(monitor.startSelectedEngineer(second))
        let rejected = await session.respond(to: .init(action: .stop, selection: old.selection))
        #expect(rejected.acknowledged == nil && rejected.selection != old.selection && rejected.audio == .running)
        let expired = await session.respond(to: .init(action: .stop, selection: rejected.selection, sentAt: Date.now.addingTimeInterval(-11)))
        #expect(expired.acknowledged == nil && monitor.engineer.selectedEntry != nil)
        let finish = followedRace(scope, heat: "second", laps: 6, phase: .finished)
        board.simulate(finish)
        _ = monitor.updateForegroundEngineer()
        let result = await session.respond(to: status)
        #expect(result.audio == .off && result.action == nil && result.race?.phase == .finished)
        #expect(result.race?.driverName == "Alex Kart" && result.race?.laps == 6)
        #expect(monitor.watchFollowedFinish(on: .premium, now: finish.received.addingTimeInterval(301)) == nil)
        #expect(monitor.watchFollowedFinish(on: .revo) == nil)
        #expect(monitor.watchResults.value(for: .init(scope: scope, profile: .activityBox("42")), now: .now) == nil)
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")))
        let personal = await session.respond(to: status)
        #expect(personal.action == .start && personal.race?.driverName == "Alex Kart")
        let start = await session.respond(to: .init(action: .start, selection: personal.selection))
        #expect(start.race == nil && monitor.engineer.waitingFor?.profile == .activityBox("42"))
    }

    @Test func coldPhoneWaitsForVerifiedPilotThenReportsRaceAndStops() async throws {
        let pilot = try #require(WatchRacePilot(track: .premium, id: "42"))
        cache.prepare(pilot, endpoint: try watchBoard())
        let session = try phone(.premium)
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let ready = await session.respond(to: status)
        #expect(ready.readiness == WatchReadiness(profile: .ready, output: .headphones, board: .connecting))
        #expect(ready.action == .start && !session.library.hasActivityBoxSession(on: .premium))
        let started = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(started.acknowledged == .start && started.audio == .waiting)
        let request = try #require(monitor.engineer.waitingFor)
        #expect(request.profile == .activityBox("42"))
        monitor.watchPreview = nil
        monitor.board(.premium).simulate(race(in: request.scope, id: "99"))
        #expect(monitor.candidate(.premium, library: session.library, primo: session.primo) == nil)
        monitor.board(.premium).simulate(race(in: request.scope))
        let match = try #require(monitor.candidate(.premium, library: session.library, primo: session.primo))
        let active = monitor.timingRequest(in: request.scope, library: session.library, primo: session.primo)
        #expect(monitor.startWaitingRace(match, profile: active))
        let running = await session.respond(to: status)
        #expect(running.readiness?.board == .online && running.audio == .running && running.race?.position == 2)
        let stopped = await session.respond(to: .init(action: .stop, selection: running.selection))
        #expect(stopped.acknowledged == .stop && monitor.engineer.monitoredTrack == nil)
        #expect(!session.library.hasActivityBoxSession(on: .premium))
    }

    @Test func headlessWaitSurvivesSceneHandoffAndUsesBoardOnly() async throws {
        let socket = TimingSocket()
        let session = try phone(.premium, socket: socket)
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")), endpoint: try watchBoard())
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect(); socket.close() }
        session.attached = true
        let foreground = await session.respond(to: status)
        #expect(foreground.action == .start && monitor.watchFeed == nil)
        session.attached = false
        let ready = await session.respond(to: status)
        #expect(monitor.watchFeed == .premium)
        let started = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(started.audio == .waiting && started.acknowledged == .start)
        monitor.enterBackground(library: session.library, primo: session.primo)
        for _ in 0..<100 where socket.subscriptions.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(socket.subscriptions.withLock { $0 } == ["START Test 1@premium"])
        monitor.watchPreview = nil
        socket.frames.continuation.yield("""
        {"S":1,"N":"[HEAT] 42","T":\(Int(Date.now.timeIntervalSince1970) - 100),"CS":1,"C":336754,"L":50,"E":2,
         "D":[{"D":27,"N":"Rider","P":2,"K":"9","L":3,"T":31234,"B":30992,"personId":"42"},
              {"D":42,"N":"Rider","P":1,"K":"5","L":3,"T":31335,"B":30994,"personId":"77"}]}
        """)
        for _ in 0..<120 where monitor.engineer.entry == nil {
            try await Task.sleep(for: .milliseconds(35))
        }
        let running = await session.respond(to: status)
        #expect(running.race?.kart == "9" && running.audio == .running && running.race?.position == 2)
        #expect(!session.library.hasActivityBoxSession(on: .premium))
        let id = monitor.engineer.sessionID
        session.attached = true
        #expect(monitor.watchFeed == nil)
        let resumed = await session.respond(to: status)
        #expect(resumed.action == .stop && monitor.engineer.sessionID == id)
        let stopped = await session.respond(to: .init(action: .stop, selection: resumed.selection))
        #expect(stopped.acknowledged == .stop && monitor.engineer.entry == nil)
    }

    @Test func anUnlockedPhoneWithoutASessionDropsPreparedAccess() async throws {
        final class Gate { var open = false }
        let gate = Gate()
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")))
        let session = try phone(.premium, locked: false, isUnlocked: { gate.open })
        defer { session.enabled = false }
        let ready = await session.respond(to: status)
        #expect(ready.action == .start && session.monitor.watchPilot?.id == "42")
        gate.open = true
        await session.resumeAfterUnlock()
        #expect(session.monitor.watchPilot == nil && cache.read(.premium) == nil)
        gate.open = false
        let relocked = await session.respond(to: status)
        #expect(relocked.action == nil && relocked.readiness?.profile == .unlock)
        gate.open = true
        let rejected = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(rejected.readiness?.profile == .signIn && session.monitor.engineer.monitoredTrack == nil)
    }

    @Test func coldPrimoNeverAcceptsJustAMatchingNickname() async throws {
        cache.prepare(try #require(WatchRacePilot(track: .primo, id: "120356", nickname: "Rider")))
        let session = try phone(.primo)
        let monitor = session.monitor
        defer { session.enabled = false; monitor.disconnect() }
        let ready = await session.respond(to: status)
        let wire = String(decoding: try JSONEncoder().encode(ready), as: UTF8.self)
        #expect(!wire.contains("120356") && !wire.contains("Rider"))
        let started = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(started.audio == .waiting)
        let request = try #require(monitor.engineer.waitingFor)
        let sample = race(in: request.scope)
        monitor.board(.primo).simulate(sample)
        let candidate = try #require(monitor.primoCandidate(in: sample.race, primo: session.primo))
        #expect(candidate.verified(by: "77") == nil)
        #expect(monitor.candidate(.primo, library: session.library, primo: session.primo) == nil)
        monitor.primoMatch = ("77", candidate.reference)
        #expect(monitor.candidate(.primo, library: session.library, primo: session.primo) == nil)
        monitor.primoMatch = (candidate.member, try #require(candidate.verified(by: "120356")))
        let match = monitor.candidate(.primo, library: session.library, primo: session.primo)
        #expect(match?.driver.id == "77")
        #expect(monitor.startWaitingRace(match, profile: request))
        guard case .checking = session.primo.status else { Issue.record("Timing identity leaked into sign-in"); return }
    }

    @Test func missingOrRevokedIdentityExplainsNextStepAndInvalidatesButton() async throws {
        let session = try phone(.premium)
        defer { session.enabled = false }
        let locked = await session.respond(to: status)
        #expect(locked.availability == .openPhone && locked.readiness?.profile == .unlock && locked.action == nil)
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")))
        let ready = await session.respond(to: status)
        try cache.remove(.premium)
        let rejected = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(rejected.action == nil && rejected.acknowledged == nil && session.monitor.watchPilot == nil)
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "99")))
        let changed = await session.respond(to: .init(action: .start, selection: ready.selection))
        #expect(changed.selection != ready.selection && changed.acknowledged == nil && session.monitor.engineer.monitoredTrack == nil)
        session.selectClub(.drive)
        let unsupported = await session.respond(to: status)
        #expect(unsupported.readiness?.profile == .unsupported && unsupported.action == nil)
        let signedOut = try phone(.premium, locked: false)
        let missing = await signedOut.respond(to: status)
        #expect(missing.readiness?.profile == .signIn && missing.action == nil)
    }

    @Test func preflightReflectsActualAudioPolicyAndTimingAge() async throws {
        cache.prepare(try #require(WatchRacePilot(track: .premium, id: "42")))
        let session = try phone(.premium, ports: [.builtInSpeaker])
        defer { session.enabled = false }
        let idle = await session.respond(to: status)
        #expect(idle.readiness?.output == .headphonesRequired && idle.action == .start)
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        session.monitor.board(.premium).simulate(race(in: scope, at: Date.now.addingTimeInterval(-50)))
        let stale = await session.respond(to: status)
        #expect(stale.readiness?.board == .stale && stale.race == nil)
        #expect(try phone(.premium, ports: [.builtInSpeaker], headphonesOnly: false).monitor.engineer.watchOutput == .speaker)
        #expect(try phone(.premium, ports: [], headphonesOnly: false).monitor.engineer.watchOutput == .unavailable)
        let trusted = try phone(.premium, ports: [.bluetoothA2DP], trusted: "A", bluetooth: ["A"])
        let other = try phone(.premium, ports: [.bluetoothA2DP], trusted: "A", bluetooth: ["B"])
        #expect(trusted.monitor.engineer.watchOutput == .bluetooth && other.monitor.engineer.watchOutput == .headphonesRequired)
    }
}
#endif
